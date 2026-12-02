#!/usr/bin/env bash
# Estado rápido (usa docker-cmd, no hace falta grupo docker).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKER="${DIR}/docker-cmd.sh"
CRED="${DIR}/credentials.env"
port=8080
[[ -f "${CRED}" ]] && port="$(grep -E '^NILOCARDMED_HTTP__PORT=' "${CRED}" 2>/dev/null | tail -1 | cut -d= -f2 || echo 8080)"

st="$("${DOCKER}" ps --filter name=nilocardmed --format '{{.Status}}' 2>/dev/null | head -1)"
"${DOCKER}" ps --filter name=nilocardmed 2>/dev/null || true
if echo "${st}" | grep -qi restart; then
  echo "Contenedor reiniciando — últimos logs:"
  "${DOCKER}" logs nilocardmed --tail 35 2>/dev/null || true
  echo "Arreglo habitual: ./go.sh"
  exit 1
fi
lan="$(hostname -I 2>/dev/null | awk '{print $1}')"
if curl -fsS --max-time 3 "http://127.0.0.1:${port}/api/status" >/dev/null; then
  echo "HTTP: OK — http://127.0.0.1:${port}/"
  [[ -n "${lan}" ]] && echo "      LAN — http://${lan}:${port}/"
else
  echo "HTTP: no responde en puerto ${port} (revisa: ./go.sh)"
fi
bluetoothctl show 2>/dev/null | grep -E 'Powered|Discoverable|Alias' || true