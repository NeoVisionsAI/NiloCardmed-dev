#!/usr/bin/env bash
# Comando único en la Pi: bootstrap → configuración → host → imagen GHCR.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="${1:-all}"

ensure_configured() {
  if [[ ! -f "${DIR}/credentials.env" ]] || [[ ! -f "${DIR}/.nilocardmed-configured" ]]; then
    echo ""
    echo "[nilocardmed] Primera configuración — asistente interactivo"
    echo ""
    "${DIR}/configure.sh" --wizard
  fi
}

case "${MODE}" in
  all)
    "${DIR}/bootstrap.sh"
    ensure_configured
    sudo "${DIR}/install-host.sh"
    "${DIR}/deploy.sh"
    ;;
  configure|config)
    "${DIR}/configure.sh" --menu
    ;;
  wizard)
    "${DIR}/configure.sh" --wizard
    ;;
  ready|go)
    "${DIR}/pi-ready.sh" all
    ;;
  ble)
    "${DIR}/pi-ready.sh" ble
    ;;
  web)
    shift
    "${DIR}/pi-ready.sh" web "$@"
    ;;
  image)
    ensure_configured
    "${DIR}/deploy.sh"
    ;;
  scripts)
    "${DIR}/bootstrap.sh"
    ensure_configured
    sudo "${DIR}/install-host.sh"
    ;;
  *)
    echo "Uso: ./update.sh [all|image|scripts|configure|wizard|ready|ble|web]"
    echo ""
    echo "  all        bootstrap + configure (1ª vez) + host + docker pull/up"
    echo "  image      solo contenedor (rápido tras push GHCR)"
    echo "  ready|go   BLE listo + abrir GUI en el monitor (./pi-ready.sh)"
    echo "  ble        solo preparar Bluetooth"
    echo "  web        solo GUI (web --local en monitor: ./pi-ready.sh web --local)"
    echo "  scripts    bootstrap + host (AP, permisos WiFi)"
    echo "  configure  menú para cambiar .env"
    echo "  wizard     asistente completo de nuevo"
    exit 1
    ;;
esac
