#!/usr/bin/env bash
# Lanza NiloCardmed en el host con perfil Pi (defecto en ARM) o PC (desarrollo).
#
#   chmod +x scripts/nilo-launch.sh
#
#   # En tu Debian (detecta x86 y usa perfil PC automáticamente si no indicas dispositivo):
#   ./scripts/nilo-launch.sh all
#   ./scripts/nilo-launch.sh --device pc all
#
#   # En Raspberry Pi (perfil Pi: AP 192.192.192.192, wifi-host, BLE según config.json):
#   ./scripts/nilo-launch.sh all
#   ./scripts/nilo-launch.sh --device pi up
#
#   ./scripts/nilo-launch.sh down
#   ./scripts/nilo-launch.sh verify
#   ./scripts/nilo-launch.sh logs
#
#   # Pi vía Docker (bundle deploy/pi-ghcr):
#   ./scripts/nilo-launch.sh --device pi --runtime docker all
#
# Contraseña GUI: NILOCARDMED_CONNECTION_PASSWORD en .env (default changeme)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=lib/device-profile.sh
source "${SCRIPT_DIR}/lib/device-profile.sh"
# shellcheck source=lib/smoke-lib.sh
source "${SCRIPT_DIR}/lib/smoke-lib.sh"

smoke_REPO_ROOT="${REPO_ROOT}"
smoke_init_paths

NILO_DEVICE="${NILO_DEVICE:-pi}"
NILO_RUNTIME="${NILO_RUNTIME:-native}"
NILO_DEVICE_EXPLICIT=false
CMD="all"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      NILO_DEVICE="$2"
      NILO_DEVICE_EXPLICIT=true
      shift 2
      ;;
    --runtime)
      NILO_RUNTIME="$2"
      shift 2
      ;;
    --profile)
      case "$2" in
        local|pi-native) NILO_RUNTIME=native ;;
        pi-docker) NILO_RUNTIME=docker ;;
        *) NILO_RUNTIME="$2" ;;
      esac
      shift 2
      ;;
    --host)
      smoke_HTTP_HOST="$2"
      shift 2
      ;;
    --port)
      smoke_HTTP_PORT="$2"
      shift 2
      ;;
    --deploy-dir)
      smoke_DEPLOY_DIR="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,26p' "$0"
      exit 0
      ;;
    check|up|start|down|stop|verify|test|logs|all)
      CMD="$1"
      shift
      ;;
    *)
      echo "Opción o comando desconocido: $1" >&2
      exit 2
      ;;
  esac
done

if ! ${NILO_DEVICE_EXPLICIT}; then
  guessed="$(nilo_guess_device_from_cpu)"
  if [[ "${guessed}" != "${NILO_DEVICE}" ]]; then
    log_info "CPU $(uname -m): usando --device ${guessed} (en Pi producción: --device pi)"
    NILO_DEVICE="${guessed}"
  fi
fi

if [[ -f "${REPO_ROOT}/.env" ]]; then
  smoke_load_env_file "${REPO_ROOT}/.env"
fi

nilo_apply_device_profile "${NILO_DEVICE}" "${REPO_ROOT}"

smoke_HTTP_HOST="${smoke_HTTP_HOST:-$(nilo_device_http_host_for_checks "${NILO_DEVICE}")}"
smoke_HTTP_PORT="${NILOCARDMED_HTTP__PORT:-8080}"

case "${NILO_RUNTIME}" in
  native)
    smoke_PROFILE="local"
    if [[ "${NILO_DEVICE}" == pi ]]; then
      smoke_PROFILE="pi-native"
    fi
    ;;
  docker)
    smoke_PROFILE="pi-docker"
    if [[ "${NILO_DEVICE}" == pc ]]; then
      log_warn "Docker GHCR en PC: usa --runtime native para desarrollo local"
    fi
    ;;
  *)
    log_error "Runtime desconocido: ${NILO_RUNTIME} (native|docker)"
    exit 2
    ;;
esac

if [[ "${NILO_RUNTIME}" == docker && -f "${smoke_DEPLOY_DIR}/credentials.env" ]]; then
  smoke_load_env_file "${smoke_DEPLOY_DIR}/credentials.env"
fi

usage_banner() {
  cat <<EOF
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  NiloCardmed  |  dispositivo=${NILO_DEVICE}  runtime=${NILO_RUNTIME}
  Comando: ${CMD}
  GUI: $(smoke_base_url)/
  Log: ${smoke_LOG_FILE}
  Parar: $0 --device ${NILO_DEVICE} down
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
}

cmd_logs() {
  if [[ -f "${smoke_LOG_FILE}" ]]; then
    tail -n 80 -f "${smoke_LOG_FILE}"
  elif [[ "${smoke_PROFILE}" == pi-docker ]]; then
    (cd "${smoke_DEPLOY_DIR}" && docker compose logs -f --tail=80)
  else
    log_warn "No hay log en ${smoke_LOG_FILE}"
  fi
}

ensure_dev_host() {
  if [[ -x "${SCRIPT_DIR}/ensure-local-host-ready.sh" ]]; then
    bash "${SCRIPT_DIR}/ensure-local-host-ready.sh" || log_warn "Preparación host incompleta"
  fi
  # shellcheck source=lib/smoke-lib.sh
  source "${SCRIPT_DIR}/lib/smoke-lib.sh"
  smoke_init_paths
  smoke_ensure_ble_python
}

case "${CMD}" in
  check)
    usage_banner
    ensure_dev_host
    smoke_check_prereqs
    log_info "Prerrequisitos OK."
    ;;
  up|start)
    usage_banner
    ensure_dev_host
    smoke_up
    ;;
  down|stop)
    smoke_down
    ;;
  verify|test)
    usage_banner
    if ! smoke_curl_json GET "/api/status" >/dev/null 2>&1; then
      log_error "Servicio no responde; ejecuta: $0 --device ${NILO_DEVICE} up"
      exit 1
    fi
    smoke_verify
    ;;
  logs)
    cmd_logs
    ;;
  all)
    usage_banner
    ensure_dev_host
    smoke_check_prereqs || true
    smoke_up
    smoke_verify || {
      log_warn "Algunas comprobaciones fallaron — revisa ${smoke_LOG_FILE}"
      exit 1
    }
    ;;
  *)
    echo "Comando: check | up | down | verify | logs | all" >&2
    exit 2
    ;;
esac