#!/usr/bin/env bash
# Enregistre la clé publique du poste de pilotage comme clé de déploiement GitHub
# (lecture seule : le poste peut cloner le dépôt, jamais y écrire).
# Usage : scripts/register_deploy_key.sh <inventaire> <dépôt GitHub, ex. chawky13090/devsecops-ydays>
set -euo pipefail

INV="${1:?inventaire manquant}"
REPO="${2:?dépôt GitHub manquant}"
# Un titre par provider : chaque poste de pilotage a sa propre clé (Azure garde le titre historique)
PROV="${3:-azure}"
TITRE="vm-ansible (poste de pilotage)"; [ "$PROV" = azure ] || TITRE="vm-ansible (poste de pilotage $PROV)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLE="$ROOT/.secrets/id_github.pub"

mkdir -p "$ROOT/.secrets"
# Seule la clé PUBLIQUE quitte la VM
"$ROOT/.venv/bin/ansible" controleur -i "$INV" -m fetch \
  -a "src=/home/ansible-user/.ssh/id_github.pub dest=$CLE flat=yes" >/dev/null

if gh repo deploy-key list -R "$REPO" | grep -qF "$TITRE"; then
  echo "Clé de déploiement déjà enregistrée sur $REPO"
else
  gh repo deploy-key add "$CLE" -R "$REPO" -t "$TITRE"
  echo "Clé de déploiement ajoutée à $REPO (lecture seule)"
fi
