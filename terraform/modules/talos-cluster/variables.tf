variable "name" {
  type        = string
  description = "Cluster name, also the prefix of the VM names and a Proxmox tag"
}

variable "talos_version" {
  type        = string
  description = "Talos version booted by the VMs and targeted by the machine configuration, without the v prefix"
}

variable "kubernetes_version" {
  type        = string
  description = "Kubernetes version, without the v prefix. Must be supported by talos_version"
}

variable "extensions" {
  type        = list(string)
  description = "Official system extensions baked into the image (Image Factory names, e.g. siderolabs/kata-containers). qemu-guest-agent is always added"
  default     = []
}

variable "proxmox" {
  type = object({
    node_name       = string
    image_datastore = optional(string, "local")
    disk_datastore  = optional(string, "local-lvm")
    bridge          = optional(string, "vmbr0")
  })
  description = "Where the VMs and the Talos disk image live on Proxmox"
}

variable "network" {
  type = object({
    gateway     = string
    prefix      = optional(number, 24)
    nameservers = list(string)
  })
  description = "Static addressing of the nodes, written to the cloud-init drive that Talos' nocloud platform reads"
}

variable "nodes" {
  type = map(object({
    role = string
    # null lets Proxmox take the next free ID, read back from the state
    vm_id     = optional(number)
    ip        = string
    cores     = optional(number, 2)
    memory_mb = optional(number, 4096)
    disk_gb   = optional(number, 20)
    # host exposes vmx/svm to the guest: required by anything that runs VMs on the node (Kata, KubeVirt)
    cpu_type = optional(string, "host")
  }))
  description = "VMs by hostname. A cluster without workers schedules pods on its control planes"

  validation {
    condition     = alltrue([for node in values(var.nodes) : contains(["controlplane", "worker"], node.role)])
    error_message = "role must be controlplane or worker."
  }

  validation {
    condition     = length([for node in values(var.nodes) : node if node.role == "controlplane"]) > 0
    error_message = "At least one controlplane node is required."
  }
}

variable "config_patches" {
  type = object({
    common       = optional(list(string), [])
    controlplane = optional(list(string), [])
    worker       = optional(list(string), [])
  })
  description = "Talos machine configuration patches (YAML documents), applied after the module's own ones"
  default     = {}
}
