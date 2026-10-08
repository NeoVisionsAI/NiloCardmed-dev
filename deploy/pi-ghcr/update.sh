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
    echo "Uso: ./update.sh [all|image|scripts|configure|wizard]"
    echo ""
    echo "  all        bootstrap + configure (1ª vez) + host + docker pull/up"
    echo "  image      solo contenedor (rápido tras push GHCR)"
    echo "  scripts    bootstrap + host (AP, permisos WiFi)"
    echo "  configure  menú para cambiar .env"
    echo "  wizard     asistente completo de nuevo"
    exit 1
    ;;
esac
