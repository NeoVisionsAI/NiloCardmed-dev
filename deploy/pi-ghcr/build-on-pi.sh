#!/usr/bin/env bash
# Build nativo en la Raspberry (ARM real).
#
# Tiempos orientativos en Pi Zero 2 W:
#   Primera vez / sin caché:     8–15 min (apt + compilar dbus/PyGObject/Pillow)
#   Solo cambió nilocardmed/:   ~1–3 min (capa final)
#   Modo --live (tras 1 build): segundos (restart contenedor, sin build)
#
# Uso:
#   ./build-on-pi.sh
#   ./build-on-pi.sh --src ~/src/NiloCardmed-dev
#   ./build-on-pi.sh --live          # monta código; ideal iterar Python
#   ./pi-ready.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
SRC_CACHE="${NILOCARDMED_SRC_CACHE:-${HOME}/.cache/nilocardmed-src}"
BUILD_CACHE="${NILOCARDMED_DOCKER_CACHE:-${HOME}/.cache/nilocardmed-docker-build}"
USE_SRC=""
MODE="build"
SHOW_PROGRESS="--progress=plain"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --src)
      USE_SRC="$(cd "$2" && pwd)"
      shift 2
      ;;
    --live)
      MODE="live"
      shift
      ;;
    --quiet|-q)
      SHOW_PROGRESS=""
      shift
      ;;
    -h|--help)
      sed -n '2,14p' "$0"
      exit 0
      ;;
    *) shift ;;
  esac
done

# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"

if ! command -v docker >/dev/null 2>&1; then
  echo "Instala Docker en la Pi primero (sudo ./update.sh)."
  exit 1
fi

resolve_src() {
  if [[ -n "${USE_SRC}" ]]; then
    echo "${USE_SRC}"
    return
  fi
  if [[ ! -d "${SRC_CACHE}/.git" ]]; then
    command -v git >/dev/null 2>&1 || {
      echo "Instala git: sudo apt install -y git"
      exit 1
    }
    mkdir -p "$(dirname "${SRC_CACHE}")"
    echo "[build-on-pi] Clone superficial ${REPO} (${BRANCH})…"
    git clone --depth 1 -b "${BRANCH}" \
      "https://github.com/${REPO}.git" "${SRC_CACHE}"
  else
    echo "[build-on-pi] git pull en ${SRC_CACHE}…"
    git -C "${SRC_CACHE}" pull --ff-only origin "${BRANCH}" || true
  fi
  echo "${SRC_CACHE}"
}

deps_fingerprint() {
  local src="$1"
  local f
  for f in \
    "${src}/pyproject.toml" \
    "${src}/requirements.txt" \
    "${src}/docker/install-ble-deps.sh" \
    "${src}/Dockerfile"
  do
    [[ -f "$f" ]] && cat "$f"
  done | sha256sum | awk '{print $1}'
}

docker_build_cached() {
  local src="$1"
  export DOCKER_BUILDKIT=1
  mkdir -p "${BUILD_CACHE}"
  local cache_args=()
  if [[ -d "${BUILD_CACHE}/v1" ]]; then
    cache_args+=(--cache-from "type=local,src=${BUILD_CACHE}/v1")
  fi
  local hash
  hash="$(deps_fingerprint "${src}")"
  local stamp="${BUILD_CACHE}/deps.sha256"
  local prev=""
  [[ -f "${stamp}" ]] && prev="$(cat "${stamp}")"
  if [[ "${hash}" != "${prev}" ]]; then
    echo "[build-on-pi] Deps/Dockerfile cambiaron → build completo (8–15 min en Zero 2 W es normal)."
  else
    echo "[build-on-pi] Deps sin cambios → solo capa app si cambió nilocardmed/ (~1–3 min)."
  fi

  echo "[build-on-pi] docker build (nativo ARM)…"
  # Una sola build multi-stage: python-deps queda en caché si solo cambió nilocardmed/
  # shellcheck disable=SC2086
  docker build ${SHOW_PROGRESS} \
    -t nilocardmed:local \
    -f "${src}/Dockerfile" \
    "${cache_args[@]}" \
    --cache-to "type=local,dest=${BUILD_CACHE}/v1-new,mode=max" \
    "${src}"

  if [[ -d "${BUILD_CACHE}/v1-new" ]]; then
    rm -rf "${BUILD_CACHE}/v1"
    mv "${BUILD_CACHE}/v1-new" "${BUILD_CACHE}/v1"
  fi
  echo "${hash}" >"${stamp}"
}

deploy_live() {
  local src="$1"
  [[ -f "${CRED}" ]] || { echo "Falta ${CRED} — ejecuta sudo ./update.sh"; exit 1; }
  if ! docker image inspect nilocardmed:local >/dev/null 2>&1; then
    echo "[build-on-pi] No hay nilocardmed:local — haciendo build mínimo primero…"
    docker_build_cached "${src}"
  fi
  configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "nilocardmed:local"
  export NILOCARDMED_LIVE_SRC="${src}"
  cd "${DIR}"
  docker compose --env-file credentials.env -f compose.yaml -f compose.dev.yaml up -d --force-recreate
  echo ""
  echo "Modo live: ${src}/nilocardmed → /app/nilocardmed"
  echo "Tras editar código: docker compose --env-file credentials.env restart nilocardmed"
}

SRC="$(resolve_src)"
if [[ ! -f "${SRC}/Dockerfile" ]]; then
  echo "No hay Dockerfile en ${SRC}"
  exit 1
fi

if [[ "${MODE}" == "live" ]]; then
  deploy_live "${SRC}"
  exit 0
fi

docker_build_cached "${SRC}"

[[ -f "${CRED}" ]] || { echo "Falta ${CRED} — ejecuta sudo ./update.sh"; exit 1; }
configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "nilocardmed:local"

echo ""
echo "Imagen local: nilocardmed:local (actualizado credentials.env)"
echo "Arranque: ./deploy.sh   o   ./pi-ready.sh"
echo "Iterar sin rebuild: ./build-on-pi.sh --live"