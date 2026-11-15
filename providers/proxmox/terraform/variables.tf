# --- Connexion (les secrets viennent de .secrets/proxmox.env, via TF_VAR_*) ---
variable "pve_endpoint" {
  description = "URL de l'API Proxmox, par exemple https://192.168.1.33:8006/"
  type        = string
}
variable "pve_username" {
  description = "Utilisateur Proxmox avec son realm, par exemple admin@pve"
  type        = string
}
variable "pve_password" {
  description = "Mot de passe Proxmox (jamais dans un fichier commité)"
  type        = string
  sensitive   = true
}
variable "pve_insecure" {
  description = "Accepter le certificat auto-signé de Proxmox"
  type        = bool
  default     = true
}

# --- Où créer le lab ---
variable "pve_node" {
  description = "Nœud Proxmox qui héberge les VMs"
  type        = string
}
variable "pve_node_ip" {
  description = "IP SSH de ce nœud (dépôt du snippet cloud-init)"
  type        = string
}
variable "vm_datastore" {
  description = "Stockage des disques des VMs"
  type        = string
  default     = "local-lvm"
}
variable "files_datastore" {
  description = "Stockage de type répertoire pour l'image cloud (contenu import) et le snippet (contenu snippets)"
  type        = string
  default     = "local"
}
variable "bridge" {
  description = "Bridge réseau existant (le lab ne crée ni ne modifie aucun réseau)"
  type        = string
  default     = "vmbr0"
}
variable "gateway" {
  description = "Passerelle du réseau du bridge"
  type        = string
}
variable "prefix" {
  description = "Longueur du préfixe réseau (24 pour un /24)"
  type        = number
  default     = 24
}
variable "dns_servers" {
  description = "Serveurs DNS des VMs (vide : ceux de Proxmox)"
  type        = list(string)
  default     = []
}
variable "tag" {
  description = "Tag posé sur toutes les VMs du lab (les scripts n'agissent que sur ce tag)"
  type        = string
  default     = "devsecops-lab"
}

# --- Accès aux VMs ---
variable "admin_user" {
  description = "Utilisateur créé par cloud-init, utilisé par Ansible"
  type        = string
  default     = "ansible-user"
}
variable "ssh_private_key" {
  description = "Clé privée SSH (la clé publique .pub à côté est installée sur les VMs)"
  type        = string
  default     = "~/.ssh/devsecops_lab"
}
variable "image_url" {
  description = "Image cloud Debian 13"
  type        = string
  default     = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
}

variable "git_branch" {
  description = "Branche du dépôt clonée par le poste de pilotage et Semaphore"
  type        = string
  default     = "proxmox"
}

# --- Les VMs ---
variable "vms" {
  description = "VMs du lab. group : groupe Ansible ; k3s_cluster : cluster K3s (serveurs et agents)"
  type = map(object({
    vmid        = number
    ip          = string
    cores       = number
    memory_mb   = number
    disk_gb     = number
    group       = string # controleur | molecule | k3s_server | k3s_agent
    k3s_cluster = optional(string)
  }))
}

# --- Pare-feu ---
variable "admin_sources" {
  description = "IP ou réseaux autorisés en SSH sur vm-ansible (ton poste, ton routeur Tailscale...)"
  type        = list(string)
}
variable "enable_datacenter_firewall" {
  description = "Active le pare-feu du datacenter (politique ACCEPT, hôtes non filtrés) pour que les règles des VMs s'appliquent"
  type        = bool
  default     = false
}
variable "pve_cluster_nodes" {
  description = "Nœuds du cluster dont le pare-feu hôte reste désactivé quand le datacenter est activé"
  type        = list(string)
  default     = []
}
