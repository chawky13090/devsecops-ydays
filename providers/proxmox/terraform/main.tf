# Lab DevSecOps sur Proxmox : VMs Debian 13 cloud-init sur un réseau EXISTANT.
# Ne crée ni ne modifie aucun réseau, aucun stockage, aucune autre VM.

locals {
  ssh_public_key = trimspace(file("${pathexpand(var.ssh_private_key)}.pub"))
  # MAC fixe par VM (préfixe Proxmox BC:24:11) : stable d'un apply à l'autre
  mac = { for name, vm in var.vms : name => format("BC:24:11:DE:%02X:%02X", floor(vm.vmid / 256) % 256, vm.vmid % 256) }
}

# Image cloud Debian 13, téléchargée par Proxmox lui-même
resource "proxmox_download_file" "debian" {
  node_name           = var.pve_node
  datastore_id        = var.files_datastore
  content_type        = "import"
  url                 = var.image_url
  file_name           = "debian-13-genericcloud-amd64.qcow2"
  overwrite_unmanaged = true
}

# Cloud-init "vendor" : ajoute l'agent invité QEMU (utilisateur et clé restent gérés par Proxmox)
resource "proxmox_virtual_environment_file" "vendor" {
  node_name    = var.pve_node
  datastore_id = var.files_datastore
  content_type = "snippets"
  source_raw {
    file_name = "devsecops-lab-vendor.yml"
    data      = <<-YAML
      #cloud-config
      package_update: true
      packages:
        - qemu-guest-agent
      runcmd:
        - systemctl enable --now qemu-guest-agent
    YAML
  }
}

resource "proxmox_virtual_environment_vm" "lab" {
  for_each = var.vms

  name      = each.key
  vm_id     = each.value.vmid
  node_name = var.pve_node
  tags      = [var.tag]
  on_boot   = false
  started   = true

  # L'agent s'installe au premier démarrage : ne pas attendre qu'il réponde pour finir l'apply
  agent {
    enabled = true
    timeout = "15m"
    wait_for_ip {
      ipv4 = false
    }
  }
  stop_on_destroy = true

  cpu {
    cores = each.value.cores
    type  = "host"
  }
  memory {
    dedicated = each.value.memory_mb
  }
  operating_system {
    type = "l26"
  }
  scsi_hardware = "virtio-scsi-single"
  serial_device {}
  vga {
    type = "serial0"
  }

  disk {
    datastore_id = var.vm_datastore
    import_from  = proxmox_download_file.debian.id
    interface    = "scsi0"
    size         = each.value.disk_gb
    discard      = "on"
    iothread     = true
  }

  network_device {
    bridge      = var.bridge
    mac_address = local.mac[each.key]
    firewall    = true # règles dans firewall.tf
  }

  initialization {
    datastore_id = var.vm_datastore
    ip_config {
      ipv4 {
        address = "${each.value.ip}/${var.prefix}"
        gateway = var.gateway
      }
    }
    dynamic "dns" {
      for_each = length(var.dns_servers) > 0 ? [1] : []
      content {
        servers = var.dns_servers
      }
    }
    user_account {
      username = var.admin_user
      keys     = [local.ssh_public_key]
    }
    vendor_data_file_id = proxmox_virtual_environment_file.vendor.id
  }
}

# Inventaires Ansible générés : vue de ton poste (ignorée par git) et vue du poste de pilotage (commitée)
locals {
  inventories = {
    proxmox     = { controller_view = false, ssh_private_key = pathexpand(var.ssh_private_key) }
    proxmox_lab = { controller_view = true, ssh_private_key = "~/.ssh/id_lab" }
  }
}

resource "local_file" "inventory" {
  for_each        = local.inventories
  filename        = "${path.module}/../../../inventories/${each.key}/hosts.yml"
  file_permission = "0644"
  content = templatefile("${path.module}/inventory.yml.tftpl", {
    admin_user      = var.admin_user
    ssh_private_key = each.value.ssh_private_key
    controller_view = each.value.controller_view
    git_branch      = var.git_branch
    ansible_ip      = one([for vm in var.vms : vm.ip if vm.group == "controleur"])
    vms             = var.vms
  })
}

output "vms" {
  description = "VMs créées : VMID et IP"
  value       = { for name, vm in var.vms : name => "${vm.vmid}  ${vm.ip}" }
}
