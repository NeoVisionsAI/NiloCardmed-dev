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
if [[ -f "${CRED}" ]] && grep -qE '^SKIP_GHCR_PULL=1' "${CRED}" 2>/dev/null; then
  echo "AVISO: SKIP_GHCR_PULL=1 — quizá imagen antigua; quita esa línea y ./go.sh"
fi
if command -v docker >/dev/null 2>&1; then
  _img="$(grep -E '^NILOCARDMED_IMAGE=' "${CRED}" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"' || echo ghcr.io/neovisionsai/nilocardmed:latest)"
  _arch="$(docker image inspect "${_img}" --format '{{.Architecture}}' 2>/dev/null || echo '?')"
  _host="$(uname -m 2>/dev/null || echo '?')"
  if [[ "${_arch}" != "?" && "${_host}" == "aarch64" && "${_arch}" == "arm" ]]; then
    echo "AVISO: imagen ${_arch} en Pi ${_host} — pull GHCR arm64: sed -i '/^SKIP_GHCR_PULL=/d' credentials.env && ./fast-deploy.sh"
  fi
fi
unset _img _arch _host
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