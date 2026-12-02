#!/usr/bin/env bash
# Descarga el bundle deploy/pi-ghcr desde GitHub (sin clonar el repo completo).
set -euo pipefail

REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/deploy/pi-ghcr"
DIR="${NILO_DEPLOY_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)}"

FILES=(
  compose.yaml
  credentials.env.example
  configure-lib.sh
  configure.sh
  deploy.sh
  update.sh
  sync.sh
  install-host.sh
  nilocardmed.service.in
  pi-ready.sh
  README.md
  bootstrap.sh
)

mkdir -p "${DIR}"
for f in "${FILES[@]}"; do
  curl -fsSL "${BASE}/${f}" -o "${DIR}/${f}"
done
chmod +x "${DIR}"/*.sh 2>/dev/null || true
bash -n "${DIR}/bootstrap.sh"
echo "Bootstrap OK en ${DIR}"
