# Runbook: node memory

What to do so that a node running out of memory evicts pods instead of the VM dying, and what
happened on 2026-11-29.

## Incident of 2026-11-29

All four VMs booted at 09:24 UTC (10:24 CET, the usual morning start of the lab). worker-01
stopped at **09:41:58 UTC** and booted again at 09:44:13.

| Fact | Value | Source |
|---|---|---|
| worker-01 `MemAvailable` at the last sample (09:41:27) | **9.3 GiB of 15.6 GiB** | node-exporter |
| worker-01 used memory (total minus available) | 6.3 GiB, flat since 09:30 | node-exporter |
| Kernel OOM kills on worker-01 in `syslog` and `syslog.1` (since 2026-11-23) | **none** | `/var/log` via the kubelet `logs/` proxy |
| Last lines before the reboot | kubelet retrying a CrowdSec init container, then nothing: no shutdown, no panic | same |
| Earlier lone VM deaths | worker-02 on 2026-11-23 at 09:21 (14 min after the morning boot, 7.4 GiB available in the guest); worker-01 and master-node on 2026-11-06 around 20:20 | `node_boot_time_seconds` over 30 days |
| Guest RAM already touched 17 min after boot (total minus free, page cache included) | master 5.1, worker-01 13.0, worker-02 23.0, worker-03 17.9 GiB: **59 GiB** | node-exporter |
| RAM given to the four Kubernetes VMs | 8 + 16 + 24 + 20 = **68 GiB** | node capacity |

**Root cause (probable): the Proxmox host ran out of memory and killed the QEMU process of
worker-01.** The guest had 9 GiB free, wrote no OOM message and did not shut down: something
outside it stopped it. The same pattern hit worker-02 a week earlier. The host also runs VM 108
(NixOS), VM 112 (Windows-SSD with a passed-through GPU, whose RAM is pinned in full) and the test
VMs 100, 105-107, 109-111 (draft PR #169). Proxmox does not give memory back to the host once a
guest has touched it, so after a boot the four Kubernetes VMs alone hold about 59 of their 68 GiB.
To confirm on the host, see "Steps for Brian" below.

What would have killed a node from the inside, and is fixed in Git now:

- Memory **limits** add up to 150 % of worker-01, 153 % of worker-02 and 136 % of worker-03.
  About 30 pods had **no memory request**: Prometheus (1.2 GiB), Argo CD (0.6 GiB controller),
  Cilium (460 MiB per node), Longhorn, cert-manager, MetalLB. On 2026-11-21 the scheduler put
  the test slot next to Arcane on worker-01, already at 80 %, and the node OOM killer stopped it
  (`playtest/pack/values.yaml`).
- The kubelet reserves nothing (`systemReserved`, `kubeReserved` empty) and evicts only at
  `memory.available < 100Mi`, so the kernel OOM killer acts before the kubelet does.
- The prod server (Arcane) used 13.7 GiB for a 12 GiB request. The kubelet evicts first the pods
  above their request, so the game server was the first candidate, ahead of any test pod.
- Nothing kept Arcane and the test slot (8 GiB heap) off the same node.
- Postgres was OOMKilled during the nightly WAL-G backup on 2026-11-23 and 2026-11-25 (worker-03,
  768Mi limit).
- Every kubelet target is scraped twice: a leftover Service `kube-system/monitoring-stack-kube-prom-kubelet`
  (2025-08, an older release) matches the same ServiceMonitor. That doubles the cAdvisor series
  in Prometheus and made per-pod sums read twice the real value.

## Fixes, by impact

1. **Host: stop overcommitting RAM** (Brian, Proxmox). The sum of the RAM of the VMs that run at
   the same time, plus the ZFS ARC, plus about 4 GiB for the host, must stay below the host's RAM.
   Nothing in the cluster can protect a VM the host kills.
2. **Kubelet: reserve memory and evict earlier** (Brian, kubeadm). See the steps below.
3. **Requests that match real use, priorities, placement** (this PR, Git):
   - every workload has a memory request and limit, sized from its 7-day working set (Argo CD,
     Cilium, cert-manager, MetalLB, Longhorn manager and UI, Prometheus and the stack, Vault
     injector, Loki sidecar, Keycloak DB);
   - requests raised where the working set was above them: Arcane 12 -> 14 GiB, Postgres
     256 -> 768 MiB (limit 1 GiB), GitLab webservice 2.3 -> 3.5 GiB, Immich server 0.5 -> 1 GiB;
   - requests lowered where they were far above use: Coder 4 GiB -> 512 MiB, Argo CD Image Updater
     512 -> 160 MiB, mc-backup 512 -> 128 MiB, Immich ML 1 GiB -> 512 MiB;
   - PriorityClasses (`k8s/config/kube-system/priorityclasses.yaml`): `arffornia-prod` (100000)
     for Arcane, the Velocity proxy, the website and Postgres; `arffornia-playtest` (-1000, never
     preempts) for staging and the test slot. Kyverno rejects any other class in the test
     namespaces, so PR code cannot outrank prod;
   - required pod anti-affinity in `server/base/values.yaml`: two `app.kubernetes.io/name: minecraft`
     pods (Arcane, the slot, Nexus) never share a node.
4. **Alerts** (this PR): `NodeMemoryHigh` (above 85 % for 10 min, warning) and `NodeMemoryPressure`
   (kubelet MemoryPressure condition, critical), next to the mixin's `NodeMemoryHighUtilization`
   (90 % for 15 min).
5. **Delete the duplicate kubelet Service** (Brian, one `kubectl delete`, below).

Not covered: the Longhorn instance managers (about 1.1 GiB per worker), engine images and CSI
sidecars are created by the Longhorn manager and have no memory setting. The kube-apiserver
(2 GiB), etcd and the other static pods on master-node are kubeadm manifests outside Git. Both are
node overhead: keep at least 1.5 GiB of each worker's allocatable unrequested. The website preview
slots (`arffornia-pr1..3`, under 100 MiB each) come from the Website PR chart and get the default
priority.

## Requests per node

Requests sum per node (GiB) with the pods where they ran on 2026-11-29 at 09:50 UTC.
Allocatable before is capacity minus 100Mi; after is capacity minus 1.5 GiB (step 2).

| Node | Capacity | Allocatable before / after | Requests before | Requests after |
|---|---|---|---|---|
| master-node | 7.8 | 7.7 / 6.3 | 0.7 (9 %) | 1.6 (25 %) |
| worker-01 | 15.6 | 15.5 / 14.1 | 6.0 (38 %) | 8.8 (62 %) |
| worker-02 | 23.5 | 23.4 / 22.0 | 20.0 (86 %) | 25.5 (116 %) |
| worker-03 | 19.3 | 19.2 / 17.8 | 16.7 (87 %) | 16.6 (93 %) |
| **Cluster** | 66.2 | 65.8 / 60.2 | 43.4 (66 %) | 52.4 (87 %) |

worker-02 cannot keep all its pods once Arcane asks 14.5 GiB: the scheduler places the rolled
pods (Argo CD, Postgres, GitLab...) on worker-01, which has 5 GiB free. Running pods are not moved
by a change of request, only when they restart. At 87 % of the cluster requested, the next big
workload stays Pending instead of filling a node: that is the intended behaviour, and the sign
that the cluster needs more RAM (or fewer apps) before it gets one.

## Steps for Brian

### 1. Confirm the host kill (Proxmox shell)

```sh
journalctl -k --since "2026-11-29 10:35" --until "2026-11-29 10:50" | grep -iE "out of memory|oom|killed process"
journalctl -k --since "2026-11-23 10:15" --until "2026-11-23 10:25" | grep -iE "out of memory|oom|killed process"
free -g
qm list                                   # MEMORY(MB) of each running VM
pct list; for c in $(pct list | awk 'NR>1{print $1}'); do pct config $c | grep -E '^memory'; done
awk '/^size|^c_max/ {printf "%s %.1f GiB\n", $1, $3/2^30}' /proc/spl/kstat/zfs/arcstats
```

A line `Out of memory: Killed process <pid> (kvm)` at 10:41 CET confirms it.

### 2. Make the host fit

In order of preference:

1. Stop or delete the test VMs (100, 105-107, 109-111) that PR #169 plans to delete anyway.
2. Cap the ZFS ARC if it is above a few GiB: `echo "options zfs zfs_arc_max=$((4*2**30))" > /etc/modprobe.d/zfs.conf && update-initramfs -u`, then reboot the host
   (or `echo $((4*2**30)) > /sys/module/zfs/parameters/zfs_arc_max` for now).
3. Do not run Windows-SSD (GPU, RAM pinned in full) while the cluster is up, or give it less RAM.
4. Keep `balloon: 0` on the Kubernetes VMs: ballooning takes RAM from a guest whose kubelet
   still counts it as allocatable.
5. Stagger the morning start (Datacenter > node > VM > Options > Start/Shutdown order, startup
   delay) so four JVM and Longhorn starts do not fault in all guest RAM at once.

Rule to keep: `sum(RAM of VMs running together) + ARC max + 4 GiB <= host RAM`.

### 3. Kubelet reservations and eviction thresholds (kubeadm)

The kubelet reads `/var/lib/kubelet/config.yaml`, which `kubeadm upgrade` rewrites from the
`kube-system/kubelet-config` ConfigMap. Change the ConfigMap, then pull it on each node, so an
upgrade keeps it.

```sh
kubectl -n kube-system get cm kubelet-config -o yaml > kubelet-config.backup.yaml
kubectl -n kube-system edit cm kubelet-config
```

Add under `data.kubelet`. `evictionHard` replaces the defaults, so the disk signals are repeated.

```yaml
systemReserved:
  memory: 512Mi
kubeReserved:
  memory: 512Mi
evictionHard:
  memory.available: 500Mi
  nodefs.available: 10%
  nodefs.inodesFree: 5%
  imagefs.available: 15%
  imagefs.inodesFree: 5%
evictionSoft:
  memory.available: 1Gi
evictionSoftGracePeriod:
  memory.available: 1m
evictionMaxPodGracePeriod: 60
```

Then one node at a time, workers first:

```sh
NODE=worker-01
kubectl debug node/$NODE --profile=sysadmin --image=busybox:1.37 -i --attach=true -- chroot /host sh -eu -c '
  cp /var/lib/kubelet/config.yaml /var/lib/kubelet/config.yaml.bak-2026-11-29
  kubeadm upgrade node phase kubelet-config
  systemctl restart kubelet'
kubectl get pods -o name | grep node-debugger | xargs -r kubectl delete
kubectl get --raw /api/v1/nodes/$NODE/proxy/configz | jq '.kubeletconfig | {systemReserved, kubeReserved, evictionHard, evictionSoft}'
kubectl get node $NODE -o jsonpath='{.status.allocatable.memory}{"\n"}'   # capacity minus 1.5Gi
```

`enforceNodeAllocatable` stays `[pods]`: the reservations lower what pods may use without
creating cgroups for the system and kube daemons.

Rollback: `cp /var/lib/kubelet/config.yaml.bak-2026-11-29 /var/lib/kubelet/config.yaml && systemctl restart kubelet`
through the same `kubectl debug`, and `kubectl apply -f kubelet-config.backup.yaml`.

### 4. Delete the duplicate kubelet Service

```sh
kubectl -n kube-system delete svc monitoring-stack-kube-prom-kubelet
kubectl -n kube-system delete endpoints monitoring-stack-kube-prom-kubelet --ignore-not-found
```

Nothing in Git or in the running operator recreates it (the operator manages
`kube-prometheus-stack-kubelet`). Prometheus drops about 26k of its 195k head series.

## When an alert fires

- `NodeMemoryHigh`: `kubectl top pods -A --sort-by=memory | head`, and check which pods use more
  than they request (they are evicted first). Scale down the test slot (`playtest down slot`) if it
  shares the pressure.
- `NodeMemoryPressure`: the kubelet is evicting. `kubectl get events -A --field-selector reason=Evicted`.
  The `arffornia-playtest` pods go first, `arffornia-prod` last.
- A VM that disappears with free memory in the guest: the host, see step 1.
