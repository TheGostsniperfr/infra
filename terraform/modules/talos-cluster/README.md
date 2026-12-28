# talos-cluster

A Talos cluster on Proxmox, from the disk image to a working kubeconfig, in one module:

1. Image Factory schematic with the requested system extensions, plus `qemu-guest-agent`.
2. The matching nocloud disk image, downloaded once to the Proxmox image datastore.
3. One VM per node, addressed through the cloud-init drive. CPU type `host` by default, so
   nested virtualization works (Kata, KubeVirt).
4. Talos machine secrets, machine configuration with the caller's patches, bootstrap,
   talosconfig and kubeconfig.

The API endpoint is the first control plane: no VIP, fine for labs. A cluster with no worker
drops the control plane `NoSchedule` taint, so a single VM runs everything.

Patches use the Talos 1.14 multi-document format (`EtcFileConfig`, `CRICustomizationConfig`,
`KubeInlineManifestConfig`...): the generated configuration already holds documents such as
`KubeNodeConfig` that refuse the matching deprecated v1alpha1 fields.

Used by `../../labs`. The machine secrets stay in the Terraform state, see the labs README.
