terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.78.0"
    }
  }
}

variable "vm_config" {
  type        = string
  description = "Name of the VM config file in config/vms/ (without .yml extension)"
  default     = "fedora-cloud"
}

variable "proxmox_api_url" {
  type = string
}

variable "proxmox_api_token" {
  type      = string
  sensitive = true
}

provider "proxmox" {
  endpoint  = var.proxmox_api_url
  api_token = var.proxmox_api_token
  insecure  = true # self-signed cert

  ssh {
    agent    = true
    username = "root" # bpg/proxmox provider requires SSH for disk import operations (API doesn't support this); needs ssh-agent with host key
  }
}
