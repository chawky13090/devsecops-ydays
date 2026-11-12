#!/usr/bin/env bash
# Génère .secrets/lab.secrets.yml (ignoré par git) s'il n'existe pas : mot de passe root de GitLab aléatoire.
# N'écrase JAMAIS un fichier existant : relancer le script est sans risque.
# Usage : scripts/generate_secrets.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FICHIER="$ROOT/.secrets/lab.secrets.yml"

if [ -e "$FICHIER" ]; then
  echo "Secrets déjà présents : $FICHIER (inchangé)"
  exit 0
fi

mkdir -p "$ROOT/.secrets"
chmod 700 "$ROOT/.secrets"
umask 077
# 24 caractères alphanumériques : sans caractère spécial qui poserait problème en YAML ou en shell.
# "cut" lit toute l'entrée (un "head" fermerait le tube trop tôt : SIGPIPE, et pipefail ferait échouer le script).
MOT_DE_PASSE="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
[ "${#MOT_DE_PASSE}" -eq 24 ] || { echo "Génération du mot de passe échouée" >&2; exit 1; }
cat > "$FICHIER" <<YAML
---
# Généré localement par scripts/generate_secrets.sh, jamais commité
gitlab_root_pass: ${MOT_DE_PASSE}
YAML
echo "Secrets créés : $FICHIER"
