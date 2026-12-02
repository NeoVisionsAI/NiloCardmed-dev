#!/usr/bin/env bash
# Diagnóstico en la Pi: datos, montajes, logs del crash.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKER="${DIR}/docker-cmd.sh"
CRED="${DIR}/credentials.env"

echo "=== NiloCardmed diagnose ==="
echo "Directorio deploy: ${DIR}"
uname -m 2>/dev/null || true

data="/var/lib/nilocardmed/data"
logs="/var/lib/nilocardmed/logs"
if [[ -f "${CRED}" ]]; then
  # shellcheck disable=SC1091
  set -a && source "${CRED}" && set +a
  data="${HOST_DATA_DIR:-${data}}"
  logs="${HOST_LOG_DIR:-${logs}}"
fi
echo "HOST_DATA_DIR: ${data}"
echo "HOST_LOG_DIR:  ${logs}"

for path in "${data}" "${logs}"; do
  if [[ -d "${path}" ]]; then
    echo "  OK dir ${path} ($(ls -la "${path}" 2>/dev/null | wc -l) entradas)"
  else
    echo "  FALTA dir ${path} — ejecuta: sudo mkdir -p \"${data}\" \"${logs}\" && sudo chown -R 1000:1000 \"${data}\" \"${logs}\""
  fi
done

cfg="${data}/config.json"
if [[ -f "${cfg}" ]]; then
  echo "config.json: existe (${cfg})"
else
  echo "config.json: no existe aún (normal si el contenedor nunca arrancó bien; se crea en el primer arranque OK)"
fi

if [[ -f "${CRED}" ]]; then
  echo "--- credentials.env (relevante) ---"
  grep -E '^(HOST_DATA_DIR|HOST_LOG_DIR|NILOCARDMED_IMAGE|NILOCARDMED_LIVE_SRC|NILOCARDMED_LIVE_FORCE|NILOCARDMED_DATA_DIR)=' "${CRED}" 2>/dev/null || true
fi

wh="${DIR}/scripts/wifi-host.sh"
if [[ -f "${wh}" ]]; then
  echo "wifi-host.sh: OK"
elif [[ -d "${wh}" ]]; then
  echo "wifi-host.sh: ERROR — Docker creó un directorio en lugar del fichero. Arreglo:"
  echo "  sudo rm -rf \"${wh}\" && sudo ./install-host.sh"
else
  echo "wifi-host.sh: FALTA — sudo ./install-host.sh"
fi

echo "--- contenedor ---"
"${DOCKER}" ps -a --filter name=nilocardmed 2>/dev/null || sudo docker ps -a --filter name=nilocardmed 2>/dev/null || true

if command -v docker >/dev/null 2>&1; then
  img="$(grep -E '^NILOCARDMED_IMAGE=' "${CRED}" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"' || echo ghcr.io/neovisionsai/nilocardmed:latest)"
  if docker image inspect "${img}" >/dev/null 2>&1; then
  docker image inspect "${img}" --format 'Imagen: {{.Os}}/{{.Architecture}}' 2>/dev/null || true
  fi
fi

st="$("${DOCKER}" ps --filter name=nilocardmed --format '{{.Status}}' 2>/dev/null | head -1 || true)"
if echo "${st}" | grep -qi restart; then
  echo ""
  echo "--- últimos logs (causa del Restarting) ---"
  "${DOCKER}" logs nilocardmed --tail 55 2>/dev/null || sudo docker logs nilocardmed --tail 55 2>/dev/null || true
  echo ""
  echo "Prueba en primer plano (ver error completo):"
  echo "  cd ${DIR} && ${DOCKER} compose run --rm --no-deps nilocardmed python -m nilocardmed.main"
fi