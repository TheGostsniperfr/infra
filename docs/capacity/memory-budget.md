# Memory budget per node

worker-01 (16 GiB) died from memory pressure on 2026-11-29 (docs#83). Memory limits were
overcommitted 136-153 % per worker, about 30 pods had no limit (Prometheus among them), and the
kubelets reserved nothing for the OS. This page is the budget that replaced that state: what each
worker keeps for itself, what the pods ask for, and what does not fit.

The numbers are computed from the manifests in this repo (`kustomize build --enable-helm` of every
Application, see [How it is computed](#how-it-is-computed)), not from live usage: the cluster was
off when it was written. Assumptions are marked.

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
   | `game-server` | 900000 | Prod servers arcane and nexus, the test slot, Velocity, the prod website API |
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
pick every other pod first. The limit is the heap plus **3 GiB off-heap** for this pack: metaspace
and code cache of about 300 mods, direct buffers capped with `-XX:MaxDirectMemorySize=1g` (the
default is the heap size), GC structures and thread stacks. NMT is on
(`-XX:NativeMemoryTracking=summary`) to measure the real off-heap use and tune the 3 GiB:
`kubectl exec -n arffornia-slot deploy/arffornia-slot-minecraft -- jcmd 1 VM.native_memory summary`.

| Pod | Heap (`-Xmx`) | Server container | Sidecar | Pod (request = limit) | CPU |
|---|---|---|---|---|---|
| arffornia-server-arcane | 9G (was 12G) | 12Gi | mc-backup 512Mi | 12.5 GiB | 3.5 |
| arffornia-server-nexus | 9G (was 12G) | 12Gi | none | 12 GiB | 3 |
| arffornia-slot (on demand) | 8G | 11Gi | none | 11 GiB | 2 |
| Velocity (Burstable) | 512M | 768Mi / 1Gi | | 0.75 / 1 GiB | |

A 16 GiB worker holds 12.9 GiB of pods next to its DaemonSets, so a 12G heap (15 GiB with its
off-heap) cannot be guaranteed there. The prod heap went down to 9G; raising it needs a bigger
worker. A required pod anti-affinity on the label `arffornia.com/memory-class: big-jvm` (all
namespaces) keeps two of them off the same worker. A fourth big JVM would stay Pending.

## Per worker (16 GiB VM)

Assumption: a 16 GiB VM reports about 15.6 GiB of capacity (`MemTotal`). Check it with the first
command of the runbook and redo the arithmetic if it differs.

| | MiB | GiB |
|---|---|---|
| Capacity (assumed) | 15974 | 15.6 |
| `systemReserved` | 512 | 0.5 |
| `kubeReserved` | 768 | 0.75 |
| `evictionHard` memory.available | 512 | 0.5 |
| **Allocatable** | **14182** | **13.85** |
| `evictionSoft` memory.available (90 s grace) | 1024 | 1.0 |
| DaemonSets, requests / limits | 966 / 3722 | 0.94 / 3.63 |
| Left for pods, by request | 13216 | 12.9 |

DaemonSets on each worker (request / limit, MiB): cilium 256/1024, cilium-envoy 64/512,
longhorn-manager 200/800, alloy 178/512, crowdsec-agent 128/250, csi-smb-node 60/400,
metallb speaker 48/128, node-exporter 32/96. Longhorn's instance managers (volume engines and
replicas) are created by Longhorn without a memory request or limit: assume a few hundred MiB per
worker of real use that the scheduler does not see.

The control plane (master-node) is not in this table: its RAM is not recorded here and it only
runs DaemonSets and the static control-plane pods. The same reserves apply to it through the
kubelet ConfigMap.

### Placement with both prod servers up (slot off)

| Worker | Pods | Requests | % of allocatable | Limits | % of allocatable |
|---|---|---|---|---|---|
| A | arcane + DaemonSets | 13766 MiB | 97 % | 16522 MiB | 116 % |
| B | nexus + DaemonSets | 13254 MiB | 93 % | 16010 MiB | 113 % |
| C | everything else that fits + DaemonSets | 14182 MiB | 100 % | about 37 GiB | about 260 % |

Limits above allocatable on worker C are Burstable pods: if they all peak at once, the kernel
OOM killer stops some of them inside the pods' cgroup, and the VM stays up. On A and B the
Guaranteed server is the last candidate.

With the test slot up as well, worker C hosts it (12230 MiB with the DaemonSets, 86 %; limits
106 %) and almost nothing else fits.

## Everything else (pods that can land on any worker)

| Group | Requests | Limits |
|---|---|---|
| `platform-critical` (incl. Garage 128/128, Envoy proxy 160/1024, 4 PgBouncer pods 100/100 each: operator defaults, assumed) | 5.3 GiB | 13.9 GiB |
| `system-*` (cilium-operator, csi-smb controller, CoreDNS x2 at kubeadm's 70/170 MiB) | 0.4 GiB | 2.0 GiB |
| `game-server` (Velocity, prod website) | 1.25 GiB | 2.0 GiB |
| `observability` (Prometheus 1.5/3 GiB, Loki, Grafana...) | 2.4 GiB | 5.8 GiB |
| Unclassified apps | 14.2 GiB | 35.4 GiB |
| **Total** | **23.6 GiB** | **59.2 GiB** |

Largest unclassified apps (requests / limits): GitLab 5.4 / 12.7 GiB, Coder 4 / 4 GiB (Guaranteed),
Immich 1.8 / 11.1 GiB, Nextcloud 1.0 / 2.8 GiB, photo-ai 0.6 / 2.1 GiB, staging 0.4 / 1.0 GiB.
Not counted: CI job pods (2 at a time, 288 MiB / 2.25 GiB each with the helper), Coder workspaces
(their template lives in Coder, not here), the playtest previews pr1-pr3 when a PR is up.

## What does not fit

| Running | Room for "everything else" | Needed | Short |
|---|---|---|---|
| arcane only | 26.2 GiB | 23.6 GiB | fits, 2.6 GiB spare |
| arcane + nexus | 14.2 GiB | 23.6 GiB | **9.4 GiB** |
| arcane + nexus + slot | 3.2 GiB | 23.6 GiB | **20.4 GiB** |

Three workers of 16 GiB hold one big JVM plus every app, not two. The memory the nodes were
missing on 2026-11-29 was hidden by requests far below real use. With honest requests the
scheduler no longer overcommits: what does not fit stays Pending, and the priorities pick what
that is. Unclassified apps go first (the game servers preempt them), then observability. Platform
pods can preempt a game server, which is right: a game server without Vault or the gateway is
down anyway.

Ways out, for the owner to pick:
- more RAM per worker: 24 GiB workers give 3 x 8 GiB more allocatable, enough for both prod
  servers and every app, and room for the old 12G heap;
- a fourth worker, which also takes the slot;
- run one prod backend until there are players (nexus scaled to 0 frees 12 GiB);
- trim the apps: Coder's 4 GiB request, Immich machine learning, GitLab when unused.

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
`quantile_over_time(0.95, sum by (namespace, pod) (container_memory_working_set_bytes{container!=""})[7d:5m]) / sum by (namespace, pod) (kube_pod_container_resource_requests{resource="memory"})`.
Alerts: `NodeMemoryNearEviction` (under 2 GiB available for 2 minutes) and `NodeMemoryEvicting`
(the node reports MemoryPressure) in `k8s/config/monitoring/rules/nodes-and-containers.yaml`.
