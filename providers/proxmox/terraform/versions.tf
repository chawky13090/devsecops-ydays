# Compatible Terraform >= 1.6 et OpenTofu >= 1.6 (même code HCL)
terraform {
  required_version = ">= 1.6.0"
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.121.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "proxmox" {
  endpoint = var.pve_endpoint
  username = var.pve_username
  password = var.pve_password
  # Certificat auto-signé de Proxmox (par défaut). Mettre false avec un vrai certificat.
  insecure = var.pve_insecure

  # SSH vers le nœud : sert uniquement à déposer le snippet cloud-init (l'API ne sait pas le faire)
  ssh {
    agent       = false
    username    = "root"
    private_key = file(pathexpand(var.ssh_private_key))
    node {
      name    = var.pve_node
      address = var.pve_node_ip
    }
  }
}
