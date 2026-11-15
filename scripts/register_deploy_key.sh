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

# On compare la CLÉ (pas seulement le titre) : un poste de pilotage recréé a une nouvelle clé ;
# l'ancienne de même titre est alors retirée, puis la nouvelle ajoutée.
CLE_PUB="$(awk '{print $1" "$2}' "$CLE")"
LISTE="$(gh repo deploy-key list -R "$REPO")"
if printf '%s\n' "$LISTE" | grep -qF "$CLE_PUB"; then
  echo "Clé de déploiement déjà enregistrée sur $REPO"
else
  printf '%s\n' "$LISTE" | awk -F'\t' -v t="$TITRE" '$2==t {print $1}' | while read -r id; do
    gh repo deploy-key delete "$id" -R "$REPO" --yes && echo "Ancienne clé « $TITRE » retirée ($id)"
  done
  gh repo deploy-key add "$CLE" -R "$REPO" -t "$TITRE"
  echo "Clé de déploiement ajoutée à $REPO (lecture seule)"
fi
