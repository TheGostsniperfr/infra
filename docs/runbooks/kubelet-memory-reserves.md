# Runbook: kubelet memory reserves and eviction thresholds

worker-01 (16 GiB) died from memory pressure on 2026-11-29 (docs#83). The kubelets ran with no
`systemReserved`, no `kubeReserved` and the default hard eviction threshold
(`memory.available<100Mi`). The pods' cgroup (`kubepods`) could then take the whole VM, so the
kernel and the kubelet starved before the kubelet evicted anything.

This runbook sets, on every node:

| Setting | Value | Effect |
|---|---|---|
| `systemReserved.memory` | `512Mi` | Kept for the OS: systemd, journald, sshd |
| `kubeReserved.memory` | `768Mi` | Kept for the kubelet, containerd and the container shims |
| `evictionSoft.memory.available` | `1Gi`, grace `1m30s` | The kubelet evicts pods above their request, lowest priority first, with up to 60 s to stop |
| `evictionHard.memory.available` | `512Mi` | Immediate eviction |
| `evictionMaxPodGracePeriod` | `60` | Cap on the grace period a soft eviction gives a pod |

With `enforceNodeAllocatable: [pods]` (the default), `kubepods` is capped at capacity minus the two
reserves: pods together can no longer take the memory the OS and the kubelet need. When they hit
that cap, the kernel OOM killer picks inside `kubepods`, BestEffort and Burstable pods first.
The numbers and the per-node budget are in [../capacity/memory-budget.md](../capacity/memory-budget.md).

Setting any `evictionHard` signal zeroes the defaults of the signals not listed, so the
disk and inode defaults are written out too.
Docs: https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/ ,
https://kubernetes.io/docs/tasks/administer-cluster/reserve-compute-resources/

The nodes are kubeadm on Ubuntu and are not managed as code. kubeadm keeps the kubelet
configuration in the ConfigMap `kube-system/kubelet-config` and rewrites
`/var/lib/kubelet/config.yaml` from it on `kubeadm upgrade`, so the change goes into the
ConfigMap first, then onto each node. This file is the record of the change.
Docs: https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-reconfigure/#applying-kubelet-configuration-changes

## 0. Read-only checks first

1. Real capacity of each node, against the table in the budget (7.75, 15.6, 23.5 and 19.3 GiB on 2026-12-05):
   ```sh
   kubectl get nodes -o custom-columns=NODE:.metadata.name,CAPACITY:.status.capacity.memory,ALLOCATABLE:.status.allocatable.memory
   ```
2. What the kubelets run with today:
   ```sh
   kubectl get --raw /api/v1/nodes/worker-01/proxy/configz | jq '.kubeletconfig | {systemReserved, kubeReserved, evictionHard, evictionSoft, enforceNodeAllocatable}'
   ```
3. On the Proxmox host, that no worker has a balloon and that the VMs fit in the host's RAM. A
   balloon or a host OOM kill also looks like "the VM died from RAM":
   ```sh
   for id in $(qm list | awk 'NR>1 {print $1}'); do qm config $id | grep -E '^(name|memory|balloon):' | tr '\n' ' '; echo; done
   free -g; journalctl -k --since 2026-11-29 --until 2026-11-30 | grep -i -E 'oom|killed process'
   ```
   For a Kubernetes worker, `balloon: 0` (the kubelet reads its capacity once, at start).
   If the guests' disks are on ZFS, the ARC also takes host RAM (`cat /sys/module/zfs/parameters/zfs_arc_max`,
   0 means half the RAM on older installs): count it in `host.reserved_gib`. Write the host RAM
   and the real guest sizes into `docs/capacity/memory-budget.yaml`, so `make memory-budget`
   checks them.

## 1. The ConfigMap

```sh
kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}' > /tmp/kubelet.yaml
cp /tmp/kubelet.yaml /tmp/kubelet.yaml.orig
yq -i '
  .systemReserved.memory = "512Mi" |
  .kubeReserved.memory = "768Mi" |
  .evictionHard = {"memory.available": "512Mi", "nodefs.available": "10%", "nodefs.inodesFree": "5%", "imagefs.available": "15%", "imagefs.inodesFree": "5%"} |
  .evictionSoft = {"memory.available": "1Gi"} |
  .evictionSoftGracePeriod = {"memory.available": "1m30s"} |
  .evictionMaxPodGracePeriod = 60
' /tmp/kubelet.yaml
diff /tmp/kubelet.yaml.orig /tmp/kubelet.yaml
kubectl -n kube-system create cm kubelet-config --from-file=kubelet=/tmp/kubelet.yaml --dry-run=client -o yaml \
  | kubectl apply --server-side --force-conflicts -f -
```

The diff must show only these keys. The filter is the same for mikefarah yq and the Python yq;
with the Python one, use `yq -y -i` or it writes JSON.

## 2. Each node, one at a time

Workers first, the busiest last, then master-node. A kubelet restart does not stop the pods; a
lower allocatable only applies to pods scheduled afterwards.

```sh
NODE=worker-01
kubectl debug node/$NODE --profile=sysadmin --image=busybox:1.37 -i --attach=true -- chroot /host sh -eu -c '
  cp /var/lib/kubelet/config.yaml /var/lib/kubelet/config.yaml.before-reserves
  kubeadm upgrade node phase kubelet-config
  systemctl restart kubelet
  sleep 5; systemctl is-active kubelet'
kubectl get pods -o name | grep node-debugger | xargs -r kubectl delete
kubectl get --raw /api/v1/nodes/$NODE/proxy/configz | jq '.kubeletconfig | {systemReserved, kubeReserved, evictionHard, evictionSoft}'
kubectl get node $NODE -o jsonpath='{.status.allocatable.memory}{"\n"}'
```

`is-active` prints `active`, configz shows the new values, and allocatable is capacity minus
1792Mi (both reserves plus the hard threshold).

## Rollback

On the node, through the same `kubectl debug` command:
`cp /var/lib/kubelet/config.yaml.before-reserves /var/lib/kubelet/config.yaml && systemctl restart kubelet`.
For the ConfigMap: `kubectl -n kube-system create cm kubelet-config --from-file=kubelet=/tmp/kubelet.yaml.orig --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -`.
