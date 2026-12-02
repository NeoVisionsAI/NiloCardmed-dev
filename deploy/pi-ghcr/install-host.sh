#!/usr/bin/env bash
# Host Raspberry Pi: paquetes AP+STA, scripts WiFi, systemd, permisos NM.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
if [[ -f "${CRED}" ]]; then
  # shellcheck disable=SC1091
  set -a && source "${CRED}" && set +a
fi
REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
RAW="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
INSTALL_DIR="${NILOCARDMED_INSTALL_DIR:-/opt/nilocardmed-pi}"
SCRIPTS=(
  wifi-host.sh
  wifi-ap-run.sh
  wifi-ap-hostapd-action.sh
  ensure-wifi-ap.sh
  ensure-wifi-nm-permissions.sh
)

if [[ "${EUID}" -ne 0 ]]; then
  echo "Ejecuta: sudo ./install-host.sh"
  exit 1
fi

export NILO_DEPLOY_USER="${SUDO_USER:-pi}"
if [[ -x "${DIR}/ensure-docker.sh" ]]; then
  bash "${DIR}/ensure-docker.sh"
else
  echo "[install-host] AVISO: falta ensure-docker.sh — ./bootstrap.sh" >&2
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
# Paquete a paquete: evita abortar todo el update si falta uno (p. ej. udhcpd en Pi OS reciente).
HOST_PACKAGES=(
  hostapd
  dnsmasq
  iw
  iproute2
  network-manager
  v4l-utils
  bluez
  dbus
)
for pkg in "${HOST_PACKAGES[@]}"; do
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkg}" 2>/dev/null; then
    echo "[nilocardmed][AVISO] Paquete no instalado (opcional o nombre distinto): ${pkg}"
  fi
done
# udhcpd: opcional (dnsmasq suele bastar para el AP)
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq udhcpd 2>/dev/null || true

mkdir -p "${INSTALL_DIR}/scripts/lib"
SCRIPT_LIBS=(common.sh)
for lib in "${SCRIPT_LIBS[@]}"; do
  curl -fsSL "${RAW}/scripts/lib/${lib}" -o "${INSTALL_DIR}/scripts/lib/${lib}"
done
chmod +x "${INSTALL_DIR}/scripts/lib/"*.sh 2>/dev/null || true

mkdir -p "${INSTALL_DIR}/scripts"
for s in "${SCRIPTS[@]}"; do
  curl -fsSL "${RAW}/scripts/${s}" -o "${INSTALL_DIR}/scripts/${s}"
  chmod +x "${INSTALL_DIR}/scripts/${s}"
done

# deploy.env — modo hospital: BLE + STA (sin AP de aprovisionamiento)
if [[ ! -f "${INSTALL_DIR}/deploy.env" ]]; then
  cat >"${INSTALL_DIR}/deploy.env" <<EOF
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
if [[ -f "${DIR}/configure-lib.sh" ]]; then
  # shellcheck source=configure-lib.sh
  source "${DIR}/configure-lib.sh"
  configure_sync_host_deploy_env "${CRED}" "${INSTALL_DIR}"
fi

INSTALL_DIR="${INSTALL_DIR}" bash "${INSTALL_DIR}/scripts/ensure-wifi-nm-permissions.sh"
INSTALL_DIR="${INSTALL_DIR}" bash "${INSTALL_DIR}/scripts/ensure-wifi-ap.sh"

# Enlaces para compose (./scripts) desde el directorio de despliegue
mkdir -p "${DIR}/scripts/lib"
for s in "${SCRIPTS[@]}"; do
  ln -sf "${INSTALL_DIR}/scripts/${s}" "${DIR}/scripts/${s}"
done
for lib in "${SCRIPT_LIBS[@]}"; do
  ln -sf "${INSTALL_DIR}/scripts/lib/${lib}" "${DIR}/scripts/lib/${lib}"
done

# shellcheck disable=SC1091
if [[ -f "${INSTALL_DIR}/deploy.env" ]]; then
  set -a && source "${INSTALL_DIR}/deploy.env" && set +a
fi
_ap="$(echo "${ENABLE_WIFI_AP:-false}" | tr '[:upper:]' '[:lower:]')"
if [[ "${_ap}" == "true" || "${_ap}" == "1" || "${_ap}" == "yes" ]]; then
  systemctl enable nilocardmed-wifi-ap.service 2>/dev/null || true
  systemctl restart nilocardmed-wifi-ap.service 2>/dev/null || true
else
  systemctl disable nilocardmed-wifi-ap.service 2>/dev/null || true
  systemctl stop nilocardmed-wifi-ap.service 2>/dev/null || true
  INSTALL_DIR="${INSTALL_DIR}" bash "${INSTALL_DIR}/scripts/wifi-ap-run.sh" stop 2>/dev/null || true
  echo "[install-host] WiFi AP desactivado (aprovisionamiento por Bluetooth)."
fi
unset _ap

# Servicio principal: arranque al boot y reinicio si falla el compose up
DEPLOY_USER="${SUDO_USER:-pi}"
SERVICE_TEMPLATE="${DIR}/nilocardmed.service.in"
SERVICE_PATH="/etc/systemd/system/nilocardmed.service"
if [[ -f "${SERVICE_TEMPLATE}" ]]; then
  sed -e "s|@DEPLOY_DIR@|${DIR}|g" -e "s|@DEPLOY_USER@|${DEPLOY_USER}|g" \
    "${SERVICE_TEMPLATE}" >"${SERVICE_PATH}"
  systemctl daemon-reload
  systemctl enable nilocardmed.service
  echo "Systemd: nilocardmed.service habilitado (WorkingDirectory=${DIR}, User=${DEPLOY_USER})"
else
  echo "AVISO: falta nilocardmed.service.in — ./bootstrap.sh y vuelve a ejecutar install-host"
fi

PI_USER="${SUDO_USER:-pi}"
for _g in bluetooth video plugdev dialout; do
  getent group "${_g}" >/dev/null 2>&1 && usermod -aG "${_g}" "${PI_USER}" 2>/dev/null || true
done

# Docker sin usermod -aG: los scripts usan docker-cmd.sh → sudo NOPASSWD
if command -v docker >/dev/null 2>&1; then
  _dkr="$(command -v docker)"
  _sud="/etc/sudoers.d/nilocardmed-docker"
  cat >"${_sud}" <<EOF
# NiloCardmed — ${PI_USER} ejecuta Docker sin grupo docker (compose.sh, fast-deploy)
${PI_USER} ALL=(ALL) NOPASSWD: ${_dkr}
Defaults:${PI_USER} !requiretty
Defaults env_keep += "HOME"
EOF
  chmod 0440 "${_sud}"
  if ! visudo -cf "${_sud}"; then
    echo "[install-host] AVISO: sudoers docker no válido — revisa ${_sud}" >&2
    rm -f "${_sud}"
  else
    echo "[install-host] Docker vía sudo para ${PI_USER} (sin usermod docker)."
  fi
  unset _dkr _sud
fi
curl -fsSL "${RAW}/scripts/ensure-bluetooth-powered.sh" -o "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
chmod +x "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${CRED}" bash "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" || true

_data_base="/var/lib/nilocardmed"
mkdir -p "${_data_base}/data" "${_data_base}/logs"
chown -R 1000:1000 "${_data_base}/data" "${_data_base}/logs" 2>/dev/null || \
  chown -R "${PI_USER}:${PI_USER}" "${_data_base}/data" "${_data_base}/logs" 2>/dev/null || true
chown -R "${PI_USER}:${PI_USER}" "${INSTALL_DIR}" 2>/dev/null || true
unset _data_base

echo "Host Pi listo. Web local: http://127.0.0.1:8080/  |  BLE (NiloNode)."
