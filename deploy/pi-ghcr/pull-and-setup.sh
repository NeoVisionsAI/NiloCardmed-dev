#!/usr/bin/env bash
# Un solo comando en la Pi: bundle deploy/pi-ghcr + scripts de host (/opt/nilocardmed-pi).
#
#   cd ~/nilocardmed-pi
#   curl -fsSL "https://raw.githubusercontent.com/NeoVisionsAI/NiloCardmed-dev/main/deploy/pi-ghcr/pull-and-setup.sh" -o pull-and-setup.sh
#   sudo ./pull-and-setup.sh
#
# Siguientes veces en la misma carpeta:
#   sudo ./pull-and-setup.sh
#
set -euo pipefail

REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/deploy/pi-ghcr"

# Si se invoca con curl | bash, fija directorio de trabajo.
if [[ -n "${NILO_DEPLOY_DIR:-}" ]]; then
  DIR="$(cd "${NILO_DEPLOY_DIR}" && pwd)"
elif [[ -f "${BASH_SOURCE[0]}" ]]; then
  DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  DIR="${HOME}/nilocardmed-pi"
fi
mkdir -p "${DIR}"
cd "${DIR}"

echo "[pull-and-setup] Descargando bootstrap.sh…"
curl -fsSL "${BASE}/bootstrap.sh" -o "${DIR}/bootstrap.sh"
chmod +x "${DIR}/bootstrap.sh"

echo "[pull-and-setup] Bootstrap (scripts deploy/pi-ghcr)…"
"${DIR}/bootstrap.sh"

run_host_install() {
  echo "[pull-and-setup] install-host (AP, WiFi, systemd, scripts /opt)…"
  export NILO_DEPLOY_DIR="${DIR}"
  "${DIR}/install-host.sh"
}

if [[ "${EUID}" -ne 0 ]]; then
  exec sudo -E env NILO_DEPLOY_DIR="${DIR}" "${0}"
fi

run_host_install

echo ""
echo "Listo. Siguiente:"
echo "  cd ${DIR}"
echo "  ./update.sh fast      # desplegar app (~10 s tras el primer pull/build)"
echo "  ./pi-ready.sh         # BLE + navegador"