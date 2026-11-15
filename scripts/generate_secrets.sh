#!/usr/bin/env bash
# Génère .secrets/lab.secrets.yml (ignoré par git) : mots de passe aléatoires des outils du lab.
# Idempotent : crée le fichier s'il manque et n'AJOUTE que les clés absentes, sans jamais modifier une valeur
# existante. Relancer le script est donc sans risque, et un nouvel outil ajoute sa clé sans casser les autres.
# Usage : scripts/generate_secrets.sh [fichier]  (un fichier par lab : Azure lab.secrets.yml, Proxmox proxmox.secrets.yml)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FICHIER="${1:-$ROOT/.secrets/lab.secrets.yml}"

# Clés attendues : "nom_de_la_variable|commentaire"
CLES=(
  "gitlab_root_pass|mot de passe du compte root de GitLab"
  "semaphore_admin_pass|mot de passe du compte admin de Semaphore"
  "splunk_uf_test_admin_pass|mot de passe admin du Splunk UF pour les essais depuis Semaphore (modèle de test)"
)

mot_de_passe() {
  # 24 caractères alphanumériques : sans caractère spécial qui poserait problème en YAML ou en shell.
  # "cut" lit toute l'entrée (un "head" fermerait le tube trop tôt : SIGPIPE, et pipefail ferait échouer le script).
  local mdp
  mdp="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
  [ "${#mdp}" -eq 24 ] || { echo "Génération du mot de passe échouée" >&2; exit 1; }
  printf '%s' "$mdp"
}

mkdir -p "$ROOT/.secrets"
chmod 700 "$ROOT/.secrets"
umask 077

if [ ! -e "$FICHIER" ]; then
  printf -- '---\n# Généré localement par scripts/generate_secrets.sh, jamais commité\n' > "$FICHIER"
  echo "Fichier créé : $FICHIER"
fi

# "umask" ne joue qu'à la création : on impose aussi les droits sur un fichier déjà existant
chmod 600 "$FICHIER"

ajoutees=0
for entree in "${CLES[@]}"; do
  nom="${entree%%|*}"
  commentaire="${entree#*|}"
  if grep -qE "^${nom}:" "$FICHIER"; then
    continue
  fi
  printf '# %s\n%s: %s\n' "$commentaire" "$nom" "$(mot_de_passe)" >> "$FICHIER"
  echo "Clé ajoutée : $nom"
  ajoutees=$((ajoutees + 1))
done

[ "$ajoutees" -gt 0 ] || echo "Secrets à jour : $FICHIER (inchangé)"
