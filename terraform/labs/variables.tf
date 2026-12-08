variable "proxmox_endpoint" {
  type    = string
  default = "https://192.168.1.49:8006/"
}

variable "proxmox_node" {
  type    = string
  default = "proxmox"
}

# The token of ../homelab, read from the same sops file (README.md)
variable "proxmox_api_token" {
  type      = string
  sensitive = true
}

# The labs that exist. Setting one to false and applying destroys its VMs, its image and its PKI.
# Committed, not passed with -var: an apply that forgets the flag must not destroy a running lab.
variable "labs" {
  type = object({
    talos_kata = optional(bool, false)
  })
  default = {
    talos_kata = true
  }
}

# Knobs of the kata-build handler (talos-kata/README.md). Everything else stays as the extension ships it.
# Changing them rewrites a file under /etc on the node. Kata reads it when a pod starts, so a
# reboot should not be needed: first thing to confirm in the lab.
variable "kata_build" {
  type = object({
    # Pass security.capability and user.* xattrs through virtiofs, block the others
    virtiofs_xattr = optional(bool, true)
    # shared-fs (Kata default) or block-plain
    emptydir_mode = optional(string, "block-plain")
  })
  default = {}

  validation {
    condition     = contains(["shared-fs", "block-plain"], var.kata_build.emptydir_mode)
    error_message = "emptydir_mode must be shared-fs or block-plain (block-encrypted is meant for confidential VMs)."
  }
}
