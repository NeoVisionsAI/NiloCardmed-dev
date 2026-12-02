#!/usr/bin/env bash
# Build nativo en la Raspberry (ARM real) — típico 5–15 min, sin esperar GHCR/QEMU (~30 min).
#
# Uso en la Pi (con código en main o rama local):
#   ./build-on-pi.sh              # clona/actualiza repo y construye nilocardmed:local
#   ./build-on-pi.sh --src ~/src/NiloCardmed-dev   # ya tienes el clone
#   ./pi-ready.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
SRC_CACHE="${NILOCARDMED_SRC_CACHE:-${HOME}/.cache/nilocardmed-src}"
USE_SRC=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --src)
      USE_SRC="$(cd "$2" && pwd)"
      shift 2
      ;;
    -h|--help)
      sed -n '2,8p' "$0"
      exit 0
      ;;
    *) shift ;;
  esac
done

# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"

if ! command -v docker >/dev/null 2>&1; then
  echo "Instala Docker en la Pi primero (sudo ./update.sh)."
  exit 1
fi

resolve_src() {
  if [[ -n "${USE_SRC}" ]]; then
    echo "${USE_SRC}"
    return
  fi
  if [[ ! -d "${SRC_CACHE}/.git" ]]; then
    command -v git >/dev/null 2>&1 || {
      echo "Instala git: sudo apt install -y git"
      exit 1
    }
    mkdir -p "$(dirname "${SRC_CACHE}")"
    echo "[build-on-pi] Clone superficial ${REPO} (${BRANCH})…"
    git clone --depth 1 -b "${BRANCH}" \
      "https://github.com/${REPO}.git" "${SRC_CACHE}"
  else
    echo "[build-on-pi] git pull en ${SRC_CACHE}…"
    git -C "${SRC_CACHE}" pull --ff-only origin "${BRANCH}" || true
  fi
  echo "${SRC_CACHE}"
}

SRC="$(resolve_src)"
if [[ ! -f "${SRC}/Dockerfile" ]]; then
  echo "No hay Dockerfile en ${SRC}"
  exit 1
fi

echo "[build-on-pi] docker build (nativo ARM) en ${SRC}…"
export DOCKER_BUILDKIT=1
docker build -t nilocardmed:local -f "${SRC}/Dockerfile" "${SRC}"

[[ -f "${CRED}" ]] || { echo "Falta ${CRED} — ejecuta sudo ./update.sh"; exit 1; }
configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "nilocardmed:local"

echo ""
echo "Imagen local: nilocardmed:local (actualizado credentials.env)"
echo "Arranque: ./deploy.sh   o   ./pi-ready.sh"