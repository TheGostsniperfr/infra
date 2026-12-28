# Runbook: move the LAN to the IP plan

Moves every host to its address in [`docs/network/ip-plan.md`](../network/ip-plan.md), then shrinks
the box's DHCP pool. One step per maintenance window, in this order: each one frees an address a
later step needs (the switch holds `.31`, which worker-01 takes).

All hosts get their address from the Bbox DHCP: a move is a static DHCP rule (Réglages avancés >
DHCP IPv4 > static IP rules) and a reboot or lease renewal. The Ubuntu nodes use DHCP through
netplan (`/etc/netplan/50-cloud-init.yaml`, `dhcp4: true`) and kubelet has no `--node-ip`, so
kubelet picks the new address up by itself.

Do it **on site**: two steps can cut remote access (master-node, Proxmox).

After each step, update the "Migration status" table of `ip-plan.md` in the same PR as the files
that pin the old address.

## 1. Switch TL-SG105E: `.31` to `.2`

1. Box: static rule for the switch's MAC on `.2`.
2. Power-cycle the switch, or renew from its web UI. Short LAN cut.
3. Check `http://192.168.1.2`.

## 2. Workstation: `.86` to `.21`

1. Box: static rule for the workstation VM's MAC (`BC:24:11:E3:D6:77`, VM 108) on `.21`.
2. Reboot the VM.
3. Box: point the (disabled) NAT rules that target `.86` at `.21`, or delete them: Sunshine 9-15,
   SSH 18, MediaMTX 27-28.
4. Moonlight and any SSH client: new address. Tailscale is unaffected.

## 3. Workers: `.168 .142 .127` to `.31 .32 .33`, one at a time

For worker-01 (`.168` to `.31`, MAC `BC:24:11:4C:32:65`), then worker-02 (`.142` to `.32`,
`BC:24:11:12:D6:9F`), then worker-03 (`.127` to `.33`, `BC:24:11:88:DF:7F`):

1. Longhorn: every volume healthy, so a node can leave.
2. `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data`
3. Box: static rule for its MAC on the new address.
4. Reboot the VM from Proxmox.
5. `kubectl get node <node> -o wide`: the new InternalIP, `Ready`. Cilium and Longhorn pods on it
   are running.
6. `kubectl uncordon <node>`, wait for Longhorn to rebuild replicas before the next node.

Box NAT rule 22 (SSH to worker-03, disabled): delete it.

## 4. master-node: `.73` to `.30`

The API server address is written in every kubeconfig, in the API server and etcd certificates,
in etcd's peer URL and in Cilium (`k8sServiceHost`, kube-proxy replacement). The cluster is down
during this step. The commands run as root on master-node, through the Proxmox console.

### Before

1. etcd snapshot, kept off the node:
   ```sh
   ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
     --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt \
     --key=/etc/kubernetes/pki/etcd/server.key snapshot save /root/etcd-before-reip.db
   cp -a /etc/kubernetes /root/kubernetes-before-reip
   ```
2. Argo CD: disable auto-sync of the Application `kube-system` (Cilium, `k8s/apps/kube-system.yaml`),
   so it does not revert the manual change of step 9.
3. Prepare, not merged yet, the PR that changes `k8s/config/kube-system/values.yaml`
   (`k8sServiceHost: 192.168.1.30`) and the etcd metrics URL in `k8s/config/monitoring/README.md`.

### Move

4. Box: static rule for master-node's MAC (`BC:24:11:C9:49:E0`) on `.30`.
5. Certificates for the new address. Remove the old ones, then let kubeadm sign new ones:
   ```sh
   cd /etc/kubernetes/pki
   mv apiserver.crt apiserver.key etcd/server.crt etcd/server.key etcd/peer.crt etcd/peer.key /root/
   kubeadm init phase certs apiserver --apiserver-advertise-address 192.168.1.30
   kubeadm init phase certs etcd-server --config <(kubeadm config print init-defaults | sed 's/1.2.3.4/192.168.1.30/; s/name: node/name: master-node/')
   kubeadm init phase certs etcd-peer   --config <(kubeadm config print init-defaults | sed 's/1.2.3.4/192.168.1.30/; s/name: node/name: master-node/')
   openssl x509 -in apiserver.crt -noout -ext subjectAltName   # must list 192.168.1.30
   ```
6. Replace the address in the static Pods and kubeconfigs:
   ```sh
   grep -rl 192.168.1.73 /etc/kubernetes | xargs sed -i 's/192\.168\.1\.73/192.168.1.30/g'
   ```
7. `reboot`. The VM comes back on `.30` and kubelet restarts the static Pods.
8. etcd still announces its old peer URL:
   ```sh
   etcdctl ... member list            # same flags as step 1
   etcdctl ... member update <id> --peer-urls=https://192.168.1.30:2380
   ```
9. Cilium, with the master's own kubeconfig (it does not need the Pod network):
   ```sh
   export KUBECONFIG=/etc/kubernetes/admin.conf
   kubectl -n kube-system set env ds/cilium KUBERNETES_SERVICE_HOST=192.168.1.30
   kubectl -n kube-system set env deploy/cilium-operator KUBERNETES_SERVICE_HOST=192.168.1.30
   ```
10. Cluster objects that carry the address:
    ```sh
    kubectl -n kube-public get cm cluster-info -o yaml | sed 's/192\.168\.1\.73/192.168.1.30/' | kubectl apply -f -
    kubectl -n kube-system get cm kubeadm-config -o yaml | grep 192.168.1.73   # edit if any
    ```
11. On each worker, through `kubectl debug node/<node> --profile=sysadmin` or the Proxmox
    console: `sed -i 's/192\.168\.1\.73/192.168.1.30/' /etc/kubernetes/kubelet.conf`, then
    `systemctl restart kubelet`.

### After

12. `kubectl get nodes`: all `Ready`. `kubectl get pods -A | grep -v Running`: nothing stuck.
13. Merge the PR of step 3, re-enable auto-sync. Argo CD now agrees with the cluster.
14. Workstation `~/.kube/config`: server `https://192.168.1.30:6443`.
15. Box: NAT rules 5, 6 and 8 target `.73`. Delete them, they are all disabled.

Rollback: restore `/root/kubernetes-before-reip` to `/etc/kubernetes`, remove the box rule and
reboot on `.73`. The etcd snapshot is the last resort (`etcdutl snapshot restore`).

## 5. Proxmox: `.49` to `.10`

The host has a static address, set on the host itself, not by the box. A mistake in
`/etc/network/interfaces` cuts all remote access: keep a screen and keyboard on it.

1. Stop the Kubernetes cluster first or accept the SMB volumes failing until step 5.
2. `/etc/network/interfaces`: `address 192.168.1.10/24` on `vmbr0`. `/etc/hosts`: the node's name
   on `192.168.1.10`. `ifreload -a`.
3. `pvecm updatecerts --force`, then `systemctl restart pveproxy`. The cluster CA does not change,
   so `terraform/homelab/certs/pve-root-ca.pem` stays valid.
4. `terraform/homelab/variables.tf`: `proxmox_endpoint = "https://192.168.1.10:8006/"`.
5. SMB volumes: their server is the Proxmox host. A PersistentVolume's CSI `source` cannot be
   edited, so each PV is recreated with `//192.168.1.10/...` (they are `Retain`, the data stays
   on the NAS):
   `k8s/config/csi-driver-smb/nas-pvs.yaml`, `k8s/config/csi-driver-smb/smb-storageclass.yaml`,
   `k8s/config/immich/nas-pv.yaml`, and the path in `docs/runbooks/arffornia-world-backups.md`.
   Scale the users down, delete the PVC and PV, merge the PR, let Argo CD recreate them, scale up.
6. Box: delete NAT rule 7 (Proxmox, disabled). The WOL proxy works on the MAC, nothing to change.
7. Proxmox mobile app and Tailscale clients: new address. `.10` is inside the tailnet route.

## 6. pae-node-1..3: `.110 .81 .47` to `.11 .12 .13`

Only after reviewing the OpenStack deployment: its endpoints and WireGuard mesh use these
addresses. The box forwards 51820-51822 (rules 19-21) and Satisfactory 7777/8888 (rules 3, 24)
to them, update those rules in the same window.

## 7. DHCP pool: `.1-.199` to `.100-.199`

Last, once nothing above is left in `.1-.99` without a static rule:

1. Box `dhcp/clients`: every lease below `.100` belongs to a host with a static rule.
2. Réglages avancés > DHCP IPv4: range `192.168.1.100` to `192.168.1.199`.
3. Phones and laptops get a `.1xx` address at their next renewal.

## Other hard-coded addresses

Windows-SSD stays on `.20`: `k8s/config/ollama/endpoints.yaml` and
`k8s/config/photo-ai/runner-external.yaml` point at it and do not change.
