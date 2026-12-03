#!/usr/bin/env bash
# Asistente interactivo — genera credentials.env (primera vez o cambios).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"

CRED="${DIR}/credentials.env"
MARKER="${DIR}/.nilocardmed-configured"

usage() {
  cat <<EOF
Uso: ./configure.sh [--wizard|--menu]

  --wizard   Instalación guiada (por defecto si no hay .nilocardmed-configured)
  --menu     Menú para cambiar opciones concretas
EOF
}

run_wizard() {
  configure_write_defaults_from_example "${DIR}"

  local data_dir
  data_dir="$(configure_read_env_value "${CRED}" HOST_DATA_DIR || echo /var/lib/nilocardmed/data)"
  configure_load_or_create_identity "${data_dir}"

  echo ""
  echo "╔══════════════════════════════════════════════════════════╗"
  echo "║  NiloCardmed — configuración inicial (Raspberry Pi)    ║"
  echo "╚══════════════════════════════════════════════════════════╝"
  echo ""
  echo "La contraseña que elijas se usa para:"
  echo "  • Autenticación BLE (NiloNode)"
  echo "  • Login de la web http://127.0.0.1:8080/ (opcional, monitor local)"
  echo ""

  # --- ID dispositivo ---
  echo "Identificador del dispositivo (SER / nombre NiloCardmed-xxxx)"
  echo "  Actual: ${DEVICE_UUID} → ${BLE_DEVICE_NAME}"
  read -r -p "ID personalizado [Enter = mantener/generar ${DEVICE_UUID}]: " custom_id </dev/tty || true
  custom_id="$(echo "${custom_id}" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-f0-9')"
  if [[ -n "${custom_id}" ]]; then
    if [[ ${#custom_id} -lt 4 || ${#custom_id} -gt 32 ]]; then
      echo "ID ignorado (usa 4-32 caracteres hex); se mantiene ${DEVICE_UUID}." >/dev/tty
    else
      DEVICE_UUID="${custom_id}"
      BLE_DEVICE_NAME="NiloCardmed-${DEVICE_UUID}"
    fi
  fi
  configure_write_device_identity "${data_dir}" "${DEVICE_UUID}" "${BLE_DEVICE_NAME}"
  echo "  → ${BLE_DEVICE_NAME} (ID=${DEVICE_UUID})"
  echo ""

  # --- Contraseña ---
  local existing_pwd=""
  existing_pwd="$(configure_read_env_value "${CRED}" NILOCARDMED_CONNECTION_PASSWORD || true)"
  local password=""
  if configure_password_valid "${existing_pwd}"; then
    read -r -p "¿Cambiar contraseña AP/web? [s/N]: " chpw </dev/tty || true
    if [[ "${chpw,,}" == "s" || "${chpw,,}" == "y" ]]; then
      configure_prompt_password password
    else
      password="${existing_pwd}"
      echo "  → Se mantiene la contraseña actual."
    fi
  else
    read -r -p "¿Generar contraseña aleatoria? [G/n]: " genpw </dev/tty || genpw="G"
    if [[ "${genpw,,}" != "n" ]]; then
      password="$(configure_generate_password)"
      echo "  → Contraseña generada (guárdala): ${password}" >/dev/tty
    else
      echo "Elige contraseña (mín. 8 caracteres, sin #):"
      configure_prompt_password password
    fi
  fi
  echo ""

  # --- SER ---
  local ser_url=""
  ser_url="$(configure_read_env_value "${CRED}" NILOCARDMED_SER__URL || true)"
  read -r -p "URL servidor SER [Enter = ${ser_url:-omitir}]: " ser_in </dev/tty || true
  ser_in="$(echo "${ser_in}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -n "${ser_in}" ]] && ser_url="${ser_in}"
  echo ""

  # --- Nilo-Node health ---
  local nilo_health=""
  nilo_health="$(configure_read_env_value "${CRED}" NILOCARDMED_NILO_NODE__HEALTH_BASE_URL || true)"
  read -r -p "URL base Nilo-Node /health [Enter = ${nilo_health:-gateway automático}]: " nilo_in </dev/tty || true
  nilo_in="$(echo "${nilo_in}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -n "${nilo_in}" ]] && nilo_health="${nilo_in}"
  echo ""

  # --- Intervalo (0 = bajo demanda por BLE sample_request) ---
  local interval="0"
  interval="$(configure_read_env_value "${CRED}" NILOCARDMED_SAMPLING__INTERVAL_SECONDS || echo 0)"
  read -r -p "Intervalo captura seg (0=bajo demanda BLE) [${interval}]: " int_in </dev/tty || true
  [[ -n "${int_in}" && "${int_in}" =~ ^[0-9]+$ ]] && interval="${int_in}"
  echo ""

  configure_apply_core_env "${CRED}" "${DEVICE_UUID}" "${BLE_DEVICE_NAME}" "${password}" \
    "${ser_url}" "${nilo_health}" "${interval}"
  configure_sync_host_deploy_env "${CRED}" "${NILOCARDMED_INSTALL_DIR:-/opt/nilocardmed-pi}"

  chmod 600 "${CRED}" 2>/dev/null || true
  date -Iseconds >"${MARKER}" 2>/dev/null || echo "ok" >"${MARKER}"

  configure_print_summary "${CRED}"
  echo "Configuración guardada en ${CRED}"
  echo "Siguiente paso: sudo ./update.sh   (o sudo ./install-host.sh && ./deploy.sh)"
}

run_menu() {
  configure_write_defaults_from_example "${DIR}"
  while true; do
    echo ""
    echo "=== NiloCardmed — menú configuración ==="
    echo "  1) Asistente completo (reconfigurar todo)"
    echo "  2) Cambiar contraseña AP + web"
    echo "  3) Cambiar ID / nombre dispositivo"
    echo "  4) URL servidor SER"
    echo "  5) URL health Nilo-Node"
    echo "  6) Intervalo de captura (segundos)"
    echo "  7) Ver resumen"
    echo "  8) Salir"
    read -r -p "Opción [1-8]: " opt </dev/tty || opt="8"
    case "${opt}" in
      1) run_wizard; return 0 ;;
      2)
        local password=""
        configure_prompt_password password
        configure_update_env_file "${CRED}" NILOCARDMED_CONNECTION_PASSWORD "${password}"
        configure_update_env_file "${CRED}" NILOCARDMED_BLUETOOTH__PASSWORD "${password}"
        configure_update_env_file "${CRED}" WIFI_AP_PASSWORD "${password}"
        configure_sync_host_deploy_env "${CRED}" "${NILOCARDMED_INSTALL_DIR:-/opt/nilocardmed-pi}"
        echo "Contraseña actualizada. Reinicia AP: sudo systemctl restart nilocardmed-wifi-ap"
        ;;
      3)
        local data_dir custom_id name
        data_dir="$(configure_read_env_value "${CRED}" HOST_DATA_DIR || echo /var/lib/nilocardmed/data)"
        configure_load_or_create_identity "${data_dir}"
        read -r -p "Nuevo ID (hex, Enter=mantener ${DEVICE_UUID}): " custom_id </dev/tty || true
        custom_id="$(echo "${custom_id}" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-f0-9')"
        [[ -z "${custom_id}" ]] && custom_id="${DEVICE_UUID}"
        name="NiloCardmed-${custom_id}"
        configure_update_env_file "${CRED}" NILOCARDMED_SER__DEVICE_ID "${custom_id}"
        configure_update_env_file "${CRED}" NILOCARDMED_BLUETOOTH__DEVICE_NAME "${name}"
        mkdir -p "${data_dir}"
        printf 'DEVICE_UUID=%s\nBLE_DEVICE_NAME=%s\n' "${custom_id}" "${name}" >"${data_dir}/device-identity.env"
        echo "→ ${name}"
        ;;
      4)
        local ser=""
        read -r -p "NILOCARDMED_SER__URL: " ser </dev/tty || true
        configure_update_env_file "${CRED}" NILOCARDMED_SER__URL "${ser}"
        ;;
      5)
        local u=""
        read -r -p "NILOCARDMED_NILO_NODE__HEALTH_BASE_URL: " u </dev/tty || true
        configure_update_env_file "${CRED}" NILOCARDMED_NILO_NODE__HEALTH_BASE_URL "${u}"
        ;;
      6)
        local iv=""
        read -r -p "Intervalo (segundos): " iv </dev/tty || true
        [[ -n "${iv}" ]] && configure_update_env_file "${CRED}" NILOCARDMED_SAMPLING__INTERVAL_SECONDS "${iv}"
        ;;
      7) configure_print_summary "${CRED}" ;;
      8|*) return 0 ;;
      *) echo "Opción no válida." ;;
    esac
  done
}

main() {
  local mode="${1:---wizard}"
  case "${mode}" in
    -h|--help) usage; exit 0 ;;
    --menu) run_menu ;;
    --wizard)
      if [[ -f "${MARKER}" && -f "${CRED}" ]]; then
        read -r -p "Ya configurado. ¿Abrir menú de cambios? [S/n]: " reopen </dev/tty || reopen="S"
        if [[ "${reopen,,}" == "n" ]]; then
          configure_print_summary "${CRED}"
          exit 0
        fi
        run_menu
      else
        run_wizard
      fi
      ;;
    *)
      echo "Modo desconocido: ${mode}" >&2
      usage
      exit 1
      ;;
  esac
}

if [[ ! -r /dev/tty ]]; then
  echo "Se necesita TTY interactivo (/dev/tty). Ejecuta ./configure.sh desde SSH con terminal."
  exit 1
fi

main "${1:---wizard}"
