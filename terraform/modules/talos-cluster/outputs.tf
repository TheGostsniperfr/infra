output "talosconfig" {
  value     = data.talos_client_configuration.this.talos_config
  sensitive = true
}

output "kubeconfig" {
  value     = talos_cluster_kubeconfig.this.kubeconfig_raw
  sensitive = true
}

output "schematic_id" {
  description = "Image Factory schematic, to compare with another cluster built from the same extensions"
  value       = talos_image_factory_schematic.this.id
}

output "nodes" {
  value = {
    for name, node in var.nodes : "${var.name}-${name}" => {
      ip    = node.ip
      vm_id = proxmox_virtual_environment_vm.nodes[name].vm_id
    }
  }
}
