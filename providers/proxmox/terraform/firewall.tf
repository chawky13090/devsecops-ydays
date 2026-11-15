# Pare-feu Proxmox des VMs du lab : tout est refusé en entrée sauf les flux listés (comme le NSG Azure).
# La sortie reste ouverte (paquets, images, Renovate), comme sur Azure.
#
# Les règles d'une VM ne s'appliquent que si le pare-feu du DATACENTER est actif. Il l'est seulement
# si enable_datacenter_firewall = true, et alors :
#  - politique du datacenter en ACCEPT : rien ne change pour le reste du cluster ;
#  - pare-feu des hôtes (nœuds) désactivé : les nœuds Proxmox ne sont pas filtrés ;
#  - les autres VMs n'ont pas de pare-feu activé à leur niveau : elles ne sont pas filtrées.

locals {
  ip      = { for name, vm in var.vms : name => vm.ip }
  ansible = one([for name, vm in var.vms : vm.ip if vm.group == "controleur"])
  runner  = [for name, vm in var.vms : vm.ip if vm.group == "molecule"]
  gitlab  = [for name, vm in var.vms : vm.ip if vm.group == "k3s_agent" && vm.k3s_cluster == "ci"]

  # Membres de chaque cluster K3s
  k3s_servers = { for name, vm in var.vms : vm.k3s_cluster => vm.ip... if vm.group == "k3s_server" }
  k3s_agents  = { for name, vm in var.vms : vm.k3s_cluster => vm.ip... if vm.group == "k3s_agent" }

  # Règles d'entrée par VM : { proto, dport, sources, comment }
  fw_rules = { for name, vm in var.vms : name => concat(
    # Administration : SSH et ping depuis le poste de pilotage
    [{ proto = "tcp", dport = "22", sources = [local.ansible], comment = "SSH depuis vm-ansible" },
    { proto = "icmp", dport = null, sources = [local.ansible], comment = "Ping depuis vm-ansible" }],

    # Poste de pilotage : seule porte d'entrée depuis le réseau d'administration
    vm.group == "controleur" ? [
      { proto = "tcp", dport = "22", sources = var.admin_sources, comment = "SSH administrateurs" }
    ] : [],

    # Serveur K3s : API pour Ansible/Semaphore et les agents de SON cluster ; kubelet et VXLAN (flannel)
    vm.group == "k3s_server" ? [
      { proto = "tcp", dport = "6443", sources = concat([local.ansible], lookup(local.k3s_agents, vm.k3s_cluster, [])), comment = "API K3s" },
      { proto = "tcp", dport = "10250", sources = lookup(local.k3s_agents, vm.k3s_cluster, []), comment = "kubelet (agents du cluster)" },
      { proto = "udp", dport = "8472", sources = lookup(local.k3s_agents, vm.k3s_cluster, []), comment = "flannel VXLAN (cluster)" },
    ] : [],

    # Agent K3s : kubelet et VXLAN avec les seuls membres de son cluster
    vm.group == "k3s_agent" ? [
      { proto = "tcp", dport = "10250", sources = local.k3s_servers[vm.k3s_cluster], comment = "kubelet (serveur du cluster)" },
      { proto = "udp", dport = "8472", sources = setsubtract(concat(local.k3s_servers[vm.k3s_cluster], local.k3s_agents[vm.k3s_cluster]), [vm.ip]), comment = "flannel VXLAN (cluster)" },
    ] : [],

    # GitLab CE : HTTPS pour le Runner et le poste de pilotage (API, projet, Renovate)
    contains(local.gitlab, vm.ip) ? [
      { proto = "tcp", dport = "80,443", sources = concat([local.ansible], local.runner), comment = "GitLab HTTPS" }
    ] : [],
  ) }
}

resource "proxmox_virtual_environment_firewall_options" "lab" {
  for_each      = var.vms
  node_name     = var.pve_node
  vm_id         = proxmox_virtual_environment_vm.lab[each.key].vm_id
  enabled       = true
  input_policy  = "DROP"
  output_policy = "ACCEPT"
  dhcp          = false
  ipfilter      = true # une VM ne peut pas usurper une autre IP
  macfilter     = true
  log_level_in  = "info"
}

resource "proxmox_virtual_environment_firewall_rules" "lab" {
  for_each  = var.vms
  node_name = var.pve_node
  vm_id     = proxmox_virtual_environment_vm.lab[each.key].vm_id

  dynamic "rule" {
    for_each = [for r in local.fw_rules[each.key] : r if length(r.sources) > 0]
    content {
      type    = "in"
      action  = "ACCEPT"
      proto   = rule.value.proto
      dport   = rule.value.dport
      source  = join(",", rule.value.sources)
      comment = rule.value.comment
    }
  }
}

# --- Niveau datacenter : seulement avec l'accord de l'administrateur du cluster ---
resource "proxmox_virtual_environment_cluster_firewall" "dc" {
  count         = var.enable_datacenter_firewall ? 1 : 0
  enabled       = true
  input_policy  = "ACCEPT"
  output_policy = "ACCEPT"
  # Les nœuds sont exclus AVANT l'activation : jamais de filtrage, même un instant, sur Proxmox lui-même
  depends_on = [proxmox_node_firewall.hosts]
}

resource "proxmox_node_firewall" "hosts" {
  for_each  = var.enable_datacenter_firewall ? toset(var.pve_cluster_nodes) : toset([])
  node_name = each.key
  enabled   = false
}

# Anti-usurpation (ipfilter) : la seule IP qu'une VM a le droit d'utiliser en source.
# Sans cet ipset, Proxmox n'autorise que le link-local et coupe toute la sortie de la VM.
resource "proxmox_virtual_environment_firewall_ipset" "ipfilter" {
  for_each  = var.vms
  node_name = var.pve_node
  vm_id     = proxmox_virtual_environment_vm.lab[each.key].vm_id
  name      = "ipfilter-net0"
  comment   = "IP autorisée en source pour ${each.key}"
  cidr {
    name = each.value.ip
  }
}
