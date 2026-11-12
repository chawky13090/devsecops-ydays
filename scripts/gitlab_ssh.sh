#!/usr/bin/env bash
# Commande SSH utilisée par git (core.sshCommand) pour joindre le GitLab du lab.
# GitLab (vm-k3s-ci) n'a pas d'IP publique : la connexion passe par vm-ansible (rebond).
# L'IP publique de vm-ansible est lue dans l'inventaire du provider, comme le fait "make ssh".
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INV="$ROOT/inventories/${PROVIDER:-azure}/hosts.yml"
JUMP_IP="$(sed -n '/vm-ansible:/{n;s/.*ansible_host: //p}' "$INV")"
[ -n "$JUMP_IP" ] || { echo "IP de vm-ansible introuvable dans $INV" >&2; exit 1; }

exec ssh -i "${GITLAB_SSH_KEY:-$HOME/.ssh/id_gitlab_lab}" -o IdentitiesOnly=yes \
  -o StrictHostKeyChecking=accept-new \
  -o ProxyCommand="ssh -i ${SSH_KEY:-$HOME/.ssh/devsecops_lab} -o BatchMode=yes -o StrictHostKeyChecking=accept-new -W %h:%p ansible-user@$JUMP_IP" \
  "$@"
