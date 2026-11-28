# Runbook: SSH keys only on the Kubernetes nodes

The four Ubuntu nodes (master-node, worker-01..03) accept SSH passwords
(`PasswordAuthentication yes` in `/etc/ssh/sshd_config.d/50-cloud-init.conf`) and no user has
an `authorized_keys`. Their port forwards on the box are disabled since 2026-11-28, but the LAN
and the tailnet still reach port 22. This runbook installs Brian's keys and turns passwords off.
It also removes `merecat`, a web server from the Ubuntu install listening on port 80 of
master-node that nothing uses.

The nodes are not managed as code: these steps are the record of what changed on them.
Each node's login user is named after the node (`master-node`, `worker-01`...), uid 1000.

## Keys

The same two as the workstation (dotfiles `system/app/openssh/keys/`):

```
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJly1aVbpM0odbZVLVOIizq43sDjBppd1Uq0+gJaLY/a brian@brian
ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQDOCNgkjuMmMb+rqP9oachK6hxgMFvzMGG2oQoxNuL4novZgBCWZVKIVO12n5H7r+s/Ni1zBnYZlssOllEpGhr4+0NLZOi86ynKana8BAcY30lf8my+tU+RwKFTsid5AJXt1+CYQIZzpQwkTk4Z76cfNBaUrwf2ZvPQTJlC6OnWwYp+4zVEpCCw6gfaTVay0pZO/t7GmUoOX2oqxJq6HQ3d/YGPGls5GR4RVNuVFh9pXAtKvq+b/wOYDLx5OJHugd4hVGLe1Kw0o6Yw/O/Ba7/CSxIVBaFRJx4h8VOHqw7LpL8HYmRRyX1Kxws4xTUjFdUqGtxoP5hUSCLrgMDhkkhXrujiz36/ptk+a80CVCZyHnZjRG6GqFWSeReY6X/O9TDjouikx8v2VGPZyOMSTtfhNOuBMNIoKj1N0ntmZPX/EdPIGHzGYg+rVkUOQBGUD7WBNmpyU/lkDweeJiqfhbyLCxl1DonqDtqAAsFRi2GQRX8hhPB1WNZYUADfmUjiy8fRxHkH9/ogTlxU9IpbSOntFYMmYDoAUnUPSkAFcTrXuGNd6CLnR45eZjbPYJVkdjUn/ZWcLSUOgrSdFueCvea5hOrZSyqprO/Gtdz1Z8saPqOHcsRsaCzPbUPp0Dr9Tr4L/CMPsRAXdTifQkQFvBgfmglIolFBfhLyz14mJAZBJw== openpgp:0x23B8AF8D
```

The second one is the GPG authentication subkey (`gpg --export-ssh-key 0x43360B8A23B8AF8D!`).

## Steps, for each node

1. Install the keys and a drop-in that sorts before `50-cloud-init.conf`. sshd keeps the first
   value it reads for an option, so `10-keys-only.conf` wins.
   ```sh
   NODE=worker-01
   kubectl debug node/$NODE --profile=sysadmin --image=busybox:1.37 -i --attach=true -- chroot /host sh -eu -c '
     u=$(hostname); h=/home/$u
     install -d -m 700 -o 1000 -g 1000 $h/.ssh
     printf "%s\n" \
       "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJly1aVbpM0odbZVLVOIizq43sDjBppd1Uq0+gJaLY/a brian@brian" \
       "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQDOCNgkjuMmMb+rqP9oachK6hxgMFvzMGG2oQoxNuL4novZgBCWZVKIVO12n5H7r+s/Ni1zBnYZlssOllEpGhr4+0NLZOi86ynKana8BAcY30lf8my+tU+RwKFTsid5AJXt1+CYQIZzpQwkTk4Z76cfNBaUrwf2ZvPQTJlC6OnWwYp+4zVEpCCw6gfaTVay0pZO/t7GmUoOX2oqxJq6HQ3d/YGPGls5GR4RVNuVFh9pXAtKvq+b/wOYDLx5OJHugd4hVGLe1Kw0o6Yw/O/Ba7/CSxIVBaFRJx4h8VOHqw7LpL8HYmRRyX1Kxws4xTUjFdUqGtxoP5hUSCLrgMDhkkhXrujiz36/ptk+a80CVCZyHnZjRG6GqFWSeReY6X/O9TDjouikx8v2VGPZyOMSTtfhNOuBMNIoKj1N0ntmZPX/EdPIGHzGYg+rVkUOQBGUD7WBNmpyU/lkDweeJiqfhbyLCxl1DonqDtqAAsFRi2GQRX8hhPB1WNZYUADfmUjiy8fRxHkH9/ogTlxU9IpbSOntFYMmYDoAUnUPSkAFcTrXuGNd6CLnR45eZjbPYJVkdjUn/ZWcLSUOgrSdFueCvea5hOrZSyqprO/Gtdz1Z8saPqOHcsRsaCzPbUPp0Dr9Tr4L/CMPsRAXdTifQkQFvBgfmglIolFBfhLyz14mJAZBJw== openpgp:0x23B8AF8D" \
       > $h/.ssh/authorized_keys
     chown 1000:1000 $h/.ssh/authorized_keys; chmod 600 $h/.ssh/authorized_keys
     printf "PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n" > /etc/ssh/sshd_config.d/10-keys-only.conf
     sshd -t && systemctl reload ssh
     sshd -T | grep -E "^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin) "'
   kubectl get pods -o name | grep node-debugger | xargs -r kubectl delete
   ```
   The last line must show `passwordauthentication no`.
2. From the workstation, in a new terminal: `ssh $NODE@<node IP>` works with a key, and
   `ssh -o PreferredAuthentications=password $NODE@<node IP>` is refused.

## master-node only: remove merecat

```sh
kubectl debug node/master-node --profile=sysadmin --image=busybox:1.37 -i --attach=true -- \
  chroot /host sh -c 'apt-get purge -y merecat && ! ss -ltn | grep -q ":80 "'
kubectl get pods -o name | grep node-debugger | xargs -r kubectl delete
```

## Rollback

`rm /etc/ssh/sshd_config.d/10-keys-only.conf && systemctl reload ssh` through the same
`kubectl debug` command, or from the Proxmox console.
