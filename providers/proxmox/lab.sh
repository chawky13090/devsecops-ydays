#!/usr/bin/env bash
# Environnement Proxmox du projet : 5 VMs Debian 13 sur le réseau existant (bridge vmbr0, IP statiques).
#
#   vm-ansible      Ansible (contrôleur, Semaphore)
#   vm-molecule     Molecule + Podman rootless, GitLab Runner
#   vm-k3s-server   K3s : plan de contrôle seul (aucune application)
#   vm-k3s-ci       K3s agent : CI/CD (GitLab CE...)
#   vm-k3s-prod     K3s agent : test/prod
#
#   providers/proxmox/lab.sh template   crée le modèle Debian 13 cloud-init (une fois)
#   providers/proxmox/lab.sh up         crée et démarre les VMs (peut être relancé sans risque)
#   providers/proxmox/lab.sh inventory  régénère inventories/proxmox/hosts.yml (IP statiques de la table VMS)
#   providers/proxmox/lab.sh stop|start|status
#   providers/proxmox/lab.sh down       supprime les VMs du lab (demande confirmation)
#
# Garde-fous : le script n'agit QUE sur les VMID réservés ci-dessous ET portant le tag "devsecops-lab".
# Il ne modifie ni le réseau ni le stockage de Proxmox, ni aucune autre VM.
# Identifiants : .secrets/proxmox.env (PVE_HOST, PVE_PORT, PVE_USER, PVE_PASSWORD), jamais commité.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${PVE_ENV_FILE:-$ROOT/.secrets/proxmox.env}"
INVENTORY="$ROOT/inventories/proxmox/hosts.yml"
[ -f "$ENV_FILE" ] || { echo "Fichier absent : $ENV_FILE" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENV_FILE"

NODE="${PVE_NODE:-KOIOS2}"             # KOIOS est presque plein en RAM
STORAGE="${PVE_STORAGE:-local-lvm}"    # disques des VMs
IMPORT_STORAGE="${PVE_IMPORT_STORAGE:-local}"  # image cloud (contenu "import")
BRIDGE="${PVE_BRIDGE:-vmbr0}"
TAG="devsecops-lab"
ADMIN_USER="ansible-user"
SSH_KEY="${LAB_SSH_KEY:-$HOME/.ssh/devsecops_lab}"
IMAGE_URL="https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
IMAGE_FILE="debian-13-genericcloud-amd64.qcow2"
TPL_ID=9000
PVE_NODE_IP="${PVE_NODE_IP:-192.168.1.15}" # IP de $NODE : le stockage "local" est propre à chaque nœud
PVE_SSH="${PVE_SSH:-root@$PVE_NODE_IP}"  # SSH vers le nœud (dépôt du snippet cloud-init uniquement)
GATEWAY="${PVE_GATEWAY:-192.168.1.254}"; PREFIX="${PVE_PREFIX:-24}"
SNIPPET="devsecops-lab-vendor.yml"

# nom  vmid  vCPU  RAM(Mo)  disque  MAC  IP statique (réseau existant, plage libre .80-.90)
VMS="
vm-ansible     9101 2 2048 20G BC:24:11:DE:05:01 192.168.1.81
vm-molecule    9102 2 3072 30G BC:24:11:DE:05:02 192.168.1.82
vm-k3s-server  9103 2 2048 20G BC:24:11:DE:05:03 192.168.1.83
vm-k3s-ci      9104 4 6144 40G BC:24:11:DE:05:04 192.168.1.84
vm-k3s-prod    9105 2 2048 20G BC:24:11:DE:05:05 192.168.1.85
"
RESERVED_IDS="$TPL_ID $(echo "$VMS" | awk 'NF{print $2}' | tr '\n' ' ')"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
API="https://${PVE_HOST}:${PVE_PORT:-8006}/api2/json"

login() {
  local r
  r=$(curl -fsSk --data-urlencode "username=$PVE_USER" --data-urlencode "password=$PVE_PASSWORD" "$API/access/ticket")
  TICKET=$(jq -r .data.ticket <<<"$r"); CSRF=$(jq -r .data.CSRFPreventionToken <<<"$r")
  [ "$TICKET" != null ] || { echo "Authentification Proxmox refusée" >&2; exit 1; }
}
# api METHODE CHEMIN [--data-urlencode k=v ...]
api() {
  local m=$1 p=$2; shift 2
  curl -fsSk -X "$m" -b "PVEAuthCookie=$TICKET" -H "CSRFPreventionToken: $CSRF" "$@" "$API$p"
}
wait_task() {
  local upid=$1 st i
  for i in $(seq 1 360); do
    st=$(api GET "/nodes/$NODE/tasks/$(jq -rn --arg u "$upid" '$u|@uri')/status")
    if [ "$(jq -r .data.status <<<"$st")" = stopped ]; then
      [ "$(jq -r .data.exitstatus <<<"$st")" = OK ] || { echo "Tâche en échec : $st" >&2; exit 1; }
      return 0
    fi
    sleep 5
  done
  echo "Tâche trop longue : $upid" >&2; exit 1
}
# Infos d'une VMID dans tout le cluster (vide si absente)
vm_info() { api GET "/cluster/resources?type=vm" | jq -c --argjson id "$1" '.data[]|select(.vmid==$id)'; }
# Refuse toute VMID non réservée ou sans le tag du lab
guard() {
  local id=$1 info
  [[ " $RESERVED_IDS " == *" $id "* ]] || { echo "VMID $id hors plage réservée : refus" >&2; exit 1; }
  info=$(vm_info "$id")
  if [ -n "$info" ] && [[ ";$(jq -r '.tags // ""' <<<"$info");" != *";$TAG;"* ]]; then
    echo "VMID $id existe sans le tag $TAG : ce n'est pas une VM du lab, refus" >&2; exit 1
  fi
}

cmd_template() {
  guard $TPL_ID
  if [ -n "$(vm_info $TPL_ID)" ]; then echo "Modèle $TPL_ID déjà présent"; return; fi
  log "Téléchargement de l'image Debian 13 sur $NODE:$IMPORT_STORAGE"
  if ! api GET "/nodes/$NODE/storage/$IMPORT_STORAGE/content?content=import" | jq -e --arg f "$IMAGE_FILE" '.data[]|select(.volid|endswith($f))' >/dev/null; then
    wait_task "$(api POST "/nodes/$NODE/storage/$IMPORT_STORAGE/download-url" \
      --data-urlencode content=import --data-urlencode "filename=$IMAGE_FILE" --data-urlencode "url=$IMAGE_URL" | jq -r .data)"
  fi
  log "Création du modèle $TPL_ID"
  wait_task "$(api POST "/nodes/$NODE/qemu" \
    --data-urlencode vmid=$TPL_ID --data-urlencode name=tpl-debian13-devsecops \
    --data-urlencode "tags=$TAG" --data-urlencode ostype=l26 --data-urlencode memory=1024 \
    --data-urlencode cpu=host --data-urlencode scsihw=virtio-scsi-single \
    --data-urlencode "scsi0=$STORAGE:0,import-from=$IMPORT_STORAGE:import/$IMAGE_FILE,discard=on" \
    --data-urlencode "ide2=$STORAGE:cloudinit" --data-urlencode boot=order=scsi0 \
    --data-urlencode serial0=socket --data-urlencode vga=serial0 --data-urlencode agent=1 \
    --data-urlencode "net0=virtio,bridge=$BRIDGE" | jq -r .data)"
  api POST "/nodes/$NODE/qemu/$TPL_ID/template" >/dev/null
}

# Snippet cloud-init "vendor" : installe l'agent invité QEMU (arrêt propre, IP visibles dans Proxmox).
# Il complète la config cloud-init de Proxmox (utilisateur, clé SSH) sans la remplacer.
push_snippet() {
  log "Dépôt du snippet cloud-init $SNIPPET"
  ssh -i "$SSH_KEY" -o BatchMode=yes "$PVE_SSH" "cat > /var/lib/vz/snippets/$SNIPPET" <<'YAML'
#cloud-config
package_update: true
packages:
  - qemu-guest-agent
runcmd:
  - systemctl enable --now qemu-guest-agent
YAML
}

cmd_up() {
  push_snippet
  [ -f "$SSH_KEY.pub" ] || { echo "Clé absente : $SSH_KEY.pub" >&2; exit 1; }
  [ -n "$(vm_info $TPL_ID)" ] || cmd_template
  local name id cpu mem disk mac ip
  while read -r name id cpu mem disk mac ip; do
    [ -n "$name" ] || continue
    guard "$id"
    if [ -z "$(vm_info "$id")" ]; then
      log "Création de $name ($id)"
      wait_task "$(api POST "/nodes/$NODE/qemu/$TPL_ID/clone" --data-urlencode newid="$id" \
        --data-urlencode name="$name" --data-urlencode full=1 --data-urlencode storage="$STORAGE" | jq -r .data)"
      api PUT "/nodes/$NODE/qemu/$id/resize" --data-urlencode disk=scsi0 --data-urlencode size="$disk" >/dev/null
    fi
    # Configuration appliquée à chaque fois (idempotent)
    api POST "/nodes/$NODE/qemu/$id/config" \
      --data-urlencode cores="$cpu" --data-urlencode memory="$mem" --data-urlencode "tags=$TAG" \
      --data-urlencode "net0=virtio=$mac,bridge=$BRIDGE" --data-urlencode "ipconfig0=ip=$ip/$PREFIX,gw=$GATEWAY" \
      --data-urlencode ciuser="$ADMIN_USER" --data-urlencode onboot=0 --data-urlencode "cicustom=vendor=$IMPORT_STORAGE:snippets/$SNIPPET" \
      --data-urlencode "sshkeys=$(jq -rn --arg k "$(cat "$SSH_KEY.pub")" '$k|@uri')" >/dev/null
    [ "$(jq -r .status <<<"$(vm_info "$id")")" = running ] || wait_task "$(api POST "/nodes/$NODE/qemu/$id/status/start" | jq -r .data)"
  done <<<"$VMS"
  echo "VMs démarrées. Attends ~1 min puis : providers/proxmox/lab.sh inventory"
}

cmd_inventory() {
  local name id cpu mem disk mac ip
  declare -A IPS
  while read -r name id cpu mem disk mac ip; do
    [ -n "$name" ] || continue
    IPS[$name]=$ip; echo "$name  $ip"
  done <<<"$VMS"
  mkdir -p "$(dirname "$INVENTORY")"
  cat >"$INVENTORY" <<EOF
---
# Généré par providers/proxmox/lab.sh inventory : ne pas modifier, ne pas commiter (IP du lab Proxmox)
all:
  vars:
    ansible_user: $ADMIN_USER
    ansible_ssh_private_key_file: $SSH_KEY
  children:
    controleur:
      hosts:
        vm-ansible:
          ansible_host: ${IPS[vm-ansible]}
    molecule:
      hosts:
        vm-molecule:
          ansible_host: ${IPS[vm-molecule]}
    k3s:
      children:
        k3s_server:
          hosts:
            vm-k3s-server:
              ansible_host: ${IPS[vm-k3s-server]}
        k3s_agent:
          hosts:
            vm-k3s-ci:
              ansible_host: ${IPS[vm-k3s-ci]}
            vm-k3s-prod:
              ansible_host: ${IPS[vm-k3s-prod]}
    gitlab:
      hosts:
        vm-k3s-ci:
    runner:
      hosts:
        vm-molecule:
EOF
  echo "Inventaire écrit : $INVENTORY"
}

each_vm() {
  local action=$1 name id rest
  while read -r name id rest; do
    [ -n "$name" ] || continue
    guard "$id"; [ -n "$(vm_info "$id")" ] || continue
    echo "$action $name"; api POST "/nodes/$NODE/qemu/$id/status/$action" >/dev/null
  done <<<"$VMS"
}

cmd_status() {
  api GET "/cluster/resources?type=vm" | jq -r --arg t "$TAG" \
    '.data[]|select(((.tags//"")|split(";")|index($t)))|[.vmid,.name,.status,.node,(.maxmem/1048576|floor),.maxcpu]|@tsv' |
    column -t -N VMID,Nom,Etat,Noeud,RAM_Mo,vCPU
}

cmd_down() {
  read -r -p "Supprimer les VMs du lab ($RESERVED_IDS) ? Taper 'oui' : " ok
  [ "$ok" = oui ] || exit 1
  local name id rest
  while read -r name id rest; do
    [ -n "$name" ] || continue
    guard "$id"; [ -n "$(vm_info "$id")" ] || continue
    api POST "/nodes/$NODE/qemu/$id/status/stop" >/dev/null || true; sleep 5
    echo "Suppression $name"; wait_task "$(api DELETE "/nodes/$NODE/qemu/$id?purge=1" | jq -r .data)"
  done <<<"$VMS"
}

login
case "${1:-}" in
  template) cmd_template ;;
  up) cmd_up ;;
  inventory) cmd_inventory ;;
  stop) each_vm shutdown ;;
  start) each_vm start ;;
  status) cmd_status ;;
  down) cmd_down ;;
  *) sed -n '2,16p' "$0"; exit 1 ;;
esac
