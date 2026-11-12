#!/usr/bin/env bash
# Prépare ton poste pour pousser vers le GitLab du lab :
#  1. crée la clé SSH dédiée ~/.ssh/id_gitlab_lab si elle n'existe pas ;
#  2. place sa partie PUBLIQUE dans inventories/lab/ssh_keys/ (le rôle gitlab_project la déclare sur GitLab) ;
#  3. ajoute le remote "gitlab" et règle core.sshCommand (rebond par vm-ansible, voir scripts/gitlab_ssh.sh).
# Idempotent. Après la 1re exécution : commit + "make deploy-gitlab-project", puis "git push gitlab main".
# Usage : scripts/setup_gitlab_remote.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLE="${GITLAB_SSH_KEY:-$HOME/.ssh/id_gitlab_lab}"
DOSSIER_CLES="$ROOT/inventories/lab/ssh_keys"
INV="$ROOT/inventories/lab/hosts.yml"
PROJET="${GITLAB_PROJECT:-root/devsecops}"

# IP privée de GitLab (vm-k3s-ci) lue dans l'inventaire du lab
IP_GITLAB="$(sed -n '/vm-k3s-ci:/{n;s/.*ansible_host: //p}' "$INV" | head -1)"
[ -n "$IP_GITLAB" ] || { echo "IP de GitLab introuvable dans $INV" >&2; exit 1; }

if [ ! -e "$CLE" ]; then
  ssh-keygen -q -t ed25519 -N '' -C "devsecops-gitlab-lab" -f "$CLE"
  echo "Clé créée : $CLE"
fi

mkdir -p "$DOSSIER_CLES"
# Identité de la clé : type + contenu (sans le commentaire)
IDENTITE="$(cut -d' ' -f1,2 "$CLE.pub")"
if grep -qsF "$IDENTITE" "$DOSSIER_CLES"/*.pub 2>/dev/null; then
  echo "Clé publique déjà déclarée dans $DOSSIER_CLES"
else
  cp "$CLE.pub" "$DOSSIER_CLES/$(id -un)-$(hostname -s).pub"
  echo "Clé publique ajoutée dans $DOSSIER_CLES : à commiter"
fi

URL="ssh://git@$IP_GITLAB/$PROJET.git"
if git -C "$ROOT" remote get-url gitlab >/dev/null 2>&1; then
  git -C "$ROOT" remote set-url gitlab "$URL"
else
  git -C "$ROOT" remote add gitlab "$URL"
fi
git -C "$ROOT" config core.sshCommand '"$(git rev-parse --show-toplevel)/scripts/gitlab_ssh.sh"'
echo "Remote gitlab : $URL"
