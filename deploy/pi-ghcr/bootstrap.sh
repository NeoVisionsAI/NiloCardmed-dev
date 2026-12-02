#!/usr/bin/env bash
# Descarga el bundle deploy/pi-ghcr desde GitHub (sin clonar el repo completo).
set -euo pipefail

REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/deploy/pi-ghcr"
DIR="${NILO_DEPLOY_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)}"

FILES=(
  compose.yaml
  compose.dev.yaml
  compose.sh
  docker-cmd.sh
  ensure-docker.sh
  ensure-prereqs.sh
  fast-deploy.sh
  credentials.env.example
  configure-lib.sh
  configure.sh
  deploy.sh
  update.sh
  sync.sh
  install-host.sh
  nilocardmed.service.in
  pi-ready.sh
  build-on-pi.sh
  pull-and-setup.sh
  go.sh
  status.sh
  sync-runtime-config.sh
  diagnose.sh
  README.md
)

mkdir -p "${DIR}"

fetch_file() {
  local name="$1"
  local dest="${DIR}/${name}"
  local tmp="${dest}.tmp.$$"
  if ! curl -fsSL "${BASE}/${name}" -o "${tmp}"; then
    echo "[bootstrap] ERROR: no se pudo descargar ${name} desde ${BASE}/${name}" >&2
    rm -f "${tmp}"
    return 1
  fi
  # configure-lib.sh solo se hace source; historicamente no llevaba shebang
  if [[ "${name}" == *.sh ]] && [[ "${name}" != "configure-lib.sh" ]] \
    && ! head -1 "${tmp}" | grep -q '^#!/'; then
    echo "[bootstrap] ERROR: ${name} no parece un script shell (¿404 HTML?)" >&2
    head -3 "${tmp}" >&2 || true
    rm -f "${tmp}"
    return 1
  fi
  mv -f "${tmp}" "${dest}"
}

for f in "${FILES[@]}"; do
  fetch_file "${f}"
done

# Actualizar bootstrap al final (evita romper el script en ejecución)
fetch_file "bootstrap.sh"

chmod +x "${DIR}"/*.sh 2>/dev/null || true

failed=0
for sh in "${DIR}"/*.sh; do
  [[ -f "${sh}" ]] || continue
  if ! bash -n "${sh}"; then
    echo "[bootstrap] ERROR de sintaxis en: ${sh}" >&2
    failed=1
  fi
done

if [[ "${failed}" -ne 0 ]]; then
  echo "[bootstrap] Corrige la red o copia el bundle desde el PC: scp -r deploy/pi-ghcr pi@<IP>:~/nilocardmed-pi/" >&2
  exit 1
fi

echo "Bootstrap OK en ${DIR}"