# Memory budget per node

worker-01 (16 GiB) died from memory pressure on 2026-11-29 (docs#83). Memory limits were
overcommitted 136-153 % per worker, about 30 pods had no limit (Prometheus among them), and the
kubelets reserved nothing for the OS. This page is the budget that replaced that state: what each
worker keeps for itself, what the pods ask for, and what does not fit.

Sizing rule (owner decision, 2026-12-05): prod has no players yet, at most 5 beta testers soon.
One prod game backend (arcane), the proxy, the website, staging and the on-demand test slot.
Requests follow measured use, not big margins; if RAM gets short later, it is handled then.

Requests and limits come from the manifests in this repo (see [How it is computed](#how-it-is-computed))
and were checked against 7 days of `container_memory_working_set_bytes` on 2026-12-05.

## The three layers that keep a VM alive

1. **Kubelet reserves and eviction** ([runbook](../runbooks/kubelet-memory-reserves.md)). The
   pods' cgroup is capped at capacity minus 1.25 GiB, so pods can no longer starve the kernel,
   containerd or the kubelet. The kubelet evicts below 1 GiB available (soft, 90 s grace) and
   512 MiB (hard). Before that, the kernel OOM killer acted at the VM level.
2. **Requests and limits on every long-running container.** Requests are what the scheduler
   counts, so they are set at the usual working set, not at a floor. Limits cap a leak.
3. **Priorities** (`k8s/config/kube-system/priorityclasses.yaml`). They decide which pod the
   scheduler preempts and which one the kubelet evicts first:

   | Class | Value | Who |
   |---|---|---|
   | `system-node-critical`, `system-cluster-critical`, `longhorn-critical` | 2000001000, 2000000000, 1000000000 | Cilium, CoreDNS, CSI, Longhorn (upstream) |
   | `platform-critical` | 1000000 | Argo CD, Vault, VSO, cert-manager, Envoy Gateway and its proxy, Keycloak and its DB, Postgres and its operator, MetalLB, Kyverno admission |
   | `game-server` | 900000 | The prod server arcane, the test slot, Velocity, the prod website API |
   | `observability` | 100000 | Prometheus, Alertmanager, Grafana, Loki, Alloy, node-exporter, kube-state-metrics, CrowdSec agents |
   | none | 0 | Every other app: GitLab, Coder, Immich, Nextcloud, staging... |
   | `batch` | -100000, never preempts | GitLab CI jobs, the photo-ai daily scan |

   Platform sits above the game servers because they cannot run without it (secrets, ingress,
   database). Observability sits above the unclassified apps so the memory alerts survive the
   pressure they report. Test environments (`arffornia.com/env`) may only use `batch` or no class,
   and `game-server` in `arffornia-slot` (Kyverno, `k8s/config/kyverno/policy/arffornia-envs.yaml`).

## Big JVMs

The Minecraft servers are the only pods that cannot shrink. They are **Guaranteed** (every container
and init container has requests equal to limits, CPU included), so the OOM killer and the kubelet
pick every other pod first. The limit is the heap plus **2.5 GiB off-heap** for this pack:
metaspace and code cache of about 325 mods, direct buffers capped with `-XX:MaxDirectMemorySize=1g`
(the default is the heap size), GC structures and thread stacks.

Measured on arcane on 2026-12-05 (12G heap, nobody online, world loaded):
- live heap after a full GC: 3.8 GiB (`spark heapsummary`);
- off-heap: 1.7 GiB (total Rss of `/proc/<java pid>/smaps` minus the Rss of the heap mapping; the
  image is a JRE, so there is no `jcmd`);
- the pod used 13.6 GiB at p95 over 7 days, almost all of it the 12G heap, which `-Xms` pins.

A 7G heap leaves G1 about 3 GiB above that live set for 5 players loading chunks.

| Pod | Heap (`-Xmx`) | Server container | Sidecar | Pod (request = limit) | CPU |
|---|---|---|---|---|---|
| arffornia-server-arcane | 7G (was 12G) | 9.5 GiB | mc-backup 512Mi | 10 GiB | 3.5 |
| arffornia-slot (on demand) | 6G, starts at 1G | 8.5 GiB | none | 8.5 GiB | 2 |
| Velocity (Burstable) | 512M | 512Mi / 1Gi | | 0.5 / 1 GiB | |

nexus is off (`k8s/apps/arffornia/server/kustomization.yaml`). A required pod anti-affinity on the
label `arffornia.com/memory-class: big-jvm` (all namespaces) keeps two big JVMs off the same worker.

Signs the heap is too small once players are on: `Can't keep up!` in the log during play, or
`spark health --memory` showing the old generation near the max after GCs. Raise
`minecraftServer.memory` and the limit together (limit = heap + 2.5 GiB).

## Per node

The workers are not the same size. Reserves are the same everywhere: allocatable is capacity minus
1792 MiB (`systemReserved` 512, `kubeReserved` 768, `evictionHard` 512).

| Node | Capacity | Allocatable after the change |
|---|---|---|
| master-node | 7.75 GiB | 6.0 GiB |
| worker-01 | 15.6 GiB | 13.9 GiB |
| worker-02 | 23.5 GiB | 21.7 GiB |
| worker-03 | 19.3 GiB | 17.6 GiB |
| **Workers** | **58.4 GiB** | **53.2 GiB** |

DaemonSets on each worker (request / limit, MiB): cilium 448/1024, cilium-envoy 64/512,
longhorn-manager 200/800, alloy 178/512, crowdsec-agent 128/250, csi-smb-node 60/400,
metallb speaker 48/128, node-exporter 32/96: about 1.1 GiB of requests per worker.
Longhorn's instance managers (volume engines and replicas) are created by Longhorn without a
memory request or limit and use about 1 GiB per worker that the scheduler does not see.

The control plane (master-node) only runs DaemonSets and the static control-plane pods
(kube-apiserver about 2 GiB). The same reserves apply to it through the kubelet ConfigMap.

## Everything else (pods that can land on any worker)

| Group | Requests | Limits |
|---|---|---|
| `platform-critical` (incl. Garage 128/128, Envoy proxy 160/1024, 4 PgBouncer pods 100/100 each: operator defaults, assumed) | 5.5 GiB | 14.6 GiB |
| `system-*` (cilium-operator, csi-smb controller, CoreDNS x2 at kubeadm's 70/170 MiB) | 0.4 GiB | 2.0 GiB |
| `game-server` (Velocity, prod website) | 1.0 GiB | 2.0 GiB |
| `observability` (Prometheus 1.25/2.5 GiB, Loki, Grafana...) | 2.2 GiB | 5.3 GiB |
| Unclassified apps | 14.2 GiB | 35.4 GiB |
| **Total** | **23.3 GiB** | **59.3 GiB** |

Largest unclassified apps (requests / limits): GitLab 5.4 / 12.7 GiB, Coder 4 / 4 GiB (Guaranteed),
Immich 1.8 / 11.1 GiB, Nextcloud 1.0 / 2.8 GiB, photo-ai 0.6 / 2.1 GiB, staging 0.4 / 1.0 GiB.
Not counted: CI job pods (2 at a time, 288 MiB / 2.25 GiB each with the helper), Coder workspaces
(their template lives in Coder, not here), the playtest previews pr1-pr3 when a PR is up.

## Does it fit

| Running | Requests on the workers | Allocatable | Spare |
|---|---|---|---|
| arcane | about 37 GiB (10 + 23.3 + 3.4 of DaemonSets) | 53.2 GiB | about 16 GiB |
| arcane + test slot | about 45.5 GiB | 53.2 GiB | about 7.5 GiB |

Everything fits with the slot up. The limits are above allocatable: Burstable pods that all peak at
once get OOM-killed inside the pods' cgroup, lowest QoS first, and the VM stays up. If the scheduler
runs short, the priorities pick what stays Pending: unclassified apps first, then observability.

Ways out if RAM gets short later: a bigger heap for arcane once players need it (it fits on
worker-02 or worker-03), trim the apps (Coder's 4 GiB request, Immich machine learning, GitLab when
unused), or more RAM on worker-01.

## The check in CI

`make memory-budget` (`tools/memory-budget`, run by `.github/workflows/memory-budget.yml` on every
PR that touches `k8s/`, `charts/` or the inputs) renders what Argo CD deploys and fails when:

- a pod no longer fits: every replica is placed on the workers, biggest first, on the worker with
  the most free memory, with 5 % of each worker's allocatable kept free and the DaemonSets and
  Longhorn's instance managers taken off every worker first. Big JVMs never share a worker;
- a long-running container has no memory request or limit (exceptions go in `allow_no_limit`,
  with the reason);
- a pod labelled `arffornia.com/memory-class: big-jvm` is not Guaranteed;
- a Kubernetes VM has a Proxmox balloon, or the guests plus the host reserve outgrow the
  Proxmox host.

What it cannot read from the manifests is in
[memory-budget.yaml](memory-budget.yaml): node capacities, kubelet reserves, the Proxmox host and
its guests, and the pods made outside Git (Garage's remote chart, CI jobs, Envoy's proxy,
CoreDNS, the ApplicationSets: test slot, website previews pr1-pr3, the platform team apps).
It counts the worst case, everything up at once: on 2026-12-09 that is 47.3 GiB of requests
(DaemonSets on every worker included) and about 0.1 GiB free per worker beyond the 5 % headroom.
The next request of a few hundred MiB fails the check: trim something first (see below). Update it when a VM is resized. **The host RAM is not recorded anywhere yet**: until
`host.memory_gib` is set, the host check only warns. The guests add up to 69.5 GiB
(master 8, workers 16 + 24 + 20, edge 1.5).

The check proves the budget is possible, not that the scheduler found it: on 2026-12-09
worker-01 had 96 % and worker-03 99 % of their allocatable requested while worker-02 had 28 %,
because pods do not move once scheduled. `NodeMemoryRequestsNearFull` (over 95 % requested for
30 minutes) reports that live state.

## How it is computed

```sh
for d in $(find k8s/config -name kustomization.yaml -not -path '*/charts/*' -exec dirname {} \;); do
  kustomize build --enable-helm --load-restrictor=LoadRestrictionsNone "$d"
done
```

For each Deployment, StatefulSet and DaemonSet (and the Prometheus, Alertmanager and `postgresql`
custom resources, with their sidecars), the pod's request is the larger of the sum of its
containers and its largest init container, times its replicas. Jobs, Helm test pods (Argo CD does
not run `helm.sh/hook: test`), n8n (0 replicas) and the Windows CSI DaemonSet are left out. Shared
kustomize components (`k8s/config/arffornia/playtest/{pack-files,postgres,seed}`) are counted once
per Application that uses them.

## After the change: check against reality

```sh
kubectl get nodes -o custom-columns=NODE:.metadata.name,CAPACITY:.status.capacity.memory,ALLOCATABLE:.status.allocatable.memory
kubectl describe nodes | grep -A6 'Allocated resources'
kubectl get pods -A --field-selector status.phase=Pending
```

In Prometheus, real use against requests per pod, to move requests to the p95 of their working
set after a week:
`quantile_over_time(0.95, (sum by (namespace, pod) (max by (namespace, pod, container) (container_memory_working_set_bytes{container!="", container!="POD"})))[7d:5m]) / sum by (namespace, pod) (kube_pod_container_resource_requests{resource="memory"})`.
The `max by container` matters: each container has two cAdvisor series here, and a plain `sum` doubles
the result.
Alerts: `NodeMemoryNearEviction` (under 2 GiB available for 2 minutes) and `NodeMemoryEvicting`
(the node reports MemoryPressure) in `k8s/config/monitoring/rules/nodes-and-containers.yaml`.
