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
  ready)
    "${DIR}/pi-ready.sh" all
    ;;
  go|start|boot)
    exec "${DIR}/go.sh" "${@:2}"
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
  fast|dev|sync)
    ensure_configured
    shift || true
    "${DIR}/fast-deploy.sh" --live "$@"
    ;;
  build-local|build)
    ensure_configured
    shift || true
    "${DIR}/build-on-pi.sh" "$@"
    "${DIR}/deploy.sh"
    ;;
  pull|pull-and-setup|from-github|refresh)
    REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
    BRANCH="${NILO_GHCR_BRANCH:-main}"
    RAW="https://raw.githubusercontent.com/${REPO}/${BRANCH}/deploy/pi-ghcr"
    tmp="${DIR}/pull-and-setup.sh.tmp.$$"
    if ! curl -fsSL "${RAW}/pull-and-setup.sh" -o "${tmp}"; then
      echo "No se pudo descargar pull-and-setup.sh (¿sin red o sin push a ${BRANCH}?)"
      echo "Manual: curl -fsSL \"${RAW}/pull-and-setup.sh\" -o pull-and-setup.sh && sudo ./pull-and-setup.sh"
      exit 1
    fi
    mv -f "${tmp}" "${DIR}/pull-and-setup.sh"
    chmod +x "${DIR}/pull-and-setup.sh"
    # Traer este update.sh (por si la Pi tenía una copia antigua sin 'pull')
    if curl -fsSL "${RAW}/update.sh" -o "${tmp}"; then
      mv -f "${tmp}" "${DIR}/update.sh"
      chmod +x "${DIR}/update.sh"
    fi
    if [[ "${EUID}" -ne 0 ]]; then
      exec sudo -E env NILO_DEPLOY_DIR="${DIR}" "${DIR}/pull-and-setup.sh"
    else
      env NILO_DEPLOY_DIR="${DIR}" "${DIR}/pull-and-setup.sh"
    fi
    ;;
  scripts|host)
    "${DIR}/bootstrap.sh"
    ensure_configured
    sudo env NILO_DEPLOY_DIR="${DIR}" "${DIR}/install-host.sh"
    ;;
  *)
    echo "Uso: ./update.sh [go|fast|pull|image|build-local|all|scripts|configure|wizard|ready|ble|web]"
    echo ""
    echo "  go           Pi nueva / todo en uno (mismo que ./go.sh)"
    echo "  fast|dev|sync  solo cambios de código (~10 s)"
    echo "  pull|refresh   bootstrap + install-host desde GitHub (un comando, con sudo si hace falta)"
    echo "  all        bootstrap + configure (1ª vez) + host + docker pull/up"
    echo "  image      pull GHCR + up (solo si hubo publish)"
    echo "  build-local  rebuild imagen (solo si cambian deps/Dockerfile) + up"
    echo "  ready|go   BLE listo + abrir GUI en el monitor (./pi-ready.sh)"
    echo "  ble        solo preparar Bluetooth"
    echo "  web        solo GUI (web --local en monitor: ./pi-ready.sh web --local)"
    echo "  scripts    bootstrap + host (AP, permisos WiFi)"
    echo "  configure  menú para cambiar .env"
    echo "  wizard     asistente completo de nuevo"
    exit 1
    ;;
esac
