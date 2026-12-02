#!/usr/bin/env bash
# docker compose con overlay dev si NILOCARDMED_LIVE_SRC está definido en credentials.env.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${DIR}"

# shellcheck disable=SC1091
set -a
[[ -f "${DIR}/credentials.env" ]] && source "${DIR}/credentials.env"
set +a

compose_files=(-f compose.yaml)
_use_live=false
if [[ -n "${NILOCARDMED_LIVE_SRC:-}" ]] && [[ -f "${NILOCARDMED_LIVE_SRC}/nilocardmed/main.py" ]]; then
  # Modo live solo con imagen local; con GHCR puro usa el paquete de la imagen (evita crash por mezcla).
  case "${NILOCARDMED_IMAGE:-}" in
    nilocardmed:local|"")
      _use_live=true
      ;;
    *)
      if [[ "${NILOCARDMED_LIVE_FORCE:-0}" == "1" ]]; then
        _use_live=true
      else
        echo "[compose] Imagen ${NILOCARDMED_IMAGE}: sin montar código live (usa ./update.sh fast tras build local)." >&2
      fi
      ;;
  esac
fi
if ${_use_live}; then
  compose_files+=(-f compose.dev.yaml)
fi
unset _use_live

exec "${DIR}/docker-cmd.sh" compose --env-file "${DIR}/credentials.env" "${compose_files[@]}" "$@"