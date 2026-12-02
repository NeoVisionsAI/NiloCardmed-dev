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
SCRIPTS=(wifi-host.sh wifi-ap-run.sh ensure-wifi-ap.sh ensure-wifi-nm-permissions.sh)

if [[ "${EUID}" -ne 0 ]]; then
  echo "Ejecuta: sudo ./install-host.sh"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq docker.io docker-compose-plugin curl hostapd dnsmasq udhcpd iw iproute2 network-manager v4l-utils || true

mkdir -p "${INSTALL_DIR}/scripts"
for s in "${SCRIPTS[@]}"; do
  curl -fsSL "${RAW}/scripts/${s}" -o "${INSTALL_DIR}/scripts/${s}"
  chmod +x "${INSTALL_DIR}/scripts/${s}"
done

# deploy.env mínimo para AP (+ contraseña desde credentials.env)
if [[ ! -f "${INSTALL_DIR}/deploy.env" ]]; then
  cat >"${INSTALL_DIR}/deploy.env" <<EOF
ENABLE_WIFI=true
ENABLE_WIFI_AP=true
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

# Enlace scripts para compose (./scripts)
mkdir -p "${DIR}/scripts"
for s in "${SCRIPTS[@]}"; do
  ln -sf "${INSTALL_DIR}/scripts/${s}" "${DIR}/scripts/${s}"
done

systemctl enable nilocardmed-wifi-ap.service 2>/dev/null || true
systemctl restart nilocardmed-wifi-ap.service 2>/dev/null || true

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
for _g in bluetooth video plugdev dialout docker; do
  getent group "${_g}" >/dev/null 2>&1 && usermod -aG "${_g}" "${PI_USER}" 2>/dev/null || true
done
curl -fsSL "${RAW}/scripts/ensure-bluetooth-powered.sh" -o "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
chmod +x "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh"
INSTALL_DIR="${INSTALL_DIR}" ENV_FILE="${CRED}" bash "${INSTALL_DIR}/scripts/ensure-bluetooth-powered.sh" || true

echo "Host Pi listo. AP GUI: http://192.192.192.192:8080/"
