# Lab: build container images in Kata micro-VMs without privileged containers.
# Goal, parameters, test matrix and results: talos-kata/README.md

locals {
  kata_build_virtiofsd_args = concat(
    # Shipped flags, kept: virtio_fs_extra_args replaces the whole list
    ["--thread-pool-size=1", "--announce-submounts"],
    # First matching rule wins. trusted.* stays blocked: it drives overlayfs on the host.
    var.kata_build.virtiofs_xattr ? ["--xattr", "--xattrmap=:ok:all:security.capability:security.capability::ok:all:user.:user.::bad:all:::"] : [],
  )

  # Handlers added next to the extension's kata. kata-build is the proposal for nfra. The two
  # kata-bench handlers serve the bench (talos-kata/bench): their virtiofsd flags are empty and
  # every pod brings its own through annotations, so a new variant needs no apply. Lab only: a pod
  # that may set hypervisor annotations controls its VM, nfra must never accept them.
  kata_handlers = {
    kata-build = {
      virtio_fs_extra_args = local.kata_build_virtiofsd_args
      emptydir_mode        = var.kata_build.emptydir_mode
      enable_annotations   = null
      pod_annotations      = ["io.katacontainers.config.hypervisor.enable_iommu", "io.katacontainers.config.hypervisor.kernel_params", "io.katacontainers.config.hypervisor.kernel_verity_params"]
    }
    kata-bench = {
      virtio_fs_extra_args = []
      emptydir_mode        = "shared-fs"
      enable_annotations   = local.kata_bench_annotations
      pod_annotations      = ["io.katacontainers.*"]
    }
    kata-bench-bp = {
      virtio_fs_extra_args = []
      emptydir_mode        = "block-plain"
      enable_annotations   = local.kata_bench_annotations
      pod_annotations      = ["io.katacontainers.*"]
    }
  }

  # Base names of the io.katacontainers.config.hypervisor.* annotations the bench may set.
  # Paths (virtio_fs_daemon, file_mem_backend...) stay out: Kata checks them against an allow list.
  kata_bench_annotations = [
    "enable_iommu", "kernel_params", "kernel_verity_params",
    "virtio_fs_extra_args", "virtio_fs_cache", "virtio_fs_cache_size",
    "default_vcpus", "default_memory", "enable_hugepages",
    "block_device_cache_set", "block_device_cache_direct", "block_device_cache_noflush",
  ]

  talos_kata_patches = concat(
    flatten([for name, h in local.kata_handlers : [
      # The extension's directory is read-only: each handler reads a copy of its config under
      # /etc, plus the drop-in that changes it
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "EtcFileConfig"
        name       = "${name}/configuration.toml"
        mode       = 420 # 0o644
        contents   = file("${path.module}/talos-kata/kata/configuration-4.3.1.toml")
      }),
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "EtcFileConfig"
        name       = "${name}/config.d/50-lab.toml"
        mode       = 420
        contents = templatefile("${path.module}/talos-kata/kata/50-lab.toml.tftpl", {
          virtio_fs_extra_args = jsonencode(h.virtio_fs_extra_args)
          emptydir_mode        = h.emptydir_mode
          enable_annotations   = h.enable_annotations == null ? "" : jsonencode(h.enable_annotations)
        })
      }),
      # Same handler definition as the extension's /etc/cri/conf.d/10-kata-containers.part,
      # pointed at the copy above
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "CRICustomizationConfig"
        name       = name
        content = templatefile("${path.module}/talos-kata/kata/handler.part.tftpl", {
          name            = name
          pod_annotations = jsonencode(h.pod_annotations)
        })
      }),
    ]]),
    [
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "KubeInlineManifestConfig"
        name       = "runtimeclasses"
        manifest   = file("${path.module}/talos-kata/runtimeclasses.yaml")
      }),
    ],
  )
}

module "talos_kata" {
  source = "../modules/talos-cluster"
  count  = var.labs.talos_kata ? 1 : 0

  name               = "talos-kata"
  talos_version      = "1.14.6" # same as nfra
  kubernetes_version = "1.37.2" # same as nfra
  extensions         = ["siderolabs/kata-containers"]

  proxmox = {
    node_name = var.proxmox_node
  }

  network = {
    gateway     = "192.168.1.254"
    nameservers = ["192.168.1.254"]
  }

  # Address from docs/network/ip-plan.md (lab VMs). 12 GiB: the control plane takes about 2, each
  # Kata VM takes 2 (default_memory) plus its pod's limit, and the probe runs two pods at once.
  nodes = {
    cp-01 = { role = "controlplane", ip = "192.168.1.60", cores = 4, memory_mb = 12288, disk_gb = 40 }
  }

  config_patches = {
    common = local.talos_kata_patches
  }
}

output "talos_kata_talosconfig" {
  value     = one(module.talos_kata[*].talosconfig)
  sensitive = true
}

output "talos_kata_kubeconfig" {
  value     = one(module.talos_kata[*].kubeconfig)
  sensitive = true
}

output "talos_kata_nodes" {
  value = one(module.talos_kata[*].nodes)
}
