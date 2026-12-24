# Proxmox: https://registry.terraform.io/providers/bpg/proxmox/0.124.0/docs
# Talos: https://registry.terraform.io/providers/siderolabs/talos/0.12.0/docs

terraform {
  # Local state, outside the repository: the lab must run with the homelab cluster (and its Garage)
  # turned off. It holds the lab's Talos PKI, so it never goes to git.
  backend "local" {
    path = "/home/brian/.local/state/arffornia-labs/terraform.tfstate"
  }

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.124.0"
    }
    talos = {
      source  = "siderolabs/talos"
      version = "0.12.0"
    }
  }
}

# TLS verified against the cluster CA of ../homelab/certs, through SSL_CERT_DIR (README.md)
provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
}
