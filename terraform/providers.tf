terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.118.0"
    }
  }
  backend "local" {}
}

variable "target" {
  type = object({
    node_id       = string
    endpoint      = string
    bridge        = string
    image_store   = string
    disk_store    = string
    architecture  = string
    machine       = string
    gpu_mapping   = string
    audio_mapping = string
  })

  validation {
    condition     = contains(["x86_64", "aarch64"], var.target.architecture)
    error_message = "The target architecture must be x86_64 or aarch64."
  }
}

variable "guest" {
  type = object({
    name             = string
    id               = number
    cores            = number
    memory_mb        = number
    disk_gb          = number
    architecture     = string
    image_url        = string
    image_checksum   = string
    address          = string
    gateway          = string
    vlan             = number
    username         = string
    ssh_public_keys  = list(string)
    gpu_passthrough  = bool
    physical_display = optional(bool, false)
  })

  validation {
    condition     = !var.guest.physical_display || var.guest.gpu_passthrough
    error_message = "physical_display requires gpu_passthrough."
  }

  validation {
    condition = startswith(var.guest.image_url, "https://") && can(
      regex("^[^/@?#[:space:]]+/[^?#[:space:]]*\\.qcow2$", trimprefix(var.guest.image_url, "https://"))
    )
    error_message = "The image URL must be an HTTPS .qcow2 URL with no credentials, query, or fragment."
  }

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.guest.image_checksum))
    error_message = "The image checksum must be a lowercase hex SHA-256 digest."
  }
}

variable "pve_api_token" {
  type      = string
  sensitive = true
  ephemeral = true
}

provider "proxmox" {
  endpoint  = var.target.endpoint
  api_token = var.pve_api_token
  insecure  = false
}
