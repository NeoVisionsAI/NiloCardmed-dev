#!/usr/bin/env bash
# Un solo comando: servicio arriba + BLE listo para NiloNode + GUI web para el resto.
#
#   ./pi-ready.sh              # TODO listo (tras una vez: sudo ./update.sh)
#   ./pi-ready.sh ble|web|status
#   ./pi-ready.sh --no-browser   # no abrir Chromium en el monitor
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
DOCKER="${DIR}/docker-cmd.sh"
INSTALL_DIR="${NILOCARDMED_INSTALL_DIR:-/opt/nilocardmed-pi}"
RAW_REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
RAW_BRANCH="${NILO_GHCR_BRANCH:-main}"
RAW="https://raw.githubusercontent.com/${RAW_REPO}/${RAW_BRANCH}"

# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"

NO_BROWSER=false
for arg in "$@"; do
  [[ "${arg}" == "--no-browser" ]] && NO_BROWSER=true
done

usage() {
  cat <<'EOF'
Uso: ./pi-ready.sh [all|ble|web|status] [--no-browser]

  ./pi-ready.sh
      Deja NiloCardmed operativo: contenedor, HTTP (web), Bluetooth (GATT).
      Sin WiFi AP (modo BLE). Abre el navegador en el monitor si hay escritorio.
      El resto de la configuración (WiFi hospital, CardMed, muestreo…) solo en la web.

Requisito previo (una sola vez en Pi nueva): sudo ./update.sh
EOF
}

need_config() {
  if [[ ! -f "${CRED}" ]]; then
    echo "Falta configuración — ejecuta una vez: sudo ./update.sh"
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

_update_deploy_env() {
  local key="$1" val="$2"
  local deploy_file="${INSTALL_DIR}/deploy.env"
  if [[ -w "${deploy_file}" ]]; then
    configure_update_env_file "${deploy_file}" "${key}" "${val}"
  else
    local helper
    helper="$(mktemp)"
    cat >"${helper}" <<SCRIPT
#!/usr/bin/env bash
# shellcheck source=configure-lib.sh
source '${DIR}/configure-lib.sh'
configure_update_env_file '${deploy_file}' '${key}' '${val}'
SCRIPT
    chmod +x "${helper}"
    sudo bash "${helper}"
    rm -f "${helper}"
  fi
}

enable_runtime_flags() {
  configure_update_env_file "${CRED}" "NILOCARDMED_BLUETOOTH__ENABLED" "true"
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__ENABLED" "true"
  # Monitor / LAN: la web responde en 127.0.0.1 (no hace falta AP solo para configurar)
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__BIND_AP_ONLY" "false"
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__HOST" "0.0.0.0"
  configure_update_env_file "${CRED}" "NILOCARDMED_BLE_HOST_MINIMAL" "true"
  configure_apply_hospital_ble_profile "${CRED}"

  local deploy_file="${INSTALL_DIR}/deploy.env"
  sudo mkdir -p "${INSTALL_DIR}"
  if [[ ! -f "${deploy_file}" ]]; then
    sudo tee "${deploy_file}" >/dev/null <<'EOF'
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
  _update_deploy_env "ENABLE_WIFI_AP" "false"
  _update_deploy_env "ENABLE_BLUETOOTH" "true"
  _update_deploy_env "BLUETOOTH_ENABLED" "true"
}

start_host_services() {
  sudo systemctl start bluetooth.service 2>/dev/null || true
  sudo systemctl stop nilocardmed-wifi-ap.service 2>/dev/null || true
  sudo systemctl disable nilocardmed-wifi-ap.service 2>/dev/null || true
  if [[ -x "${INSTALL_DIR}/scripts/wifi-ap-run.sh" ]]; then
    sudo INSTALL_DIR="${INSTALL_DIR}" "${INSTALL_DIR}/scripts/wifi-ap-run.sh" stop 2>/dev/null || true
  fi
}

restart_app() {
  if [[ -x "${DIR}/deploy.sh" ]]; then
    bash "${DIR}/deploy.sh"
  elif systemctl is-enabled nilocardmed.service >/dev/null 2>&1; then
    sudo systemctl restart nilocardmed.service
  elif [[ -x "${DIR}/compose.sh" ]]; then
    "${DIR}/compose.sh" up -d --remove-orphans
  fi
}

wait_http() {
  local port url
  port="$(configure_read_env_value "${CRED}" NILOCARDMED_HTTP__PORT || echo 8080)"
  for url in "http://127.0.0.1:${port}/api/status" \
    "http://192.192.192.192:${port}/api/status"; do
    if curl -fsS --max-time 4 "${url}" >/dev/null 2>&1; then
      echo "${url%/api/status}/"
      return 0
    fi
  done
  return 1
}

read_login_password() {
  configure_read_env_value "${CRED}" NILOCARDMED_CONNECTION_PASSWORD || \
    configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__PASSWORD || echo "0000"
}

open_browser() {
  local url="$1"
  [[ "${NO_BROWSER}" == true ]] && return 0
  if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
    return 0
  fi
  if command -v chromium-browser >/dev/null 2>&1; then
    chromium-browser "${url}" >/dev/null 2>&1 &
  elif command -v chromium >/dev/null 2>&1; then
    chromium "${url}" >/dev/null 2>&1 &
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "${url}" >/dev/null 2>&1 &
  fi
}

cmd_ready() {
  need_config
  ensure_host_scripts
  echo "[pi-ready] Preparando NiloCardmed (BLE + web)…"
  enable_runtime_flags
  start_host_services
  if [[ -x "${DIR}/sync-runtime-config.sh" ]]; then
    bash "${DIR}/sync-runtime-config.sh" || true
  fi
  restart_app
  sleep 4
  sudo INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${CRED}" \
    bash "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" || true

  local port base name pwd i
  port="$(configure_read_env_value "${CRED}" NILOCARDMED_HTTP__PORT || echo 8080)"
  base=""
  local http_ok=false
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if base="$(wait_http 2>/dev/null)"; then
      http_ok=true
      break
    fi
    sleep 2
  done
  if [[ "${http_ok}" != true ]]; then
  echo ""
  echo "[pi-ready] AVISO: HTTP no responde en el puerto ${port} tras ~20s."
  echo "  Comprueba: ./status.sh  o  ./diagnose.sh"
  echo "  Forzar imagen nueva: sed -i '/^SKIP_GHCR_PULL=/d' credentials.env && ./fast-deploy.sh"
  base="http://127.0.0.1:${port}/"
  fi

  name="$(configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__DEVICE_NAME || echo NiloCardmed)"
  pwd="$(read_login_password)"
  local lan_ip
  lan_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "${lan_ip}" ]] && lan_ip="—"

  echo ""
  echo "════════════════ NiloCardmed listo ════════════════"
  if [[ "${http_ok}" == true ]]; then
    echo "  Estado:     contenedor + HTTP + Bluetooth activados"
  else
    echo "  Estado:     contenedor arriba pero HTTP SIN CONFIRMAR (revisa ./status.sh)"
  fi
  echo ""
  echo "  WEB (configura aquí WiFi, CardMed, cámara, etc.):"
  echo "    En la Pi:     http://127.0.0.1:${port}/"
  echo "    Desde otro PC: http://${lan_ip}:${port}/  (no uses 127.0.0.1 fuera de la Pi)"
  echo "    Contraseña: ${pwd}"
  echo ""
  echo "  BLE (NiloNode / emparejamiento sin AP hospital):"
  echo "    Nombre:     ${name}"
  echo "    Auth BLE:   misma contraseña que la web"
  echo ""
  echo "  Comprueba:      ./status.sh"
  echo "═════════════════════════════════════════════════"
  echo ""
  echo "A partir de aquí solo necesitas la web (o BLE desde NiloNode)."

  open_browser "${base}"
}

cmd_ble() {
  need_config
  ensure_host_scripts
  enable_runtime_flags
  if [[ -x "${DIR}/sync-runtime-config.sh" ]]; then
    bash "${DIR}/sync-runtime-config.sh" || true
  fi
  restart_app
  sleep 2
  sudo INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${CRED}" \
    bash "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" || true
  sleep 2
  local name pwd
  name="$(configure_read_env_value "${CRED}" NILOCARDMED_BLUETOOTH__DEVICE_NAME || echo NiloCardmed)"
  pwd="$(read_login_password)"
  echo "BLE listo — nombre: ${name}, contraseña: ${pwd}"
}

cmd_web() {
  need_config
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__ENABLED" "true"
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__BIND_AP_ONLY" "false"
  configure_update_env_file "${CRED}" "NILOCARDMED_HTTP__HOST" "0.0.0.0"
  restart_app
  sleep 3
  local base port pwd
  port="$(configure_read_env_value "${CRED}" NILOCARDMED_HTTP__PORT || echo 8080)"
  base="$(wait_http 2>/dev/null)" || base="http://127.0.0.1:${port}/"
  pwd="$(read_login_password)"
  echo "Web: ${base}  contraseña: ${pwd}"
  open_browser "${base}"
}

cmd_status() {
  need_config
  if [[ -x "${DOCKER}" ]]; then
    "${DOCKER}" ps --filter name=nilocardmed --format 'Contenedor: {{.Status}}' 2>/dev/null || true
  fi
  systemctl is-active nilocardmed.service 2>/dev/null && echo "systemd nilocardmed: active" || true
  systemctl is-active nilocardmed-wifi-ap.service 2>/dev/null && echo "AP WiFi: active" || true
  bluetoothctl show 2>/dev/null | grep -E 'Name|Alias|Powered|Discoverable' || true
  wait_http && echo "HTTP: OK" || echo "HTTP: no responde — ejecuta ./pi-ready.sh"
}

ARGS=()
for a in "$@"; do
  [[ "${a}" != "--no-browser" ]] && ARGS+=("${a}")
done
CMD="${ARGS[0]:-all}"

case "${CMD}" in
  -h|--help) usage; exit 0 ;;
  ble) cmd_ble ;;
  web) cmd_web ;;
  status) cmd_status ;;
  all|ready|"")
    cmd_ready
    ;;
  *)
    echo "Comando desconocido: ${CMD}"
    usage
    exit 1
    ;;
esac