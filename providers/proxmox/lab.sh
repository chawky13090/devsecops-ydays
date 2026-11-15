#!/usr/bin/env bash
# Environnement Proxmox du projet. L'infrastructure est décrite en Terraform (providers/proxmox/terraform),
# compatible Terraform et OpenTofu ; ce script n'est qu'un lanceur et ajoute les commandes d'exploitation.
#
#   vm-ansible          Ansible (contrôleur, Semaphore)
#   vm-molecule         Molecule + Podman rootless, GitLab Runner
#   vm-k3s-server-ci    K3s serveur du cluster CI/CD (plan de contrôle seul)
#   vm-k3s-ci           K3s agent du cluster CI/CD (GitLab CE...)
#   vm-k3s-server-prod  K3s serveur du cluster test/prod (plan de contrôle seul)
#   vm-k3s-prod         K3s agent du cluster test/prod
# Deux clusters séparés : la CI ne connaît ni l'API ni les Secrets de la prod.
#
#   providers/proxmox/lab.sh plan        montre ce que Terraform va créer/changer (ne fait rien)
#   providers/proxmox/lab.sh up          crée ou met à jour le lab + inventories/proxmox/hosts.yml
#   providers/proxmox/lab.sh inventory   régénère seulement l'inventaire
#   providers/proxmox/lab.sh stop|start|status
#   providers/proxmox/lab.sh down        supprime le lab (Terraform demande confirmation)
#
# Paramètres : providers/proxmox/terraform/terraform.tfvars (modèle : terraform.tfvars.example)
# Secrets    : .secrets/proxmox.env (PVE_USER, PVE_PASSWORD), jamais commité
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TF_DIR="$ROOT/providers/proxmox/terraform"
ENV_FILE="${PVE_ENV_FILE:-$ROOT/.secrets/proxmox.env}"
TAG="devsecops-lab"
[ -f "$ENV_FILE" ] || { echo "Fichier absent : $ENV_FILE (PVE_USER, PVE_PASSWORD)" >&2; exit 1; }
[ -f "$TF_DIR/terraform.tfvars" ] || { echo "Copie et adapte $TF_DIR/terraform.tfvars.example en terraform.tfvars" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENV_FILE"
export TF_VAR_pve_username="$PVE_USER" TF_VAR_pve_password="$PVE_PASSWORD"

TF=$(command -v terraform || command -v tofu) || { echo "Installe Terraform ou OpenTofu" >&2; exit 1; }
tf() { "$TF" -chdir="$TF_DIR" "$@"; }
tf_init() { [ -d "$TF_DIR/.terraform" ] || tf init -input=false; }

# --- Exploitation par l'API (uniquement les VMs portant le tag du lab) ---
API="$(grep -oP '^pve_endpoint\s*=\s*"\K[^"]+' "$TF_DIR/terraform.tfvars" | sed 's|/*$||')/api2/json"
login() {
  local r; r=$(curl -fsSk --data-urlencode "username=$PVE_USER" --data-urlencode "password=$PVE_PASSWORD" "$API/access/ticket")
  TICKET=$(jq -r .data.ticket <<<"$r"); CSRF=$(jq -r .data.CSRFPreventionToken <<<"$r")
}
api() { local m=$1 p=$2; shift 2; curl -fsSk -X "$m" -b "PVEAuthCookie=$TICKET" -H "CSRFPreventionToken: $CSRF" "$@" "$API$p"; }
lab_vms() { api GET "/cluster/resources?type=vm" | jq -c --arg t "$TAG" '.data[]|select((.tags//"")|split(";")|index($t))'; }

cmd_status() {
  login
  lab_vms | jq -r '[.vmid,.name,.status,.node,(.maxmem/1048576|floor),.maxcpu]|@tsv' | sort -n |
    column -t -N VMID,Nom,Etat,Noeud,RAM_Mo,vCPU
}
cmd_power() {
  login
  lab_vms | jq -r '"\(.node) \(.vmid) \(.name)"' | while read -r node id name; do
    echo "$1 $name"; api POST "/nodes/$node/qemu/$id/status/$1" >/dev/null
  done
}

# IP des VMs du lab (sortie Terraform)
lab_ips() { tf output -json vms 2>/dev/null | jq -r '.[]|split("  ")[1]' || true; }

# Attend que toutes les VMs acceptent SSH (cloud-init termine en 1 à 2 min au premier démarrage)
wait_ssh() {
  local i
  echo "Attente de SSH sur toutes les VMs..."
  for i in $(seq 1 60); do
    "$ROOT/.venv/bin/ansible" -i "$ROOT/inventories/proxmox/hosts.yml" all -m ping -o >/dev/null 2>&1 && { echo "VMs prêtes"; return 0; }
    sleep 10
  done
  echo "Les VMs ne répondent pas en SSH après 10 min" >&2; exit 1
}

case "${1:-}" in
  plan) tf_init; tf plan -input=false ;;
  up) tf_init; tf apply -input=false -auto-approve; tf output vms; wait_ssh ;;
  inventory) tf_init; tf apply -input=false -auto-approve -target=local_file.inventory ;;
  # Le provider ne désactive PAS le pare-feu du datacenter en le détruisant : sans ce qui suit, les nœuds
  # perdraient leur exclusion (host.fw supprimé) pendant que le datacenter reste actif. On remet donc
  # d'abord l'état d'origine (datacenter désactivé), seulement si c'est ce lab qui l'avait activé.
  # Les VMs recréées auront de nouvelles clés d'hôte : on oublie les anciennes (sinon SSH refuse).
  down)
    tf_init; ips=$(lab_ips)
    read -r -p "Supprimer le lab Proxmox (VMs du tag $TAG et pare-feu du lab) ? Taper 'oui' : " ok
    [ "$ok" = oui ] || exit 1
    if tf state list 2>/dev/null | grep -q '^proxmox_virtual_environment_cluster_firewall\.dc'; then
      login; api PUT /cluster/firewall/options --data-urlencode enable=0 >/dev/null
      echo "Pare-feu du datacenter désactivé (état d'origine)"
    fi
    tf destroy -input=false -auto-approve
    for ip in $ips; do ssh-keygen -R "$ip" >/dev/null 2>&1 || true; done ;;
  stop) cmd_power shutdown ;;
  start) cmd_power start ;;
  status) cmd_status ;;
  *) sed -n '2,20p' "$0"; exit 1 ;;
esac
