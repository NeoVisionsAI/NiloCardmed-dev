#!/usr/bin/env bash
# Un comando: BLE listo para conectar + URLs / navegador para la GUI en el monitor.
#
#   ./pi-ready.sh              # ble + comprobar HTTP + abrir GUI si hay escritorio
#   ./pi-ready.sh ble          # solo Bluetooth (host + contenedor)
#   ./pi-ready.sh web          # solo HTTP (reinicia si hace falta) + abrir navegador
#   ./pi-ready.sh web --local  # en el monitor: escucha en 0.0.0.0 (127.0.0.1 usable)
#   ./pi-ready.sh status       # estado rápido
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
INSTALL_DIR="${NILOCARDMED_INSTALL_DIR:-/opt/nilocardmed-pi}"
RAW_REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
RAW_BRANCH="${NILO_GHCR_BRANCH:-main}"
RAW="https://raw.githubusercontent.com/${RAW_REPO}/${RAW_BRANCH}"

# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"

usage() {
  sed -n '2,12p' "$0"
}

need_config() {
  if [[ ! -f "${CRED}" ]]; then
    echo "Falta ${CRED} — ejecuta: sudo ./update.sh"
    exit 1
  fi
}

ensure_host_scripts() {
  if [[ ! -f "${INSTALL_DIR}/scripts/lib/common.sh" ]]; then
    sudo mkdir -p "${INSTALL_DIR}/scripts/lib"
    sudo curl -fsSL "${RAW}/scripts/lib/common.sh" -o "${INSTALL_DIR}/scripts/lib/common.sh"
    sudo chmod +x "${INSTALL_DIR}/scripts/lib/common.sh"
  fi
  if [[ ! -x "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" ]]; then
    sudo curl -fsSL "${RAW}/scripts/ensure-bluetooth-powered.sh" \
      -o "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
    sudo chmod +x "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
  fi
}

enable_bluetooth_flags() {
  configure_update_env_file "${CRED}" "NILOCARDMED_BLUETOOTH__ENABLED" "true"
  local deploy_file="${INSTALL_DIR}/deploy.env"
  sudo mkdir -p "${INSTALL_DIR}"
  if [[ ! -f "${deploy_file}" ]]; then
    sudo tee "${deploy_file}" >/dev/null <<'EOF'
ENABLE_WIFI=true
ENABLE_WIFI_AP=true
ENABLE_BLUETOOTH=true
BLUETOOTH_ENABLED=true
WIFI_AP_IP=192.192.192.192
WIFI_AP_INTERFACE=uap0
WIFI_STA_INTERFACE=wlan0
WIFI_AP_SSID_PREFIX=Nilocardmed-Config
EOF
  fi
  if [[ -w "${deploy_file}" ]]; then
    configure_update_env_file "${deploy_file}" "ENABLE_BLUETOOTH" "true"
    configure_update_env_file "${deploy_file}" "BLUETOOTH_ENABLED" "true"
  else
    sudo bash -c "
      # shellcheck source=configure-lib.sh
      source \"${DIR}/configure-lib.sh\"
      configure_update_env_file \"${deploy_file}\" \"ENABLE_BLUETOOTH\" \"true\"
      configure_update_env_file \"${deploy_file}\" \"BLUETOOTH_ENABLED\" \"true\"
    "
  fi
}

restart_app() {
  if [[ -x "${DIR}/deploy.sh" ]]; then
    bash "${DIR}/deploy.sh"
  elif systemctl is-enabled nilocardmed.service >/dev/null 2>&1; then
    sudo systemctl restart nilocardmed.service
  elif command -v docker >/dev/null 2>&1 && [[ -f "${DIR}/compose.yaml" ]]; then
    docker compose --env-file "${CRED}" up -d --remove-orphans
  fi
}

wait_http() {
  local port url
  port="$(configure_read_env_value "${CRED}" NILOCARDMED_HTTP__PORT || echo 8080)"
  for url in "http://127.0.0.1:${port}/api/status" \
    "http://192.192.192.192:${port}/api/status"; do
    if curl -fsS --max-time 3 "${url}" >/dev/null 2>&1; then
      echo "${url%/api/status}/"
      return 0
    fi
  done
  return 1
}

cmd_ble() {
  need_config
  ensure_host_scripts
  echo "[pi-ready] Activando Bluetooth en configuración y contenedor…"
  enable_bluetooth_flags
  sudo INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${CRED}" \
    bash "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" || true
  restart_app
  sleep 3
  local name pwd
  name="$(configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__DEVICE_NAME || echo NiloCardmed)"
  pwd="$(configure_read_env_value "${CRED}" NILOCARDMED_CONNECTION_PASSWORD || \
    configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__PASSWORD || echo '0000')"
  echo ""
  echo "════════ BLE listo para conectar ════════"
  echo "  Nombre visible (escaneo): ${name}"
  echo "  Contraseña auth (BLE/web): ${pwd}"
  echo "  GATT: servicio Nordic UART (ver docs BLE)"
  echo "  Host:   sudo bluetoothctl show"
  echo "  App:    docker logs nilocardmed 2>&1 | grep -i 'backend=bluez\\|GATT\\|mock' | tail -5"
  echo "══════════════════════════════════════════"
}

cmd_web() {
  local local_bind=false
  [[ "${2:-}" == "--local" ]] && local_bind=true
  need_config
  if [[ "${local_bind}" == true ]]; then
    echo "[pi-ready] Modo monitor: HTTP en todas las interfaces (127.0.0.1)"
    configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__BIND_AP_ONLY" "false"
    configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__HOST" "0.0.0.0"
    restart_app
    sleep 2
  fi
  local base port pwd
  port="$(configure_read_env_value "${CRED}" NILOCARDMED_HTTP__PORT || echo 8080)"
  if base="$(wait_http 2>/dev/null)"; then
    :
  else
    echo "[pi-ready] HTTP aún no responde; arrancando contenedor…"
    restart_app
    sleep 4
    base="$(wait_http)" || base="http://127.0.0.1:${port}/"
  fi
  pwd="$(configure_read_env_value "${CRED}" NILOCARDMED_CONNECTION_PASSWORD || \
    configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__PASSWORD || echo '0000')"
  echo ""
  echo "════════ GUI de configuración ════════"
  echo "  URL:        ${base}"
  echo "  Contraseña: ${pwd}"
  echo "  También:    http://192.192.192.192:${port}/ (si el AP está activo)"
  echo "═══════════════════════════════════════"
  if [[ -n "${DISPLAY:-}" ]] || [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    if command -v chromium-browser >/dev/null 2>&1; then
      chromium-browser "${base}" >/dev/null 2>&1 &
    elif command -v chromium >/dev/null 2>&1; then
      chromium "${base}" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
      xdg-open "${base}" >/dev/null 2>&1 &
    else
      echo "[pi-ready] Instala chromium-browser o abre la URL a mano en el navegador."
    fi
  else
    echo "[pi-ready] Sin DISPLAY — abre el navegador en la Pi y ve a la URL de arriba."
  fi
}

cmd_status() {
  need_config
  systemctl is-active nilocardmed.service 2>/dev/null || docker ps --filter name=nilocardmed --format '{{.Status}}' || true
  systemctl is-active nilocardmed-wifi-ap.service 2>/dev/null || true
  bluetoothctl show 2>/dev/null | grep -E 'Name|Alias|Powered|Discoverable' || true
  wait_http && echo "HTTP OK" || echo "HTTP no responde"
}

CMD="${1:-all}"
case "${CMD}" in
  -h|--help) usage; exit 0 ;;
  ble) cmd_ble ;;
  web) cmd_web "$@" ;;
  status) cmd_status ;;
  all)
    cmd_ble
    cmd_web "$2"
    ;;
  *)
    echo "Comando desconocido: ${CMD}"
    usage
    exit 1
    ;;
esac