#!/usr/bin/env bash
# docker / docker compose sin pertenecer al grupo docker (sudo NOPASSWD vía install-host).
set -euo pipefail

docker_bin="$(command -v docker 2>/dev/null || true)"
if [[ -z "${docker_bin}" ]]; then
  echo "[docker-cmd] No está instalado docker — ejecuta: sudo ./install-host.sh" >&2
  exit 1
fi

if "${docker_bin}" info >/dev/null 2>&1; then
  exec "${docker_bin}" "$@"
fi

if sudo -n "${docker_bin}" info >/dev/null 2>&1; then
  exec sudo -n -E env HOME="${HOME}" "${docker_bin}" "$@"
fi

if sudo "${docker_bin}" info >/dev/null 2>&1; then
  exec sudo -E env HOME="${HOME}" "${docker_bin}" "$@"
fi

echo "[docker-cmd] Sin acceso a Docker. Ejecuta: sudo ./install-host.sh" >&2
exit 1