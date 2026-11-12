#!/usr/bin/env bash
# Environnement Azure du projet : 4 VMs Debian 13 dans un réseau privé,
# comme sur le schéma « Environnement de déploiement » :
#
#   vm-ansible    Ansible (contrôleur, Semaphore) : seule VM avec une IP publique
#   vm-molecule   Molecule + Podman rootless (tests des rôles)
#   vm-k3s-ci     K3s pour la CI/CD (GitLab CE, Runner, OpenBao, DefectDojo...)
#   vm-k3s-prod   K3s de déploiement test/prod (Semaphore y déploie)
#
#   providers/azure/lab.sh up         crée tout (peut être relancé sans risque)
#   providers/azure/lab.sh inventory  régénère inventories/azure/hosts.yml
#   providers/azure/lab.sh myip       autorise ta nouvelle IP publique en SSH
#   providers/azure/lab.sh stop       désalloue les VMs (plus de coût de calcul)
#   providers/azure/lab.sh start      redémarre les VMs
#   providers/azure/lab.sh status     affiche les VMs et leur état
#   providers/azure/lab.sh down       supprime tout le lab (groupe de ressources)
set -euo pipefail

RG="${LAB_RG:-rg-devsecops-ydays}"
LOCATION="${LAB_LOCATION:-denmarkeast}"   # swedencentral saturée, spaincentral sans petites VMs
ADMIN_USER="ansible-user"
SSH_KEY="${LAB_SSH_KEY:-$HOME/.ssh/devsecops_lab}"
SHUTDOWN_UTC="${LAB_SHUTDOWN_UTC:-1900}"  # extinction automatique chaque jour (UTC)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INVENTORY="$ROOT/inventories/azure/hosts.yml"

VNET="vnet-lab"; VNET_CIDR="10.104.0.0/16"
SUBNET="snet-lab"
NSG="nsg-lab"

# Coût minimal : tailles les plus petites qui tiennent la charge (5 vCPU au total, quota étudiant = 6).
# Seul vm-k3s-ci a 4 Go : GitLab CE ne démarre pas avec moins.
IMAGE="Debian:debian-13:13-gen2:latest"
IP_ANSIBLE="10.104.1.10"; SIZE_ANSIBLE="Standard_B1ms"       # 1 vCPU / 2 Go : Ansible
IP_MOLECULE="10.104.1.20"; SIZE_MOLECULE="Standard_B1ms"    # 1 vCPU / 2 Go
IP_K3S_CI="10.104.1.30"; SIZE_K3S_CI="Standard_B2als_v2"    # 2 vCPU / 4 Go
IP_K3S_PROD="10.104.1.40"; SIZE_K3S_PROD="Standard_B1ms"    # 1 vCPU / 2 Go (K3s seul tient en 2 Go)
PIP_ANSIBLE="pip-vm-ansible"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
exists() { "$@" >/dev/null 2>&1; }
my_ip() { curl -fsS https://api.ipify.org; }

verifier_prerequis() {
  for cmd in az ssh-keygen curl; do
    command -v "$cmd" >/dev/null || { echo "Commande absente : $cmd" >&2; exit 1; }
  done
  az account show >/dev/null || { echo "Lance d'abord 'az login'." >&2; exit 1; }
}

creer_cle_ssh() {
  if [[ ! -f "$SSH_KEY" ]]; then
    log "Création de la clé SSH du lab : $SSH_KEY"
    ssh-keygen -q -t ed25519 -N "" -C "devsecops-lab" -f "$SSH_KEY"
  fi
}

regle_ssh_admin() {
  local ip; ip="$(my_ip)"
  log "SSH autorisé uniquement depuis ton IP publique $ip vers vm-ansible"
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Allow-SSH-Admin \
    --priority 100 --direction Inbound --access Allow --protocol Tcp \
    --source-address-prefixes "$ip/32" --destination-address-prefixes "$IP_ANSIBLE" \
    --destination-port-ranges 22 -o none
}

reseau() {
  log "Groupe de ressources $RG ($LOCATION)"
  az group create -n "$RG" -l "$LOCATION" -o none

  log "Pare-feu réseau (NSG) : tout est refusé sauf les flux listés"
  az network nsg create -g "$RG" -n "$NSG" -o none
  regle_ssh_admin
  # vm-ansible administre les 3 autres VMs en SSH (clé privée/publique, port 22)
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Allow-SSH-Ansible \
    --priority 200 --direction Inbound --access Allow --protocol Tcp \
    --source-address-prefixes "$IP_ANSIBLE" \
    --destination-address-prefixes "$IP_MOLECULE" "$IP_K3S_CI" "$IP_K3S_PROD" \
    --destination-port-ranges 22 -o none
  # API Kubernetes (K3s) : seulement depuis vm-ansible et entre les deux K3s
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Allow-K3s-API \
    --priority 210 --direction Inbound --access Allow --protocol Tcp \
    --source-address-prefixes "$IP_ANSIBLE" "$IP_K3S_CI" \
    --destination-address-prefixes "$IP_K3S_CI" "$IP_K3S_PROD" \
    --destination-port-ranges 6443 -o none
  # Web (GitLab, Semaphore, appli testée) : depuis vm-ansible (tunnel SSH) et les K3s
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Allow-HTTPS-Interne \
    --priority 220 --direction Inbound --access Allow --protocol Tcp \
    --source-address-prefixes "$IP_ANSIBLE" "$IP_K3S_CI" "$IP_K3S_PROD" \
    --destination-address-prefixes "$IP_K3S_CI" "$IP_K3S_PROD" \
    --destination-port-ranges 80 443 -o none
  # Le Runner (vm-molecule) joint GitLab (vm-k3s-ci) en HTTPS pour récupérer les jobs
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Allow-Runner-GitLab \
    --priority 230 --direction Inbound --access Allow --protocol Tcp \
    --source-address-prefixes "$IP_MOLECULE" --destination-address-prefixes "$IP_K3S_CI" \
    --destination-port-ranges 443 -o none
  # Tout le reste entre les VMs du réseau est refusé
  az network nsg rule create -g "$RG" --nsg-name "$NSG" -n Deny-VNet-Inbound \
    --priority 4000 --direction Inbound --access Deny --protocol '*' \
    --source-address-prefixes VirtualNetwork --destination-address-prefixes VirtualNetwork \
    --destination-port-ranges '*' -o none

  log "Réseau virtuel $VNET_CIDR, sous-réseau 10.104.1.0/24"
  az network vnet create -g "$RG" -n "$VNET" --address-prefixes "$VNET_CIDR" \
    --subnet-name "$SUBNET" --subnet-prefixes 10.104.1.0/24 \
    --network-security-group "$NSG" -o none
}

creer_vm() {
  local nom="$1"; shift
  if exists az vm show -g "$RG" -n "$nom"; then
    echo "$nom existe déjà"
    return
  fi
  log "Création de $nom"
  # --nsg "" : pas de NSG par carte réseau, c'est celui du sous-réseau qui s'applique
  az vm create -g "$RG" -n "$nom" -l "$LOCATION" \
    --image "$IMAGE" --vnet-name "$VNET" --subnet "$SUBNET" --nsg "" \
    --admin-username "$ADMIN_USER" --ssh-key-values "$SSH_KEY.pub" \
    --authentication-type ssh \
    --storage-sku Standard_LRS --os-disk-delete-option Delete --nic-delete-option Delete \
    --no-wait -o none "$@"
}

vms() {
  creer_vm vm-ansible --size "$SIZE_ANSIBLE" --private-ip-address "$IP_ANSIBLE" \
    --public-ip-address "$PIP_ANSIBLE" --public-ip-sku Standard
  creer_vm vm-molecule --size "$SIZE_MOLECULE" --private-ip-address "$IP_MOLECULE" --public-ip-address ""
  creer_vm vm-k3s-ci --size "$SIZE_K3S_CI" --private-ip-address "$IP_K3S_CI" --public-ip-address ""
  creer_vm vm-k3s-prod --size "$SIZE_K3S_PROD" --private-ip-address "$IP_K3S_PROD" --public-ip-address ""

  log "Attente de la création des 4 VMs"
  for vm in vm-ansible vm-molecule vm-k3s-ci vm-k3s-prod; do
    az vm wait -g "$RG" -n "$vm" --created -o none
    # Extinction automatique : évite de consommer le crédit étudiant la nuit
    # Indisponible dans certaines régions (denmarkeast) : avertissement seulement
    az vm auto-shutdown -g "$RG" -n "$vm" --time "$SHUTDOWN_UTC" -o none 2>/dev/null \
      || echo "Extinction automatique indisponible en $LOCATION : lance 'azure_lab.sh stop' après chaque séance"
  done
}

inventaire() {
  local pip; pip="$(az network public-ip show -g "$RG" -n "$PIP_ANSIBLE" --query ipAddress -o tsv)"
  log "Écriture de $INVENTORY (point d'entrée : $pip)"
  cat > "$INVENTORY" <<EOF
---
# Généré par providers/azure/lab.sh inventory : ne pas modifier, ne pas commiter
all:
  vars:
    ansible_user: $ADMIN_USER
    ansible_ssh_private_key_file: $SSH_KEY
  children:
    controleur:
      hosts:
        vm-ansible:
          ansible_host: $pip
    molecule:
      hosts:
        vm-molecule:
          ansible_host: $IP_MOLECULE
    k3s:
      hosts:
        vm-k3s-ci:
          ansible_host: $IP_K3S_CI
        vm-k3s-prod:
          ansible_host: $IP_K3S_PROD
    gitlab:
      hosts:
        vm-k3s-ci:
    runner:
      hosts:
        vm-molecule:
    # Sans IP publique : joignables en SSH à travers vm-ansible (rebond)
    via_rebond:
      children:
        molecule:
        k3s:
      vars:
        ansible_ssh_common_args: >-
          -o ProxyCommand="ssh -i $SSH_KEY -o StrictHostKeyChecking=accept-new -W %h:%p $ADMIN_USER@$pip"
EOF
}

case "${1:-}" in
  up)
    verifier_prerequis; creer_cle_ssh
    reseau; vms; inventaire
    log "Lab prêt. Voir le README pour la suite."
    ;;
  inventory) verifier_prerequis; inventaire ;;
  myip)      verifier_prerequis; regle_ssh_admin ;;
  stop)
    verifier_prerequis
    az vm deallocate -g "$RG" --ids $(az vm list -g "$RG" --query "[].id" -o tsv) -o none
    echo "VMs désallouées : seuls les disques et l'IP publique restent facturés"
    ;;
  start)
    verifier_prerequis
    az vm start -g "$RG" --ids $(az vm list -g "$RG" --query "[].id" -o tsv) -o none
    inventaire
    ;;
  status)
    verifier_prerequis
    az vm list -g "$RG" -d --query "[].{VM:name,Etat:powerState,IPprivee:privateIps,IPpublique:publicIps,Taille:hardwareProfile.vmSize}" -o table
    ;;
  down)
    verifier_prerequis
    read -r -p "Supprimer le groupe $RG et TOUT son contenu ? [o/N] " reponse
    [[ "$reponse" == "o" ]] && az group delete -n "$RG" --yes && rm -f "$INVENTORY"
    ;;
  *) sed -n '2,19p' "$0"; exit 1 ;;
esac
