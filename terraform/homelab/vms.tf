# Existing VMs, adopted with import blocks. The resources are written from
#   terraform plan -generate-config-out=vms_generated.tf
# then cleaned up, and adopted only once the plan shows no change on them (README.md).
#
# NixOS and Windows-SSD use options a non-root token cannot change (kvm_arguments, hostpci by raw
# PCI id, a raw disk). Reading them works, so does a plan with no change. Changing them needs
# root@pam or, for the GPU, a PCI resource mapping.

import {
  to = proxmox_virtual_environment_vm.master_node
  id = "proxmox/103"
}

import {
  to = proxmox_virtual_environment_vm.worker_01
  id = "proxmox/104"
}

import {
  to = proxmox_virtual_environment_vm.worker_02
  id = "proxmox/101"
}

import {
  to = proxmox_virtual_environment_vm.worker_03
  id = "proxmox/102"
}

import {
  to = proxmox_virtual_environment_vm.nixos
  id = "proxmox/108"
}

import {
  to = proxmox_virtual_environment_vm.windows_ssd
  id = "proxmox/112"
}
