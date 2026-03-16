locals {
  secrets = yamldecode(file("../config/secrets.yml"))
  config = merge(
    yamldecode(file("../config/host.yml")),
    yamldecode(file("../config/vms/${var.vm_config}.yml"))
  )
}

resource "proxmox_virtual_environment_download_file" "cloud_image" {
  content_type = "import"
  datastore_id = local.config.host.datastores.content
  node_name    = local.config.host.node
  url          = local.config.vm.cloud_image_url
  file_name    = "${var.vm_config}.qcow2"
}

resource "proxmox_virtual_environment_file" "cloud_config" {
  content_type = "snippets"
  datastore_id = local.config.host.datastores.content
  node_name    = local.config.host.node

  source_raw {
    data = <<-EOF
    #cloud-config
    hostname: ${local.config.vm.cloud_init.hostname}
    manage_etc_hosts: true
    users:
      - name: ${local.config.vm.cloud_init.username}
        groups: wheel
        sudo: ALL=(ALL) NOPASSWD:ALL
        shell: /bin/bash
        lock_passwd: true
        ssh_authorized_keys: ${jsonencode(local.secrets.ssh_public_keys)}
    packages: ${jsonencode(local.config.guest.packages)}
    runcmd:
      - systemctl enable --now qemu-guest-agent
    EOF
    file_name = "vm-${local.config.vm.id}-cloud-init.yaml"
  }
}

resource "proxmox_virtual_environment_vm" "vm" {
  node_name = local.config.host.node
  vm_id     = local.config.vm.id
  name      = local.config.vm.name

  on_boot = try(local.config.vm.gpu_passthrough, false) ? false : true

  agent {
    enabled = true
    type    = "virtio"
  }

  bios    = "ovmf"
  machine = "q35,viommu=virtio"

  cpu {
    cores   = local.config.vm.cores
    sockets = 1
    type    = "host"
  }

  memory {
    dedicated = local.config.vm.memory_mb
  }

  operating_system {
    type = "l26"
  }

  scsi_hardware = "virtio-scsi-single"

  efi_disk {
    datastore_id      = local.config.host.datastores.disks
    type              = "4m"
    pre_enrolled_keys = true
  }

  disk {
    datastore_id = local.config.host.datastores.disks
    interface    = "scsi0"
    size         = local.config.vm.disk_gb
    discard      = "on"
    iothread     = true
    import_from  = proxmox_virtual_environment_download_file.cloud_image.id
  }

  initialization {
    datastore_id      = local.config.host.datastores.disks
    user_data_file_id = proxmox_virtual_environment_file.cloud_config.id
    ip_config {
      ipv4 {
        address = local.config.vm.network.address
        gateway = local.config.vm.network.gateway
      }
    }
  }

  network_device {
    bridge   = "vmbr0"
    model    = "virtio"
    firewall = true
  }

  dynamic "hostpci" {
    for_each = try(local.config.vm.gpu_passthrough, false) ? [
      {
        device   = "hostpci0"
        mapping  = local.config.host.gpu.gpu_mapping
        rom_file = "vbios_1002_1586.bin"
      },
      {
        device   = "hostpci1"
        mapping  = local.config.host.gpu.audio_mapping
        rom_file = "AMDGopDriver.rom"
      }
    ] : []
    content {
      device   = hostpci.value.device
      mapping  = hostpci.value.mapping
      pcie     = true
      rom_file = hostpci.value.rom_file
      rombar   = true
      xvga     = false
    }
  }

  boot_order = ["scsi0", "net0"]
}
