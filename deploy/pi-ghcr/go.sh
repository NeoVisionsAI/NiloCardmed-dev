#!/usr/bin/env bash
# Pi nueva o re-instalación: un solo script (sin mkdir/usermod a mano).
# Comprueba apt/curl/git, actualiza scripts desde GitHub, Docker, host, deploy.
#
#   mkdir -p ~/nilocardmed-pi && cd ~/nilocardmed-pi
#   curl -fsSL "https://raw.githubusercontent.com/NeoVisionsAI/NiloCardmed-dev/main/deploy/pi-ghcr/go.sh" -o go.sh
#   chmod +x go.sh
#   ./go.sh
#
# Repetir ./go.sh para actualizar scripts desde GitHub y redeployar.
set -euo pipefail

REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/deploy/pi-ghcr"

if [[ -n "${NILO_DEPLOY_DIR:-}" ]]; then
  DIR="$(cd "${NILO_DEPLOY_DIR}" && pwd)"
elif [[ -f "${BASH_SOURCE[0]:-}" ]]; then
  DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  DIR="${HOME}/nilocardmed-pi"
fi
mkdir -p "${DIR}"
cd "${DIR}"

ensure_prerequisites() {
  local prereq="${DIR}/ensure-prereqs.sh"
  if [[ -x "${prereq}" ]]; then
    bash "${prereq}"
    return
  fi
  if command -v curl >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
    echo "[go] curl y git OK (ensure-prereqs.sh en el próximo refresh)"
    return
  fi
  echo "[go] Instalando curl/git (apt)…"
  export DEBIAN_FRONTEND=noninteractive
  if [[ "${EUID}" -eq 0 ]]; then
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl git
  else
    sudo apt-get update -qq
    sudo apt-get install -y -qq ca-certificates curl git
  fi
}

refresh_scripts() {
  local tmp f
  echo "[go] Actualizando scripts desde ${BRANCH}…"
  tmp="${DIR}/.go-fetch.$$"
  for f in bootstrap.sh go.sh update.sh pull-and-setup.sh docker-cmd.sh ensure-docker.sh ensure-prereqs.sh status.sh sync-runtime-config.sh diagnose.sh fast-deploy.sh compose.sh; do
    if curl -fsSL "${BASE}/${f}" -o "${tmp}"; then
      mv -f "${tmp}" "${DIR}/${f}"
      chmod +x "${DIR}/${f}" 2>/dev/null || true
    fi
  done
  rm -f "${tmp}"
  "${DIR}/bootstrap.sh"
}

run_install_host() {
  echo "[go] Host (Docker sudo, BLE, datos en /var/lib/nilocardmed)…"
  if [[ "${EUID}" -eq 0 ]]; then
    export NILO_DEPLOY_DIR="${DIR}"
    "${DIR}/install-host.sh"
  else
    sudo env NILO_DEPLOY_DIR="${DIR}" "${DIR}/install-host.sh"
  fi
}

ensure_configuration() {
  local cred="${DIR}/credentials.env"
  local marker="${DIR}/.nilocardmed-configured"
  if [[ -f "${cred}" && -f "${marker}" ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    echo "[go] Primera vez: conecta con SSH interactivo y vuelve a ejecutar ./go.sh"
    echo "     (o: ./configure.sh --wizard y luego ./go.sh)"
    exit 1
  fi
  echo "[go] Asistente de configuración (una vez)…"
  "${DIR}/configure.sh" --wizard
}

ensure_data_dirs() {
  # shellcheck source=configure-lib.sh
  source "${DIR}/configure-lib.sh"
  local data logs
  if [[ -f "${DIR}/credentials.env" ]]; then
    # shellcheck disable=SC1091
    set -a && source "${DIR}/credentials.env" && set +a
  fi
  data="${HOST_DATA_DIR:-/var/lib/nilocardmed/data}"
  logs="${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"
  configure_ensure_host_data_dirs "${data}" "${logs}"
}

deploy_and_ready() {
  echo "[go] Desplegando aplicación…"
  "${DIR}/fast-deploy.sh"
  echo "[go] BLE + servicios…"
  "${DIR}/pi-ready.sh" --no-browser
}

main() {
  ensure_prerequisites
  refresh_scripts
  # Tras curl, la versión en disco es la nueva; re-ejecutar para no seguir con el script viejo en memoria.
  if [[ "${NILO_GO_SELF_REFRESH:-0}" != "1" ]]; then
    export NILO_GO_SELF_REFRESH=1
    export NILO_DEPLOY_DIR="${DIR}"
    exec "${DIR}/go.sh" "$@"
  fi
  run_install_host
  ensure_data_dirs
  ensure_configuration
  deploy_and_ready

  echo ""
  echo "════════════════ NiloCardmed operativo ════════════════"
  echo "  Iteración código:  ./update.sh fast"
  echo "  Actualizar todo:   ./go.sh"
  echo "  BLE nombre/clave:  ver salida de pi-ready arriba"
  echo "  Estado:      ./status.sh"
  echo "══════════════════════════════════════════════════════"
}

main "$@"