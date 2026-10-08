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
mkdir -p "${HOST_DATA_DIR:-/var/lib/nilocardmed/data}" "${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"

docker compose --env-file credentials.env pull
docker compose --env-file credentials.env up -d
echo ""
echo "Contenedor nilocardmed en marcha."
echo "GUI: http://192.192.192.192:8080/  (tablet en AP Nilocardmed-Config-xxxx)"
