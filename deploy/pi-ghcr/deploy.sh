#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${DIR}"

if [[ ! -f credentials.env ]]; then
  echo "Falta credentials.env — ejecuta ./configure.sh --wizard"
  "${DIR}/configure.sh" --wizard
fi

if [[ ! -f .nilocardmed-configured ]]; then
  echo "Completa la configuración con ./configure.sh --wizard"
  exit 1
fi

# Datos persistentes en el host
# shellcheck disable=SC1091
set -a && source credentials.env && set +a
# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"
configure_ensure_host_data_dirs \
  "${HOST_DATA_DIR:-/var/lib/nilocardmed/data}" \
  "${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"

# Imagen local (./build-on-pi.sh) o SKIP_GHCR_PULL=1 → sin esperar GHCR
# shellcheck disable=SC1091
source credentials.env
if [[ "${SKIP_GHCR_PULL:-0}" != "1" ]] && [[ "${NILOCARDMED_IMAGE:-}" != "nilocardmed:local" ]]; then
  "${DIR}/compose.sh" pull
else
  echo "[deploy] Omitiendo pull GHCR (imagen local o SKIP_GHCR_PULL)"
fi
if systemctl is-enabled nilocardmed.service >/dev/null 2>&1; then
  if [[ "${EUID}" -eq 0 ]]; then
    systemctl restart nilocardmed.service
  elif command -v sudo >/dev/null 2>&1; then
    sudo systemctl restart nilocardmed.service
  else
    "${DIR}/compose.sh" up -d --remove-orphans
  fi
else
  "${DIR}/compose.sh" up -d --remove-orphans
fi
echo ""
echo "Contenedor nilocardmed en marcha."
echo "GUI: http://192.192.192.192:8080/  (tablet en AP Nilocardmed-Config-xxxx)"
