#!/usr/bin/env bash
# Docker + Compose en Raspberry Pi (root). Llamado desde install-host / go.sh.
set -euo pipefail

TARGET_USER="${NILO_DEPLOY_USER:-${SUDO_USER:-pi}}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "[ensure-docker] Ejecuta como root (install-host / go.sh lo hace con sudo)." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

if ! command -v curl >/dev/null 2>&1; then
  echo "[ensure-docker] Instalando curl…"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl
fi

docker_compose_ok() {
  command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1
}

if docker_compose_ok; then
  echo "[ensure-docker] Ya instalado: $(docker compose version 2>&1 | head -1)"
else
  echo "[ensure-docker] Docker/Compose no detectado — instalando vía get.docker.com…"
  curl -fsSL https://get.docker.com | sh
fi

if ! docker_compose_ok; then
  echo "[ensure-docker] ERROR: tras la instalación, 'docker compose' sigue sin funcionar." >&2
  exit 1
fi

if id "${TARGET_USER}" >/dev/null 2>&1; then
  if getent group docker >/dev/null 2>&1; then
    usermod -aG docker "${TARGET_USER}" 2>/dev/null || true
    echo "[ensure-docker] Usuario ${TARGET_USER} añadido al grupo docker (opcional si usas docker-cmd.sh)."
  fi
fi

if command -v systemctl >/dev/null 2>&1; then
  systemctl enable docker.service 2>/dev/null || true
  systemctl start docker.service 2>/dev/null || true
fi

echo "[ensure-docker] OK: $(docker compose version 2>&1 | head -1)"