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
#   providers/azure/lab.sh plan       affiche le profil de tailles et le compare au quota (ne crée rien)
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

# Profils de tailles : LAB_PROFILE=etudiant (défaut) ou complet.
#  - etudiant : tailles minimales, 5 vCPU au total (quota Azure for Students = 6 vCPU par région).
#               Seul vm-k3s-ci a 4 Go : GitLab CE ne démarre pas avec moins.
#  - complet  : pour un abonnement au quota relevé (14 vCPU) : GitLab + DefectDojo + OpenBao sur vm-k3s-ci
#               (16 Go), Semaphore et Renovate à l'aise. À utiliser après un changement d'abonnement.
# Chaque taille peut aussi être forcée seule : LAB_SIZE_ANSIBLE, LAB_SIZE_MOLECULE, LAB_SIZE_K3S_CI, LAB_SIZE_K3S_PROD.
PROFILE="${LAB_PROFILE:-etudiant}"
case "$PROFILE" in
  etudiant)
    P_ANSIBLE="Standard_B1ms"       # 1 vCPU / 2 Go : Ansible + Semaphore (34 Mo)
    P_MOLECULE="Standard_B1ms"      # 1 vCPU / 2 Go : Runner, Molecule, scanners, Renovate (avec swap)
    P_K3S_CI="Standard_B2als_v2"    # 2 vCPU / 4 Go : GitLab CE
    P_K3S_PROD="Standard_B1ms" ;;   # 1 vCPU / 2 Go : K3s seul tient en 2 Go
  complet)
    P_ANSIBLE="Standard_B2als_v2"   # 2 vCPU / 4 Go
    P_MOLECULE="Standard_B4als_v2"  # 4 vCPU / 8 Go : tests Molecule et scanners en parallèle
    P_K3S_CI="Standard_B4as_v2"     # 4 vCPU / 16 Go : GitLab CE + DefectDojo + OpenBao
    P_K3S_PROD="Standard_B4als_v2" ;;  # 4 vCPU / 8 Go : applications testées
  *) echo "Profil inconnu : $PROFILE (etudiant ou complet)" >&2; exit 1 ;;
esac
IMAGE="Debian:debian-13:13-gen2:latest"
IP_ANSIBLE="10.104.1.10"; SIZE_ANSIBLE="${LAB_SIZE_ANSIBLE:-$P_ANSIBLE}"
IP_MOLECULE="10.104.1.20"; SIZE_MOLECULE="${LAB_SIZE_MOLECULE:-$P_MOLECULE}"
IP_K3S_CI="10.104.1.30"; SIZE_K3S_CI="${LAB_SIZE_K3S_CI:-$P_K3S_CI}"
IP_K3S_PROD="10.104.1.40"; SIZE_K3S_PROD="${LAB_SIZE_K3S_PROD:-$P_K3S_PROD}"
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

# vCPU d'une taille de VM dans la région du lab (vide si la taille n'existe pas)
vcpus_de() { az vm list-sizes -l "$LOCATION" --query "[?name=='$1'].numberOfCores | [0]" -o tsv 2>/dev/null; }

# Compare le besoin du profil au quota de la région. Seules les VMs pas encore créées comptent :
# relancer "up" sur un lab existant ne doit pas échouer parce que ses propres VMs occupent déjà le quota.
# Sans argument : affiche le plan. Avec "strict" : échoue si le quota est insuffisant.
verifier_quota() {
  local mode="${1:-plan}" nom taille c total=0 nouveau=0 limite utilise etat actuelle
  log "Profil $PROFILE en $LOCATION"
  for nom in ansible molecule k3s-ci k3s-prod; do
    case "$nom" in
      ansible) taille="$SIZE_ANSIBLE" ;; molecule) taille="$SIZE_MOLECULE" ;;
      k3s-ci) taille="$SIZE_K3S_CI" ;; k3s-prod) taille="$SIZE_K3S_PROD" ;;
    esac
    c="$(vcpus_de "$taille")"
    [[ -n "$c" ]] || { echo "Taille inconnue en $LOCATION : $taille" >&2; exit 1; }
    total=$((total + c))
    if exists az vm show -g "$RG" -n "vm-$nom"; then
      actuelle="$(az vm show -g "$RG" -n "vm-$nom" --query hardwareProfile.vmSize -o tsv 2>/dev/null)"
      if [[ "$actuelle" == "$taille" ]]; then etat="existe"
      else etat="existe en $actuelle : 'up' ne redimensionne pas une VM existante"; fi
    else etat="à créer"; nouveau=$((nouveau + c)); fi
    printf '  vm-%-10s %-20s %s vCPU  (%s)\n' "$nom" "$taille" "$c" "$etat"
  done
  # "az" renvoie les deux valeurs sur deux lignes : une lecture par ligne
  { read -r limite; read -r utilise; } < <(az vm list-usage -l "$LOCATION" --query "[?name.value=='cores'].[limit,currentValue] | [0]" -o tsv)
  [[ -n "${limite:-}" && -n "${utilise:-}" ]] || { echo "Quota de $LOCATION illisible (az vm list-usage)" >&2; exit 1; }
  printf '  Total du profil : %s vCPU | quota de la région : %s (déjà utilisés : %s) | à créer : %s\n' "$total" "$limite" "$utilise" "$nouveau"
  # Même sans rien à créer, un profil plus gros que le quota est irréalisable : on le dit dans le plan
  if (( total > limite )); then
    echo "  /!\\ Ce profil demande $total vCPU, la région $LOCATION en autorise $limite : il faut relever le quota ou changer d'abonnement." >&2
  fi
  if (( utilise + nouveau > limite )); then
    echo "Quota insuffisant : il faudrait $((utilise + nouveau)) vCPU pour une limite de $limite en $LOCATION." >&2
    echo "Demande une augmentation (portail Azure : Quotas > Compute), change de profil (LAB_PROFILE) ou d'abonnement." >&2
    [[ "$mode" == "strict" ]] && exit 1
  fi
  return 0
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
    verifier_quota strict
    reseau; vms; inventaire
    log "Lab prêt. Voir le README pour la suite."
    ;;
  inventory) verifier_prerequis; inventaire ;;
  plan)      verifier_prerequis; verifier_quota ;;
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
