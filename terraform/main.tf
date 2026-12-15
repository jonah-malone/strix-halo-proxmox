resource "proxmox_download_file" "image" {
  node_name           = var.target.node_id
  datastore_id        = var.target.image_store
  content_type        = "import"
  url                 = var.guest.image_url
  file_name           = "${var.guest.name}-${var.guest.id}.qcow2"
  checksum            = var.guest.image_checksum
  checksum_algorithm  = "sha256"
  verify              = true
  overwrite           = false
  overwrite_unmanaged = false
}

resource "proxmox_virtual_environment_vm" "guest" {
  node_name = var.target.node_id
  vm_id     = var.guest.id
  name      = var.guest.name
  machine   = var.target.machine
  bios      = "ovmf"

  # Never boot/autostart a new guest or connect it on the first apply.
  started             = false
  on_boot             = false
  reboot_after_update = false

  # Only delete attached disks; never sweep shared storage or unrelated jobs.
  purge_on_destroy                     = false
  delete_unreferenced_disks_on_destroy = false

  # Trusted first-boot console for cloud-init host key enrollment.
  serial_device {
    device = "socket"
  }

  # PVE defaults to x86_64; explicitly setting arch requires a root ticket.
  cpu {
    cores        = var.guest.cores
    type         = "host"
    architecture = var.target.architecture == "x86_64" ? null : var.target.architecture
  }
  memory {
    dedicated = var.guest.memory_mb
    floating  = 0
  }
  scsi_hardware = "virtio-scsi-single"
  efi_disk {
    datastore_id      = var.target.disk_store
    type              = "4m"
    pre_enrolled_keys = false
  }
  disk {
    datastore_id = var.target.disk_store
    interface    = "scsi0"
    size         = var.guest.disk_gb
    import_from  = proxmox_download_file.image.id
  }
  initialization {
    datastore_id = var.target.disk_store
    ip_config {
      ipv4 {
        address = var.guest.address
        gateway = var.guest.gateway
      }
    }
    user_account {
      username = var.guest.username
      keys     = var.guest.ssh_public_keys
    }
  }
  network_device {
    bridge       = var.target.bridge
    model        = "virtio"
    firewall     = true
    vlan_id      = var.guest.vlan
    disconnected = true
  }
  dynamic "hostpci" {
    for_each = var.guest.gpu_passthrough ? {
      hostpci0 = { mapping = var.target.gpu_mapping, rom = "vbios_1002_1586.bin" }
      hostpci1 = { mapping = var.target.audio_mapping, rom = "AMDGopDriver.rom" }
    } : {}
    content {
      device   = hostpci.key
      mapping  = hostpci.value.mapping
      rom_file = hostpci.value.rom
      rombar   = true
      pcie     = true
      xvga     = hostpci.key == "hostpci0" && var.guest.physical_display ? true : null
    }
  }
  dynamic "vga" {
    for_each = var.guest.physical_display ? [1] : []
    content {
      type = "none"
    }
  }
  boot_order = ["scsi0"]

  lifecycle {
    # Operators control runtime power and link state after creation. Keep
    # autostart, the bridge and the VLAN under Terraform management.
    ignore_changes = [started, network_device[0].disconnected, disk[0].import_from]
    precondition {
      condition     = var.guest.architecture == var.target.architecture
      error_message = "The guest image architecture must match the selected node."
    }
    precondition {
      condition = !var.guest.gpu_passthrough || (
        var.target.architecture == "x86_64" &&
        try(trimspace(var.target.gpu_mapping) != "", false) &&
        try(trimspace(var.target.audio_mapping) != "", false)
      )
      error_message = "GPU passthrough requires an x86_64 target with both GPU and audio PCI mappings."
    }
  }
}
