#!/usr/bin/env bash
# shellcheck shell=bash
# Funciones compartidas del asistente pi-ghcr (sin depender del clone completo).

configure_update_env_file() {
  local file="$1"
  local key="$2"
  local value="$3"
  local tmp dir
  dir="$(dirname "${file}")"
  if [[ ! -d "${dir}" ]] || [[ ! -w "${dir}" ]]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo mkdir -p "${dir}"
      if [[ "${file}" == *"/opt/"* ]] || [[ "${dir}" == *"/opt/"* ]]; then
        sudo chown -R "${USER}:${USER}" "${dir}" 2>/dev/null || true
      fi
    fi
  fi
  tmp="$(mktemp)"
  python3 - "${file}" "${key}" "${value}" "${tmp}" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1])
key = sys.argv[2]
value = sys.argv[3]
out_path = Path(sys.argv[4])
lines = src.read_text(encoding="utf-8").splitlines() if src.exists() else []
out: list[str] = []
found = False
for line in lines:
    if line.startswith(f"{key}="):
        if " " in value or '"' in value:
            out.append(f'{key}="{value.replace(chr(34), "")}"')
        else:
            out.append(f"{key}={value}")
        found = True
    else:
        out.append(line)
if not found:
    if " " in value or '"' in value:
        out.append(f'{key}="{value.replace(chr(34), "")}"')
    else:
        out.append(f"{key}={value}")
out_path.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
  if [[ -w "${dir}" ]] 2>/dev/null && { [[ ! -f "${file}" ]] || [[ -w "${file}" ]]; }; then
    mv -f "${tmp}" "${file}"
  else
    sudo mv -f "${tmp}" "${file}"
    sudo chown "${USER}:${USER}" "${file}" 2>/dev/null || true
  fi
}

configure_delete_env_file_key() {
  local file="$1"
  local key="$2"
  [[ -f "${file}" ]] || return 0
  python3 - "$file" "$key" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
key = sys.argv[2] + "="
lines = [ln for ln in path.read_text(encoding="utf-8").splitlines() if not ln.startswith(key)]
path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
PY
}

configure_read_env_value() {
  local file="$1"
  local key="$2"
  [[ -f "${file}" ]] || return 1
  grep -E "^${key}=" "${file}" 2>/dev/null | tail -1 | cut -d= -f2- | sed 's/^"//;s/"$//' || return 1
}

configure_generate_device_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then
    uuidgen | tr '[:upper:]' '[:lower:]' | tr -d '-' | cut -c1-8
  else
    tr -d '-' </proc/sys/kernel/random/uuid | cut -c1-8
  fi
}

configure_generate_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 8
  else
    tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16
  fi
}

configure_password_valid() {
  local pwd="$1"
  [[ -n "${pwd}" && "${pwd}" != "changeme" && ${#pwd} -ge 8 && ${#pwd} -le 63 \
    && "${pwd}" != *"#"* && "${pwd}" != *$'\n'* && "${pwd}" != *$'\r'* ]]
}

configure_read_secret() {
  local prompt="$1"
  local __var="$2"
  local value=""
  read -r -s -p "${prompt}" value </dev/tty || true
  echo >/dev/tty
  printf -v "${__var}" '%s' "${value}"
}

configure_prompt_password() {
  local __out="$1"
  local pwd="" confirm=""
  while ! configure_password_valid "${pwd}"; do
    if [[ -n "${pwd}" ]]; then
      echo "  → 8-63 caracteres, sin #, distinta de 'changeme'." >/dev/tty
    fi
    pwd=""
    configure_read_secret "Contraseña (AP WiFi + login web): " pwd
    configure_read_secret "Repite contraseña: " confirm
    if [[ "${pwd}" != "${confirm}" ]]; then
      echo "  → No coinciden." >/dev/tty
      pwd=""
    fi
  done
  printf -v "${__out}" '%s' "${pwd}"
}

configure_write_device_identity() {
  local data_dir="$1"
  local uuid="$2"
  local name="$3"
  local identity_file="${data_dir}/device-identity.env"
  configure_ensure_host_data_dirs "${data_dir}" "/var/lib/nilocardmed/logs"
  local body="# Identidad del dispositivo (pi-ghcr configure)
DEVICE_UUID=${uuid}
BLE_DEVICE_NAME=${name}"
  if [[ -d "${data_dir}" ]] && [[ -w "${data_dir}" ]]; then
    printf '%s\n' "${body}" >"${identity_file}"
  else
    printf '%s\n' "${body}" | sudo tee "${identity_file}" >/dev/null
  fi
  sudo chmod 600 "${identity_file}" 2>/dev/null || chmod 600 "${identity_file}" 2>/dev/null || true
  sudo chown 1000:1000 "${identity_file}" 2>/dev/null || true
}

configure_load_or_create_identity() {
  local data_dir="$1"
  local identity_file="${data_dir}/device-identity.env"
  configure_ensure_host_data_dirs "${data_dir}" "/var/lib/nilocardmed/logs"

  if [[ -f "${identity_file}" ]]; then
    # shellcheck disable=SC1090
    set -a && source "${identity_file}" && set +a
    if [[ -n "${DEVICE_UUID:-}" ]]; then
      BLE_DEVICE_NAME="${BLE_DEVICE_NAME:-NiloCardmed-${DEVICE_UUID}}"
      export DEVICE_UUID BLE_DEVICE_NAME
      return 0
    fi
  fi

  DEVICE_UUID="$(configure_generate_device_uuid)"
  BLE_DEVICE_NAME="NiloCardmed-${DEVICE_UUID}"
  configure_write_device_identity "${data_dir}" "${DEVICE_UUID}" "${BLE_DEVICE_NAME}"
  export DEVICE_UUID BLE_DEVICE_NAME
}

configure_write_defaults_from_example() {
  local dir="$1"
  local target="${dir}/credentials.env"
  local example="${dir}/credentials.env.example"
  if [[ ! -f "${target}" ]]; then
    cp "${example}" "${target}"
  fi
}

configure_apply_core_env() {
  local cred_file="$1"
  local device_uuid="$2"
  local device_name="$3"
  local password="$4"
  local ser_url="$5"
  local nilo_health="$6"
  local interval="$7"

  configure_update_env_file "${cred_file}" "NILOCARDMED_BLUETOOTH__DEVICE_NAME" "${device_name}"
  configure_update_env_file "${cred_file}" "NILOCARDMED_SER__DEVICE_ID" "${device_uuid}"
  configure_update_env_file "${cred_file}" "NILOCARDMED_CONNECTION_PASSWORD" "${password}"
  configure_update_env_file "${cred_file}" "NILOCARDMED_BLUETOOTH__PASSWORD" "${password}"
  configure_update_env_file "${cred_file}" "WIFI_AP_PASSWORD" "${password}"
  configure_update_env_file "${cred_file}" "NILOCARDMED_SAMPLING__INTERVAL_SECONDS" "${interval}"
  configure_update_env_file "${cred_file}" "NILOCARDMED_BLUETOOTH__ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_BLE_HOST_MINIMAL" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__HOST" "0.0.0.0"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__AP_IP" "192.192.192.192"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__BIND_AP_ONLY" "false"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__PORT" "8080"

  if [[ -n "${ser_url}" ]]; then
    configure_update_env_file "${cred_file}" "NILOCARDMED_SER__URL" "${ser_url}"
  fi
  if [[ -n "${nilo_health}" ]]; then
    configure_update_env_file "${cred_file}" "NILOCARDMED_NILO_NODE__HEALTH_BASE_URL" "${nilo_health}"
  fi
  configure_apply_hospital_ble_profile "${cred_file}"
}

configure_apply_hospital_ble_profile() {
  local cred_file="$1"
  # Hospital: BLE 24/7 (supervisor), muestreo sin depender de WiFi STA, push a Nilo-Node por GATT.
  configure_update_env_file "${cred_file}" "NILOCARDMED_RESILIENCE__BLUETOOTH_SUPERVISOR_ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_RESILIENCE__BLUETOOTH_KEEP_DISCOVERABLE_ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_RESILIENCE__BLUETOOTH_HEALTH_CHECK_INTERVAL_SECONDS" "30"
  configure_update_env_file "${cred_file}" "NILOCARDMED_RESILIENCE__PAUSE_SAMPLING_WITHOUT_WIFI" "false"
  configure_update_env_file "${cred_file}" "NILOCARDMED_SAMPLING__INTERVAL_SECONDS" "0"
  configure_update_env_file "${cred_file}" "NILOCARDMED_NILO_NODE__BLE_PUSH_SAMPLES_ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_NILO_NODE__BLE_PUSH_REQUIRE_CLIENT" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__ENABLED" "true"
  configure_update_env_file "${cred_file}" "NILOCARDMED_HTTP__BIND_AP_ONLY" "false"
}

configure_sync_host_deploy_env() {
  local cred_file="$1"
  local install_dir="${2:-/opt/nilocardmed-pi}"
  local deploy_file="${install_dir}/deploy.env"
  local pwd
  pwd="$(configure_read_env_value "${cred_file}" "NILOCARDMED_CONNECTION_PASSWORD" || true)"
  if [[ ! -d "${install_dir}" ]] || [[ ! -w "${install_dir}" ]]; then
    sudo mkdir -p "${install_dir}" 2>/dev/null || mkdir -p "${install_dir}"
    sudo chown -R "${USER}:${USER}" "${install_dir}" 2>/dev/null || true
  fi
  if [[ ! -f "${deploy_file}" ]]; then
    cat >"${deploy_file}" <<EOF
ENABLE_WIFI=true
ENABLE_WIFI_AP=false
ENABLE_BLUETOOTH=true
BLUETOOTH_ENABLED=true
WIFI_AP_IP=192.192.192.192
WIFI_AP_INTERFACE=uap0
WIFI_STA_INTERFACE=wlan0
WIFI_AP_SSID_PREFIX=Nilocardmed-Config
EOF
  fi
  configure_update_env_file "${deploy_file}" "ENABLE_WIFI_AP" "false"
  configure_update_env_file "${deploy_file}" "ENABLE_BLUETOOTH" "true"
  configure_update_env_file "${deploy_file}" "BLUETOOTH_ENABLED" "true"
  if configure_password_valid "${pwd}"; then
    configure_update_env_file "${deploy_file}" "WIFI_AP_PASSWORD" "${pwd}"
  fi
  configure_update_env_file "${deploy_file}" "WIFI_AP_IP" "192.192.192.192"
}

configure_ensure_host_data_dirs() {
  local data="${1:-/var/lib/nilocardmed/data}"
  local logs="${2:-/var/lib/nilocardmed/logs}"
  local path
  for path in "${data}" "${logs}"; do
    if [[ -d "${path}" ]] && [[ -w "${path}" ]]; then
      continue
    fi
    if [[ "${EUID}" -eq 0 ]]; then
      mkdir -p "${path}"
      chown -R 1000:1000 "${path}" 2>/dev/null || \
        chown -R "${SUDO_USER:-root}:${SUDO_USER:-root}" "${path}" 2>/dev/null || true
    elif command -v sudo >/dev/null 2>&1; then
      sudo mkdir -p "${path}"
      sudo chown -R 1000:1000 "${path}" 2>/dev/null || true
    else
      mkdir -p "${path}" || {
        echo "No se puede crear ${path}" >&2
        return 1
      }
    fi
  done
}

configure_print_summary() {
  local cred_file="$1"
  echo ""
  echo "──────── Resumen ────────"
  echo "  Nombre:     $(configure_read_env_value "${cred_file}" NILOCARDMED_BLUETOOTH__DEVICE_NAME || echo '?')"
  echo "  Device ID:  $(configure_read_env_value "${cred_file}" NILOCARDMED_SER__DEVICE_ID || echo '?')"
  echo "  GUI:        http://127.0.0.1:8080/  (o BLE con NiloNode)"
  echo "  Datos:      $(configure_read_env_value "${cred_file}" HOST_DATA_DIR || echo '/var/lib/nilocardmed/data')"
  echo "  Imagen:     $(configure_read_env_value "${cred_file}" NILOCARDMED_IMAGE || echo '?')"
  ser="$(configure_read_env_value "${cred_file}" NILOCARDMED_SER__URL || true)"
  [[ -n "${ser}" ]] && echo "  SER URL:    ${ser}"
  echo "  Contraseña: (guardada — BLE + login web)"
  echo "────────────────────────"
  echo ""
}
