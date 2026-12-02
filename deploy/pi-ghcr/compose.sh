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
if [[ -n "${NILOCARDMED_LIVE_SRC:-}" ]] && [[ -d "${NILOCARDMED_LIVE_SRC}/nilocardmed" ]]; then
  compose_files+=(-f compose.dev.yaml)
fi

exec "${DIR}/docker-cmd.sh" compose --env-file "${DIR}/credentials.env" "${compose_files[@]}" "$@"