#!/usr/bin/env bash
# Prepara el host para BLE/WiFi NiloCardmed (idempotente). Se invoca desde nilo-launch.sh.
#
#   ./scripts/ensure-local-host-ready.sh           # prueba sudo si hace falta
#   sudo ./scripts/ensure-local-host-ready.sh      # tareas de root

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
INSTALL_DIR="${INSTALL_DIR:-${REPO_ROOT}}"
ENV_FILE="${ENV_FILE:-${REPO_ROOT}/.env}"

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

RUN_AS_ROOT=false
QUICK=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --as-root) RUN_AS_ROOT=true; shift ;;
    --quick) QUICK=true; shift ;;
    -h|--help)
      sed -n '2,8p' "$0"
      exit 0
      ;;
    *) shift ;;
  esac
done

user_in_group() {
  local user="$1" group="$2"
  id -nG "${user}" 2>/dev/null | grep -qw "${group}"
}

missing_groups_for_user() {
  local user="$1"
  local group missing=()
  for group in bluetooth plugdev dialout video docker; do
    getent group "${group}" >/dev/null 2>&1 || continue
    if ! user_in_group "${user}" "${group}"; then
      missing+=("${group}")
    fi
  done
  ((${#missing[@]} > 0)) && printf '%s\n' "${missing[@]}"
}

ensure_root_elevation() {
  if [[ "${EUID}" -eq 0 ]]; then
    return 0
  fi
  local target_user="${USER}"
  local missing
  missing="$(missing_groups_for_user "${target_user}" || true)"
  local dbus_policy="/etc/dbus-1/system.d/ukBaz.bluezero.conf"
  if [[ -z "${missing}" ]] \
    && [[ -f "${REPO_ROOT}/data/.host-bluetooth-prepared" ]] \
    && [[ -f "${dbus_policy}" ]]; then
    return 0
  fi
  if sudo -n true 2>/dev/null; then
    log_info "Preparando host (grupos BlueZ/D-Bus)…"
    exec sudo -E env INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${ENV_FILE}" REPO_ROOT="${REPO_ROOT}" \
      bash "${SCRIPT_DIR}/ensure-local-host-ready.sh" --as-root
  fi
  if [[ "${QUICK}" == true ]]; then
    log_warn "Grupos Bluetooth pendientes — ejecuta: sudo ${SCRIPT_DIR}/ensure-local-host-ready.sh"
    return 0
  fi
  log_info "Se necesita sudo una vez para Bluetooth (grupos + BlueZ)…"
  exec sudo -E env INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${ENV_FILE}" REPO_ROOT="${REPO_ROOT}" \
    bash "${SCRIPT_DIR}/ensure-local-host-ready.sh" --as-root
}

run_root_tasks() {
  local run_user="${SUDO_USER:-${USER:-root}}"
  if [[ "${run_user}" == root ]] || [[ -z "${run_user}" ]]; then
    log_warn "No se pudo determinar usuario (SUDO_USER); omitiendo usermod"
    run_user=""
  fi

  export REPO_ROOT INSTALL_DIR

  # shellcheck source=lib/install-host-deps.sh
  source "${SCRIPT_DIR}/lib/install-host-deps.sh"

  if [[ -n "${run_user}" ]] && id "${run_user}" >/dev/null 2>&1; then
    ensure_run_user_groups "${run_user}"
  fi

  ensure_bluezero_dbus_policy
  ensure_bluez_experimental
  ensure_bluez_auto_enable

  if command -v rfkill >/dev/null 2>&1; then
    rfkill unblock bluetooth 2>/dev/null || true
  fi

  if systemctl list-unit-files bluetooth.service >/dev/null 2>&1; then
    systemctl start bluetooth.service 2>/dev/null || true
  fi

  local powered_script="${REPO_ROOT}/scripts/ensure-bluetooth-powered.sh"
  if [[ -f "${powered_script}" ]]; then
    chmod +x "${powered_script}" 2>/dev/null || true
    INSTALL_DIR="${REPO_ROOT}" ENV_FILE="${ENV_FILE}" bash "${powered_script}" || \
      log_warn "ensure-bluetooth-powered: revisa bluetoothctl show"
  fi

  mkdir -p "${REPO_ROOT}/data"
  date -Iseconds >"${REPO_ROOT}/data/.host-bluetooth-prepared"
  log_info "Host preparado para NiloCardmed (usuario=${run_user:-?})"
}

if [[ "${RUN_AS_ROOT}" == true ]] || [[ "${EUID}" -eq 0 ]]; then
  run_root_tasks
  exit 0
fi

ensure_root_elevation