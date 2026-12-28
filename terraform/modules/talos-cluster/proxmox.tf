# Image Factory: https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/boot-assets
# The extensions are baked into the disk image, so they are active from the first boot: a nocloud
# disk image is already installed, there is no install step that could add them later.
resource "talos_image_factory_schematic" "this" {
  schematic = yamlencode({
    customization = {
      systemExtensions = {
        officialExtensions = distinct(concat(["siderolabs/qemu-guest-agent"], var.extensions))
      }
    }
  })
}

resource "proxmox_download_file" "talos" {
  node_name    = var.proxmox.node_name
  datastore_id = var.proxmox.image_datastore
  # "import" lets Proxmox (8.4+) build the VM disk from the image through the API alone. With
  # "iso" and disk.file_id, the provider needs SSH to the node, which an API token does not give.
  # The datastore must list "import" in its content types.
  content_type = "import"

  file_name = "talos-${var.name}-v${var.talos_version}-${substr(talos_image_factory_schematic.this.id, 0, 8)}-nocloud-amd64.qcow2"
  # qcow2 rather than raw.zst: Proxmox does not decompress "import" content
  url            = "https://factory.talos.dev/image/${talos_image_factory_schematic.this.id}/v${var.talos_version}/nocloud-amd64.qcow2"
  overwrite      = false
  upload_timeout = 900
}

resource "proxmox_virtual_environment_vm" "nodes" {
  for_each = var.nodes

  name        = "${var.name}-${each.key}"
  description = "Talos ${each.value.role} of the lab cluster ${var.name}. Managed by arffornia/infra terraform/labs."
  node_name   = var.proxmox.node_name
  vm_id       = each.value.vm_id
  tags        = sort(["terraform", "talos", "lab", var.name])

  on_boot         = false
  started         = true
  stop_on_destroy = true

  # Talos reports its addresses through the guest agent extension
  agent {
    enabled = true
    trim    = true
  }

  operating_system {
    type = "l26"
  }

  cpu {
    cores = each.value.cores
    type  = each.value.cpu_type
  }

  memory {
    dedicated = each.value.memory_mb
  }

  scsi_hardware = "virtio-scsi-single"

  disk {
    datastore_id = var.proxmox.disk_datastore
    interface    = "scsi0"
    import_from  = proxmox_download_file.talos.id
    size         = each.value.disk_gb
    discard      = "on"
    iothread     = true
    ssd          = true
  }

  network_device {
    bridge = var.proxmox.bridge
  }

  initialization {
    datastore_id = var.proxmox.disk_datastore

    ip_config {
      ipv4 {
        address = "${each.value.ip}/${var.network.prefix}"
        gateway = var.network.gateway
      }
    }

    dns {
      servers = var.network.nameservers
    }
  }

  lifecycle {
    # The disk is only seeded from the image. Talos upgrades happen in place.
    ignore_changes = [disk[0].import_from]
  }
}
