# Lab talos-kata: image builds in Kata without privileged containers

**Question.** Can BuildKit build the pae webapp images in a Kata micro-VM with the upstream
rootless image, no privileged container and no loop device, at a speed close to runc?

**Why.** The nfra GitLab runners moved to Kata (Talos extension `siderolabs/kata-containers`).
With the configuration the extension ships, BuildKit fails (`newuidmap: Could not set caps`, then
`failed to create hash: operation not supported`) or crawls. The current workaround in pae/webapp
runs BuildKit rootful, privileged inside the VM, on an ext4 file mounted through a loop device.
The fix belongs in the node's Kata configuration, which only the nfra admin can change. This lab
reproduces nfra (Talos 1.14.6, Kubernetes 1.37.2, extension built on Kata 4.3.1, Cloud
Hypervisor, nested in Proxmox) so the change can be proven before it is proposed.

## How a Kata pod reaches its files

```
Proxmox host (KVM)
 └─ Talos VM talos-kata-cp-01 (cpu host: /dev/kvm inside)
     ├─ containerd -> handler kata / kata-build -> containerd-shim-kata-v2
     │    ├─ cloud-hypervisor   one per pod
     │    └─ virtiofsd          one per pod: serves the container root and shared-fs volumes
     └─ micro-VM: guest kernel + kata-agent + the pod's containers
          /             virtiofs  -> every file operation is a round trip to virtiofsd
          emptyDir      shared-fs:   virtiofs as well
                        block-plain: ext4 on a virtio-blk disk, handled by the guest kernel
```

The workaround and `block-plain` do the same thing: give the build a real filesystem inside the
VM. The difference is who does it. With the workaround the job mounts a loop device, which needs
`CAP_SYS_ADMIN`, hence privileged. With `block-plain` the Kata runtime creates the disk and the
kata-agent formats and mounts it, so the container stays unprivileged.

## What the lab changes on the node

The handler `kata` stays exactly as the extension ships it, as on nfra. A second handler,
`kata-build`, is added next to it, so only the pods that ask for it are affected:

| Piece | Talos document | Path on the node |
|---|---|---|
| Copy of the extension's Kata config, untouched ([`kata/configuration-4.3.1.toml`](kata/configuration-4.3.1.toml)) | `EtcFileConfig` | `/etc/kata-build/configuration.toml` |
| Drop-in with the changes ([`kata/50-lab.toml.tftpl`](kata/50-lab.toml.tftpl)) | `EtcFileConfig` | `/etc/kata-build/config.d/50-lab.toml` |
| containerd handler `kata-build` ([`kata/handler.part.tftpl`](kata/handler.part.tftpl)) | `CRICustomizationConfig` | merged into the CRI config, CRI restarted by Talos |
| RuntimeClasses `kata` and `kata-build` ([`runtimeclasses.yaml`](runtimeclasses.yaml)) | `KubeInlineManifestConfig` | applied by Talos |

Why a copy: the extension's directory `/usr/local/share/kata-containers` is read-only, and Kata
only reads `config.d/` next to the file named by `ConfigPath`. Kata merges each drop-in key by
key over the main file, so the drop-in holds only what changes.

The knobs are the `kata_build` variable of `../variables.tf`: `virtiofs_xattr` and `emptydir_mode`. Changing one rewrites the drop-in:
Kata reads it when a pod starts, so no reboot should be needed. To confirm on the first change.

## Parameter reference

Values are those of the Kata 4.3.1 configuration shipped by the extension for Talos 1.14.6
([`kata/configuration-4.3.1.toml`](kata/configuration-4.3.1.toml), which also documents every
key in its comments).

### Shared filesystem: virtiofs

| Key | Shipped | Lab | What it does |
|---|---|---|---|
| `shared_fs` | `virtio-fs` | unchanged | How host files reach the guest. `virtio-fs`: a `virtiofsd` daemon per pod. `virtio-fs-nydus`: lazy-loaded images through nydus. `none`: no sharing, images pulled inside the guest (confidential containers) |
| `virtio_fs_extra_args` | `--thread-pool-size=1 --announce-submounts` | shipped flags plus `--xattr`, see below | Command line flags of `virtiofsd` |
| `virtio_fs_cache` | `auto` | unchanged | What the guest may cache. `never`: every access goes to the host. `metadata`: names and attributes cached forever, data never. `auto`: attributes for 1 s, data while the file is open. `always`: everything cached forever, safe only if nothing else writes these files on the host, which holds for a container root |
| `virtio_fs_cache_size` | `0` | unchanged | DAX window in MiB: the guest maps host file pages directly instead of copying them. `0` turns it off |
| `virtio_fs_queue_size` | `1024` | unchanged | Depth of the request queue between the guest and `virtiofsd` |

`virtiofsd` flags ([README](https://gitlab.com/virtio-fs/virtiofsd/-/blob/main/README.md)):

| Flag | What it does | Why the lab sets it |
|---|---|---|
| `--thread-pool-size=N` | Worker threads that run requests. `0` disables the pool | Kept as shipped (`1`), see "Defaults kept" |
| `--announce-submounts` | Tells the guest which directories are mount points on the host | Kept as shipped |
| `--xattr` | Passes extended attributes between guest and host. Off: the guest gets `ENOTSUP` | The root cause of both errors: the file capability of `newuidmap` and BuildKit's file hashes are xattrs |
| `--xattrmap=RULES` | Filters or renames xattrs. First matching rule wins | Lets only `security.capability` and `user.*` through, see below |
| `--posix-acl`, `--security-label` | ACLs and SELinux labels, both imply `--xattr` | Not needed |

### Extended attributes (xattrs)

Name and value pairs stored next to a file, outside its content. Linux splits them into
namespaces with their own access rules:

| Namespace | Who may write | Examples | Lab rule |
|---|---|---|---|
| `security.*` | `CAP_SYS_ADMIN` (`CAP_SETFCAP` for capabilities) | `security.capability`: the file capabilities `getcap` shows. `security.selinux` | only `security.capability` passes |
| `trusted.*` | `CAP_SYS_ADMIN` | `trusted.overlay.*`: whiteouts and redirects of overlayfs | blocked: the container root is an overlayfs on the host, a guest that writes these could steer it |
| `user.*` | the file owner | BuildKit and other tools' metadata | passes |
| `system.*` | depends | `system.posix_acl_access` | blocked |

The rule: `:ok:all:security.capability:security.capability::ok:all:user.:user.::bad:all:::`.
Syntax in [xattr-mapping.md](https://gitlab.com/virtio-fs/virtiofsd/-/blob/main/doc/xattr-mapping.md).
Renaming with a prefix, the doc's safest example, does not fit here: the capabilities set by
containerd when it unpacked the image on the host would then be invisible to the guest.

### emptyDir volumes

| Key | Shipped | Lab | What it does |
|---|---|---|---|
| `emptydir_mode` | `shared-fs` | `block-plain` | `shared-fs`: the emptyDir is a host directory shared through virtiofs. `block-plain`: Kata creates a sparse file `disk.img` in the host directory, plugs it as a virtio-blk disk, and the kata-agent formats it as ext4 and mounts it in the guest. `block-encrypted`: the same with LUKS, meant for confidential VMs |
| `disable_guest_empty_dir` | `true` | unchanged | `false` creates emptyDirs on the guest's own filesystem, where the kubelet can neither see nor limit them |
| `disable_block_device_use` | `true` | unchanged | Forbids plugging host block devices for container roots. Block emptyDirs are still plugged: Kata 4.3.1 makes an exception for them |

What `block-plain` implies, from the
[Kata limitations](https://github.com/kata-containers/kata-containers/blob/4.3.1/docs/Limitations.md):

- `sizeLimit` is not the disk size. The sparse file is as large as the host filesystem holding it.
  Only the blocks written count, and ext4 metadata adds about 0.08 % of that size.
- The disk is owned by root. A pod that writes as another user needs `fsGroup`, which Kata
  applies when it formats the disk.
- The data still lands on the node's ephemeral storage, like the loop file.

### Other keys worth knowing

| Key | Shipped | What it does |
|---|---|---|
| `default_vcpus`, `default_memory` | `1`, `2048` MiB | Size of the VM before the pod's limits are added. Without a CPU limit a pod gets 1 vCPU |
| `enable_annotations` | `enable_iommu`, `kernel_params`, `kernel_verity_params` | The only hypervisor settings a pod may change through annotations. virtiofs settings are not in the list, hence a dedicated handler |
| `privileged_without_host_devices` (containerd) | `true` | A privileged container is privileged in its VM only, without the node's devices |
| `static_sandbox_resource_mgmt` | `false` | `true` sizes the VM once at start instead of hotplugging CPU and memory |

### BuildKit side

| Term | Meaning |
|---|---|
| Snapshotter `overlayfs` | Stacks image layers without copying them. Needs a local filesystem with xattrs: ext4 works, virtiofs does not |
| Snapshotter `native` | Copies each layer in full. BuildKit falls back to it on virtiofs, which multiplies the files to write |
| Rootless | `buildkitd` runs as a user in a user namespace. `newuidmap` sets that namespace up and needs `cap_setuid`, a file capability, so an xattr |
| `--oci-worker-no-process-sandbox` | Runs the `RUN` steps without a new PID namespace. Upstream's flag for rootless BuildKit in a pod |

## Defaults kept until measured

The `kata-build` handler changes two things only: xattrs through virtiofs and `block-plain`
emptyDirs. The virtiofsd thread pool, the guest cache and the VM size stay as shipped. Any other
setting must earn its place in the bench below: a gain of 20 % or more on the real build, with
non-overlapping ranges, confirmed on nfra. A tuned value is then re-checked at every Kata or
Talos upgrade, on a platform the pae team does not run, which is the price of keeping it.

## Bench: micro-configuration on the fly

`bench/` measures which Kata settings really change build speed, so that only a measured gain
leaves the defaults. Two extra handlers, `kata-bench` (emptyDir on virtiofs) and `kata-bench-bp`
(emptyDir `block-plain`), start with an empty virtiofsd flag list and accept the
`io.katacontainers.config.hypervisor.*` annotations listed in `kata_bench_annotations`
(`../talos-kata.tf`). Each pod brings its own flags, cache mode and VM size, so a new variant
needs no `terraform apply`. **Lab only**: a pod that may set hypervisor annotations steers its VM.

```sh
cd bench && go build -o ~/.local/bin/kata-bench .
kubectl apply -f ../tests/00-namespace.yaml          # namespace and the build context
kata-bench verify -v xattr-bp                        # virtiofsd command line seen on the node
kata-bench serve                                     # dashboard on http://127.0.0.1:8088
kata-bench run -v shipped,xattr-bp,bp-tp4 -w smallfiles -reps 5
```

- Variants: `bench/variants.json`, plus the ones created in the dashboard
  (`~/.local/state/arffornia-labs/bench/variants-custom.json`). `runc` and `runc-tmpfs` run without a
  VM: they are the reference every multiple is computed against. Each variant has a family
  (`runc`, `virtiofs`, `block`, `tmpfs`) that groups it on the dashboard.
- Expected values: `bench/expectations.json`, the multiple each family should show against `runc`
  (or each knob against `xattr-bp`), with its source. The dashboard marks a measure that falls
  outside.
- Workloads: `bench/workloads/*.yaml.tmpl`. A workload prints `BENCH <metric>=<value>`, `_s` lower
  is better, `_iops` and `_mbps` higher is better. The runner adds the pod start time.
- Results: `~/.local/state/arffornia-labs/bench/results.jsonl`, one line per run, with what the node
  looked like during the run: CPU stolen by Proxmox (steal), iowait, load, other VM pods running,
  whether the image was pulled.
- One run at a time, variants alternated at each repetition, so a drift of the host spreads over
  all of them.

The dashboard reads top down: key findings in plain words, the technology ladder (multiples of
`runc` on a log scale, measured against expected), the micro-configuration verdicts, then the
reliability checks. A run is set aside, still shown, when it failed, ran beside another VM pod,
saw more than 15 % steal, or is an outlier (3 MAD from its group median). An image pull only sets
aside the pod start time. A knob is proposed only with a gain of 20 % or more on the real build,
groups with a spread under 25 %, and min–max ranges that do not overlap. `shipped-via-bench` must
match `shipped`, and the knobs must not move the block-plain metrics (negative control): otherwise
the differences are noise.

Pitfalls of the measure:

- Nested virtualization inflates every VM exit, so FUSE round trips (virtiofs) look worse than on
  bare metal. Compare ratios inside one batch, and confirm a winner on nfra before adopting it.
- A fresh `block-plain` disk keeps writing for a while after mount (ext4 lazy inode table init,
  [kata#13310](https://github.com/kata-containers/kata-containers/issues/13310)).
- `build-rootless` pulls its base images from the internet at each run: look at the spread.
- Kata 4.4.0 drops `--thread-pool-size=1` from the shipped flags
  ([kata#14182](https://github.com/kata-containers/kata-containers/pull/14182)), so the default changes with
  the next Talos bump. `bench verify` shows what virtiofsd really got.

## Test matrix

Run from `tests/`.

| # | `kata_build` | Test | Expected |
|---|---|---|---|
| 0 | n/a, handler `kata` | `10-probe.yaml`, pod `probe-kata` | Reproduces nfra: `setcap refused`, `/scratch` on virtiofs |
| 1 | defaults (xattr, block-plain) | `10-probe.yaml`, pod `probe-kata-build` | `cap_setuid=ep`, `user.lab` read back, `trusted refused`, `/scratch` on `/dev/vd*` ext4 |
| 2 | defaults | `20-build-rootless.yaml` | Snapshotter `overlayfs`, build passes, unprivileged |
| 3 | if 2 fails | `30-build-rootful.yaml` | Rootful, privileged in the VM, no loop device: the floor if rootless stays broken |

```sh
kubectl apply -f tests/00-namespace.yaml -f tests/10-probe.yaml
kubectl -n kata-lab logs probe-kata-build
kubectl apply -f tests/20-build-rootless.yaml
kubectl -n kata-lab logs -f job/build-rootless
kubectl -n kata-lab delete job build-rootless   # before the next run
```

Reference points measured on nfra (post-mortem of 2026-12-03): backend build 177 s on runc,
about 29 min then failure on virtiofs, 270 s with the loop workaround. The lab node has
4 vCPU against 4 on the nfra workers, but the pods get 2 vCPU on both.

## Results

| # | Date | Outcome | Build time | Notes |
|---|---|---|---|---|
| 0 | 2026-12-07 | Reproduces nfra | n/a | `setcap refused`, `user.*` not supported, `/` and `/scratch` on virtiofs. 20 000 files: 14.9 s in `/tmp`, 12.8 s in `/scratch` |
| 1 | 2026-12-07 | Pass | n/a | `cap_setuid=ep`, `user.lab` read back, `trusted refused`, `/scratch` on `/dev/vdb` ext4. 20 000 files: 12.9 s in `/tmp`, 1.45 s in `/scratch` |
| 2 | 2026-12-07 | Pass | 35 s | Rootless, unprivileged, snapshotter `overlayfs`, no loop device |

## If it passes: what to propose for nfra

The same three pieces in `iac-talos` (`worker_patches` of `talos-cluster`), the RuntimeClass
`kata-build` in `nfra/argocd` (`core-platform/custom-runtime`), then for the pae-kata runner
`runtime_class_name = "kata-build"`, the rootless image again, `privileged = false`, and the
loop device removed from the webapp CI. Rolling back is setting `runtime_class_name = "kata"`.

## Refreshing the copied configuration

The copy must match the Kata version of the extension on the nodes. After a Talos bump:

```sh
curl -s https://factory.talos.dev/version/v<talos>/extensions/official | jq '.[] | select(.name == "siderolabs/kata-containers")'
crane export ghcr.io/siderolabs/kata-containers@<digest> - | tar -xO rootfs/usr/local/share/kata-containers/configuration.toml > kata/configuration-<kata>.toml
```

Talos 1.14.6 ships `ghcr.io/siderolabs/kata-containers:4.3.1`, digest
`sha256:dfd94e726b0ca516c198881c296d2f2fbce75ceb97244f3c1bdbba065bafd23e`.

## Links

- Talos extension: [README](https://github.com/siderolabs/extensions/blob/main/container-runtime/kata-containers/README.md)
- Kata: [Cloud Hypervisor config template](https://github.com/kata-containers/kata-containers/blob/4.3.1/src/runtime/config/configuration-clh.toml.in),
  [drop-in fragments](https://github.com/kata-containers/kata-containers/blob/4.3.1/src/runtime/README.md),
  [block emptyDir code](https://github.com/kata-containers/kata-containers/blob/4.3.1/src/runtime/virtcontainers/container.go)
- virtiofsd: [options](https://gitlab.com/virtio-fs/virtiofsd/-/blob/main/README.md),
  [xattr mapping](https://gitlab.com/virtio-fs/virtiofsd/-/blob/main/doc/xattr-mapping.md)
- Talos 1.14 documents: [CRICustomizationConfig](https://github.com/siderolabs/talos/blob/v1.14.6/pkg/machinery/config/types/cri/customization.go),
  [EtcFileConfig](https://github.com/siderolabs/talos/blob/v1.14.6/pkg/machinery/config/types/runtime/etc_file.go)
- BuildKit: [rootless on Kubernetes](https://github.com/moby/buildkit/blob/master/examples/kubernetes/job.rootless.yaml)
