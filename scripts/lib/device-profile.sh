#!/usr/bin/env bash
# Perfiles de despliegue: Pi (producción) vs PC (desarrollo en el host).

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

nilo_apply_device_profile() {
  local device="${1:-pi}"
  local repo_root="${2:-}"

  case "${device}" in
    pc)
      export NILOCARDMED_HTTP__ENABLED=true
      export NILOCARDMED_HTTP__PORT="${NILOCARDMED_HTTP__PORT:-8080}"
      export NILOCARDMED_HTTP__HOST=0.0.0.0
      export NILOCARDMED_HTTP__BIND_AP_ONLY=false
      export NILOCARDMED_HTTP__AP_IP=127.0.0.1
      export NILOCARDMED_DATA_DIR="${NILOCARDMED_DATA_DIR:-${repo_root}/data}"
      export NILOCARDMED_LOG_DIR="${NILOCARDMED_LOG_DIR:-${repo_root}/data/logs}"
      export NILOCARDMED_WIFI__BACKEND="${NILOCARDMED_WIFI__BACKEND:-auto}"
      export NILOCARDMED_WIFI__INTERFACE="${NILOCARDMED_WIFI__INTERFACE:-wlan0}"
      log_info "Perfil dispositivo: PC (GUI http://127.0.0.1:${NILOCARDMED_HTTP__PORT}/)"
      ;;
    pi)
      export NILOCARDMED_HTTP__ENABLED=true
      export NILOCARDMED_HTTP__PORT="${NILOCARDMED_HTTP__PORT:-8080}"
      export NILOCARDMED_HTTP__HOST=0.0.0.0
      export NILOCARDMED_HTTP__BIND_AP_ONLY=true
      export NILOCARDMED_HTTP__AP_IP=192.192.192.192
      export NILOCARDMED_HTTP__AP_INTERFACE=uap0
      export NILOCARDMED_WIFI__BACKEND=auto
      export NILOCARDMED_WIFI__INTERFACE=wlan0
      export NILOCARDMED_WIFI__HOST_SCRIPT_PATH="${repo_root}/scripts/wifi-host.sh"
      export NILOCARDMED_WIFI__FAIL_CONNECT_WITHOUT_CONNECTIVITY=false
      export NILOCARDMED_RESILIENCE__PAUSE_SAMPLING_WITHOUT_WIFI=true
      log_info "Perfil dispositivo: Raspberry Pi (GUI http://192.192.192.192:${NILOCARDMED_HTTP__PORT}/ vía AP)"
      ;;
    *)
      log_error "Dispositivo desconocido: ${device} (usa pc o pi)"
      return 1
      ;;
  esac
}

nilo_device_http_host_for_checks() {
  local device="${1:-pc}"
  local port="${NILOCARDMED_HTTP__PORT:-8080}"
  case "${device}" in
    pc) echo "127.0.0.1" ;;
    pi) echo "${NILOCARDMED_HTTP__AP_IP:-192.192.192.192}" ;;
    *) echo "127.0.0.1" ;;
  esac
}

nilo_guess_device_from_cpu() {
  local arch
  arch="$(uname -m 2>/dev/null || echo unknown)"
  case "${arch}" in
    arm*|aarch64) echo "pi" ;;
    *) echo "pc" ;;
  esac
}