locals {
  control_planes = { for name, node in var.nodes : name => node if node.role == "controlplane" }
  workers        = { for name, node in var.nodes : name => node if node.role == "worker" }

  bootstrap_node = local.control_planes[sort(keys(local.control_planes))[0]]
  # No VIP: a lab is reached through its first control plane
  cluster_endpoint = "https://${local.bootstrap_node.ip}:6443"

  module_common_patches = [
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "UnattendedInstallConfig"
      installer = {
        # Upgrades must keep the same extensions as the disk image
        image = "factory.talos.dev/nocloud-installer/${talos_image_factory_schematic.this.id}:v${var.talos_version}"
      }
      provisioning = {
        diskSelector = {
          match = "disk.dev_path == \"/dev/sda\""
        }
      }
    }),
  ]

  # Without workers, drop the NoSchedule taint Talos puts on control planes. Since 1.14 it lives in
  # the generated KubeNodeConfig, which refuses the v1alpha1 allowSchedulingOnControlPlanes.
  module_controlplane_patches = length(local.workers) > 0 ? [] : [
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubeNodeConfig"
      taints     = { "$patch" = "delete" }
    }),
  ]
}

# The PKI of the cluster. It is kept in the state (Garage), acceptable for a disposable lab
# cluster that holds no data. Destroying the lab destroys it too.
resource "talos_machine_secrets" "this" {
  talos_version = "v${var.talos_version}"
}

data "talos_machine_configuration" "nodes" {
  for_each = var.nodes

  cluster_name       = var.name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = each.value.role
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = "v${var.talos_version}"
  kubernetes_version = "v${var.kubernetes_version}"
  docs               = false
  examples           = false

  config_patches = concat(
    local.module_common_patches,
    var.config_patches.common,
    each.value.role == "controlplane" ? concat(local.module_controlplane_patches, var.config_patches.controlplane) : var.config_patches.worker,
    [
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "HostnameConfig"
        auto       = "off"
        hostname   = "${var.name}-${each.key}"
      }),
    ],
  )
}

resource "talos_machine_configuration_apply" "nodes" {
  for_each = var.nodes

  node                        = each.value.ip
  endpoint                    = each.value.ip
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.nodes[each.key].machine_configuration

  depends_on = [proxmox_virtual_environment_vm.nodes]
}

resource "talos_machine_bootstrap" "this" {
  node                 = local.bootstrap_node.ip
  endpoint             = local.bootstrap_node.ip
  client_configuration = talos_machine_secrets.this.client_configuration

  depends_on = [talos_machine_configuration_apply.nodes]
}

resource "talos_cluster_kubeconfig" "this" {
  node                 = local.bootstrap_node.ip
  endpoint             = local.bootstrap_node.ip
  client_configuration = talos_machine_secrets.this.client_configuration

  depends_on = [talos_machine_bootstrap.this]
}

data "talos_client_configuration" "this" {
  cluster_name         = var.name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [for node in values(local.control_planes) : node.ip]
  nodes                = [for node in values(var.nodes) : node.ip]
}
