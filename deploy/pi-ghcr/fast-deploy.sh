#!/usr/bin/env bash
# Despliegue del contenedor. Por defecto (go.sh): imagen GHCR, SIN montar código live.
#   ./fast-deploy.sh              # GHCR (recomendado Pi hospital)
#   ./fast-deploy.sh --live       # monta clone git (desarrollo)
#
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
# shellcheck source=configure-lib.sh
source "${DIR}/configure-lib.sh"
REPO="${NILO_GHCR_REPO:-NeoVisionsAI/NiloCardmed-dev}"
BRANCH="${NILO_GHCR_BRANCH:-main}"
SRC_CACHE="${NILOCARDMED_SRC_CACHE:-${HOME}/.cache/nilocardmed-src}"
BUILD_CACHE="${NILOCARDMED_DOCKER_CACHE:-${HOME}/.cache/nilocardmed-docker-build}"
DO_PULL=true
USE_SRC=""
SKIP_RESTART=false
MODE_GHCR=true

while [[ $# -gt 0 ]]; do
  case "$1" in
    --live|live)
      MODE_GHCR=false
      shift
      ;;
    --ghcr|ghcr)
      MODE_GHCR=true
      shift
      ;;
    --src)
      USE_SRC="$(cd "$2" && pwd)"
      MODE_GHCR=false
      shift 2
      ;;
    --no-pull)
      DO_PULL=false
      shift
      ;;
    --no-restart)
      SKIP_RESTART=true
      shift
      ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) shift ;;
  esac
done

[[ -f "${CRED}" ]] || {
  echo "Falta credentials.env — ejecuta ./configure.sh --wizard"
  exit 1
}

DOCKER="${DIR}/docker-cmd.sh"

resolve_src() {
  if [[ -n "${USE_SRC}" ]]; then
    echo "${USE_SRC}"
    return
  fi
  if [[ ! -d "${SRC_CACHE}/.git" ]]; then
    command -v git >/dev/null 2>&1 || {
      echo "Define --src o instala git (para --live)."
      exit 1
    }
    mkdir -p "$(dirname "${SRC_CACHE}")"
    echo "[fast] Clone ${REPO} (${BRANCH}) → ${SRC_CACHE}" >&2
    git clone --depth 1 -b "${BRANCH}" "https://github.com/${REPO}.git" "${SRC_CACHE}"
  fi
  if ${DO_PULL}; then
    echo "[fast] git pull…" >&2
    git -C "${SRC_CACHE}" pull --ff-only origin "${BRANCH}" 2>/dev/null || \
      git -C "${SRC_CACHE}" pull --ff-only 2>/dev/null || true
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

ensure_image_ghcr() {
  local ghcr_image
  ghcr_image="$(configure_read_env_value "${CRED}" "NILOCARDMED_IMAGE" 2>/dev/null || true)"
  [[ -n "${ghcr_image}" ]] || ghcr_image="ghcr.io/neovisionsai/nilocardmed:latest"
  if "${DOCKER}" image inspect "${ghcr_image}" >/dev/null 2>&1; then
    if ${DO_PULL}; then
      echo "[fast] Actualizando ${ghcr_image} desde registry…"
      "${DOCKER}" pull "${ghcr_image}"
    else
      echo "[fast] Imagen ${ghcr_image} ya local (--no-pull)."
    fi
    return 0
  fi
  echo "[fast] Descargando ${ghcr_image}…"
  "${DOCKER}" pull "${ghcr_image}"
}

ensure_image_local_build() {
  local src="$1"
  export DOCKER_BUILDKIT=1
  mkdir -p "${BUILD_CACHE}"
  local cache_args=()
  if [[ -d "${BUILD_CACHE}/v1" ]]; then
    cache_args+=(--cache-from "type=local,src=${BUILD_CACHE}/v1")
  fi
  echo "[fast] Build local (nativo)…"
  "${DOCKER}" build --progress=plain \
    -t nilocardmed:local \
    -f "${src}/Dockerfile" \
    "${cache_args[@]}" \
    --cache-to "type=local,dest=${BUILD_CACHE}/v1-new,mode=max" \
    "${src}"
  if [[ -d "${BUILD_CACHE}/v1-new" ]]; then
    rm -rf "${BUILD_CACHE}/v1"
    mv "${BUILD_CACHE}/v1-new" "${BUILD_CACHE}/v1"
  fi
  deps_fingerprint "${src}" >"${BUILD_CACHE}/deps.sha256"
}

verify_image_architecture() {
  local img="$1"
  local host img_arch
  host="$(uname -m 2>/dev/null || echo unknown)"
  img_arch="$("${DOCKER}" image inspect "${img}" --format '{{.Architecture}}' 2>/dev/null || echo unknown)"
  case "${host}" in
    aarch64)
      if [[ "${img_arch}" != "arm64" ]]; then
        echo "[fast] ERROR: imagen Docker es '${img_arch}' pero la Pi es aarch64 (necesitas arm64)." >&2
        echo "  Opciones:" >&2
        echo "    1) ./docker-cmd.sh rmi ${img} && ./fast-deploy.sh   (pull GHCR arm64)" >&2
        echo "    2) ./update.sh build-local   (build nativo en la Pi)" >&2
        return 1
      fi
      ;;
    armv7l)
      if [[ "${img_arch}" == "arm64" ]]; then
        echo "[fast] ERROR: imagen arm64 en Pi 32-bit (armv7l)." >&2
        return 1
      fi
      ;;
  esac
  echo "[fast] Imagen ${img_arch} compatible con host ${host}."
  return 0
}

deploy_ghcr() {
  ensure_image_ghcr
  configure_delete_env_file_key "${CRED}" "NILOCARDMED_LIVE_SRC"
  configure_update_env_file "${CRED}" "NILOCARDMED_LIVE_FORCE" "0"
  configure_delete_env_file_key "${CRED}" "SKIP_GHCR_PULL"
  local img
  img="$(configure_read_env_value "${CRED}" "NILOCARDMED_IMAGE" || echo ghcr.io/neovisionsai/nilocardmed:latest)"
  configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "${img}"
  verify_image_architecture "${img}"
}

deploy_live() {
  local src="$1"
  local stamp hash prev
  hash="$(deps_fingerprint "${src}")"
  stamp="${BUILD_CACHE}/deps.sha256"
  prev=""
  [[ -f "${stamp}" ]] && prev="$(cat "${stamp}")"
  if [[ "${hash}" != "${prev}" ]] && "${DOCKER}" image inspect nilocardmed:local >/dev/null 2>&1; then
    echo "[fast] Deps cambiaron — ejecuta: ./update.sh build"
    exit 2
  fi
  if ! "${DOCKER}" image inspect nilocardmed:local >/dev/null 2>&1; then
    local ghcr
    ghcr="$(configure_read_env_value "${CRED}" "NILOCARDMED_IMAGE" 2>/dev/null || true)"
    if [[ -n "${ghcr}" ]] && "${DOCKER}" pull "${ghcr}" 2>/dev/null; then
      "${DOCKER}" tag "${ghcr}" nilocardmed:local
    else
      ensure_image_local_build "${src}"
    fi
    deps_fingerprint "${src}" >"${BUILD_CACHE}/deps.sha256"
  fi
  configure_update_env_file "${CRED}" "NILOCARDMED_LIVE_SRC" "${src}"
  configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "nilocardmed:local"
  configure_update_env_file "${CRED}" "NILOCARDMED_LIVE_FORCE" "1"
  configure_update_env_file "${CRED}" "SKIP_GHCR_PULL" "1"
}

main() {
  local src="" t0
  t0="$(date +%s)"

  if ${MODE_GHCR}; then
    echo "[fast] Modo GHCR (imagen registry, sin código montado)."
    deploy_ghcr
  else
    src="$(resolve_src)"
    echo "[fast] Modo live (código en ${src}/nilocardmed)."
    deploy_live "${src}"
  fi

  # shellcheck disable=SC1091
  set -a && source "${CRED}" && set +a
  configure_ensure_host_data_dirs \
    "${HOST_DATA_DIR:-/var/lib/nilocardmed/data}" \
    "${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"

  wh="${DIR}/scripts/wifi-host.sh"
  if [[ -d "${wh}" ]]; then
    echo "[fast] ERROR: ${wh} es un directorio (bind roto). Elimínalo y ejecuta: sudo ./install-host.sh" >&2
    exit 1
  fi
  if [[ ! -f "${wh}" ]]; then
    echo "[fast] AVISO: falta ${wh} — sudo ./install-host.sh (el contenedor puede fallar sin este script)." >&2
  fi
  if grep -qE '^NILOCARDMED_LIVE_SRC=' "${CRED}" 2>/dev/null && [[ "${NILOCARDMED_IMAGE:-}" == ghcr.io/* ]]; then
    echo "[fast] AVISO: NILOCARDMED_LIVE_SRC activo con imagen GHCR — quitando montaje live." >&2
    configure_delete_env_file_key "${CRED}" "NILOCARDMED_LIVE_SRC"
    configure_update_env_file "${CRED}" "NILOCARDMED_LIVE_FORCE" "0"
    set -a && source "${CRED}" && set +a
  fi

  echo "[fast] Arrancando contenedor…"
  "${DIR}/compose.sh" up -d --remove-orphans --force-recreate
  if ! ${SKIP_RESTART}; then
    "${DIR}/compose.sh" restart nilocardmed 2>/dev/null || true
  fi

  sleep 3
  if "${DOCKER}" ps --filter name=nilocardmed --format '{{.Status}}' 2>/dev/null | grep -qiE 'restart'; then
    echo "[fast] AVISO: el contenedor reinicia — logs:"
    "${DOCKER}" logs nilocardmed --tail 40 2>/dev/null || true
    exit 1
  fi

  local elapsed=$(( $(date +%s) - t0 ))
  echo ""
  echo "Listo en ~${elapsed}s."
  echo "  Web: http://127.0.0.1:8080/"
  echo "  Desarrollo live: ./fast-deploy.sh --live"
}

main "$@"