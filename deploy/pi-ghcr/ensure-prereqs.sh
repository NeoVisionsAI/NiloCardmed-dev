#!/usr/bin/env bash
# curl, git y ca-certificates antes de descargar scripts (go.sh / bootstrap).
set -euo pipefail

_apt() {
  if [[ "${EUID}" -eq 0 ]]; then
    apt-get "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo apt-get "$@"
  else
    echo "[ensure-prereqs] Se necesita sudo para apt-get" >&2
    return 1
  fi
}

need_install=false
for cmd in curl git; do
  command -v "${cmd}" >/dev/null 2>&1 || need_install=true
done

if ! ${need_install}; then
  echo "[ensure-prereqs] curl y git OK"
  return 0
fi

echo "[ensure-prereqs] Instalando paquetes base (apt update + curl, git, ca-certificates)…"
export DEBIAN_FRONTEND=noninteractive
_apt update -qq
_apt install -y -qq ca-certificates curl git

for cmd in curl git; do
  command -v "${cmd}" >/dev/null 2>&1 || {
    echo "[ensure-prereqs] Falta ${cmd} tras apt install" >&2
    exit 1
  }
done
echo "[ensure-prereqs] OK"