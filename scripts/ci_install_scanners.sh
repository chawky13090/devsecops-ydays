#!/usr/bin/env bash
# Installe les scanners de sécurité du pipeline dans $HOME/ci-tools (réutilisé d'un job à l'autre).
# Chaque binaire est vérifié par checksum SHA-256 avant d'être utilisé.
# Usage : ci_install_scanners.sh gitleaks|grype|syft|opengrep ...
set -euo pipefail

# renovate: datasource=github-releases depName=gitleaks/gitleaks extractVersion=^v(?<version>.+)$
GITLEAKS_VERSION="8.30.1"
# renovate: datasource=github-releases depName=anchore/grype extractVersion=^v(?<version>.+)$
GRYPE_VERSION="0.121.3"
# renovate: datasource=github-releases depName=anchore/syft extractVersion=^v(?<version>.+)$
SYFT_VERSION="1.57.1"
OPENGREP_VERSION="1.33.1"
# Opengrep ne publie pas de fichier de checksums : empreinte épinglée à la main.
# Volontairement NON suivi par Renovate : changer la version exige de recalculer OPENGREP_SHA256 (sha256sum du binaire).
OPENGREP_SHA256="46e8133cc490f9f50518061590ce2f6be5a08afaeda034471c0ceda4b3899808"

TOOLS="${CI_TOOLS:-$HOME/ci-tools}"
mkdir -p "$TOOLS/bin"
cd "$(mktemp -d)"

# Télécharge une archive + son fichier de checksums, vérifie, puis extrait le binaire
install_from_archive() {
  local name="$1" repo="$2" version="$3" archive="$4" checksums="$5"
  [ -x "$TOOLS/bin/$name" ] && [ "$("$TOOLS/bin/$name" version 2>/dev/null | grep -c "$version")" -ge 1 ] && return 0
  local base="https://github.com/$repo/releases/download/v$version"
  curl -fsSL -O "$base/$archive" -O "$base/$checksums"
  grep " $archive\$" "$checksums" | sha256sum -c -
  tar -xzf "$archive" "$name"
  install -m 0755 "$name" "$TOOLS/bin/$name"
}

for tool in "$@"; do
  case "$tool" in
    gitleaks) install_from_archive gitleaks gitleaks/gitleaks "$GITLEAKS_VERSION" \
      "gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" "gitleaks_${GITLEAKS_VERSION}_checksums.txt" ;;
    grype) install_from_archive grype anchore/grype "$GRYPE_VERSION" \
      "grype_${GRYPE_VERSION}_linux_amd64.tar.gz" "grype_${GRYPE_VERSION}_checksums.txt" ;;
    syft) install_from_archive syft anchore/syft "$SYFT_VERSION" \
      "syft_${SYFT_VERSION}_linux_amd64.tar.gz" "syft_${SYFT_VERSION}_checksums.txt" ;;
    opengrep)
      if ! { [ -x "$TOOLS/bin/opengrep" ] && echo "$OPENGREP_SHA256  $TOOLS/bin/opengrep" | sha256sum -c --quiet -; }; then
        curl -fsSL -o opengrep "https://github.com/opengrep/opengrep/releases/download/v$OPENGREP_VERSION/opengrep_manylinux_x86"
        echo "$OPENGREP_SHA256  opengrep" | sha256sum -c -
        install -m 0755 opengrep "$TOOLS/bin/opengrep"
      fi ;;
    *) echo "Scanner inconnu : $tool" >&2; exit 1 ;;
  esac
done
