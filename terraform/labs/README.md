# terraform/labs: disposable clusters on Proxmox

A Terraform root for short-lived test clusters, separate from `../homelab`: its own local state,
so creating or destroying a lab never plans a change on edge, the
tailnet or the VMs being adopted there.

| Lab | File | What it tests |
|---|---|---|
| `talos_kata` | `talos-kata.tf` | Image builds in Kata micro-VMs without privileged containers. See [`talos-kata/README.md`](talos-kata/README.md) |

Each lab calls [`../modules/talos-cluster`](../modules/talos-cluster/README.md) with its own
extensions and machine configuration patches.

## Turning a lab on or off

The `labs` variable in `variables.tf` is the list of labs that exist. It is committed rather than
passed with `-var`, so an apply that forgets the flag does not destroy a running lab:

```hcl
default = {
  talos_kata = true   # false, then apply: VMs, disk image and PKI are destroyed
}
```

A lab holds no data. Destroying and recreating it takes a few minutes.

## Proxmox prerequisite

The Talos disk image is downloaded as `import` content, so the VM disk is built through the API and
the provider needs no SSH access to the node. The `local` datastore must accept that type, once:

```sh
pvesm set local --content iso,vztmpl,backup,import   # on the Proxmox node, or Datacenter > Storage > local
```

## Plan and apply

The state is local (`~/.local/state/arffornia-labs/`), so the lab does not need the homelab
cluster or its Garage: they can stay off. Only the Proxmox token is read, from
`~/.dotfiles/secrets/homelab-tfvars.json`. The Tailscale values in that file are not used here,
Terraform only warns about them.

```sh
cd terraform/labs
mkdir -p ~/.local/state/arffornia-labs
export SSL_CERT_DIR=$PWD/../homelab/certs   # Proxmox API, TLS verified against its cluster CA
terraform init
terraform plan  -var-file=<(sops decrypt --input-type json --output-type binary ~/.dotfiles/secrets/homelab-tfvars.json)
terraform apply -var-file=<(sops decrypt --input-type json --output-type binary ~/.dotfiles/secrets/homelab-tfvars.json)
```

Then the clients, kept out of the repository:

```sh
terraform output -raw talos_kata_talosconfig > ~/.talos/talos-kata.yaml
terraform output -raw talos_kata_kubeconfig  > ~/.kube/talos-kata.yaml
export TALOSCONFIG=~/.talos/talos-kata.yaml KUBECONFIG=~/.kube/talos-kata.yaml
talosctl health
```

The state holds each lab's Talos PKI (`talos_machine_secrets`). That is accepted for clusters
that hold nothing and live a few days. Production clusters keep it out of the state.

## Proxmox capacity

A lab takes its RAM from the same host as the Kubernetes VMs. Check the free memory on the host
before turning one on: `talos_kata` takes 12 GiB.

## Adding a lab

1. A `<lab>.tf` file with a `module` block (`count = var.labs.<lab> ? 1 : 0`) and its outputs.
2. A key in the `labs` variable.
3. An address in the lab range of `../../docs/network/ip-plan.md`, recorded there. The VM ID is left
   to Proxmox (next free one), `terraform output` shows it.
4. A `<lab>/README.md`: the question the lab answers, how to run the tests, the results.
