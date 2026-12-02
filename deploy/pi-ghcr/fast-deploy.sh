#!/usr/bin/env bash
# Pi 4 (y otras): desplegar cambios de código en ~10 s — SIN docker build entre iteraciones.
#
#   Primera vez en la máquina: puede hacer pull GHCR o un build (varios min); luego siempre rápido.
#   Cada cambio:
#     git pull   (o rsync al clone en NILOCARDMED_LIVE_SRC)
#     ./fast-deploy.sh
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

while [[ $# -gt 0 ]]; do
  case "$1" in
    --src)
      USE_SRC="$(cd "$2" && pwd)"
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
  echo "Falta credentials.env — ejecuta sudo ./update.sh o ./configure.sh --wizard"
  exit 1
}

require_docker_access() {
  if docker info >/dev/null 2>&1; then
    return 0
  fi
  echo ""
  echo "[fast] Sin acceso a Docker (permission denied en /var/run/docker.sock)."
  echo "  sudo usermod -aG docker \"\${USER}\""
  echo "  Cerrar sesión SSH y volver a entrar (o: newgrp docker)"
  echo "  groups   # debe listar 'docker'"
  echo ""
  echo "  Comprueba también: sudo systemctl status docker"
  exit 1
}

resolve_src() {
  if [[ -n "${USE_SRC}" ]]; then
    echo "${USE_SRC}"
    return
  fi
  if [[ ! -d "${SRC_CACHE}/.git" ]]; then
    command -v git >/dev/null 2>&1 || {
      echo "Define --src o instala git y vuelve a ejecutar (clonará en ${SRC_CACHE})."
      exit 1
    }
    mkdir -p "$(dirname "${SRC_CACHE}")"
    echo "[fast] Clone ${REPO} (${BRANCH}) → ${SRC_CACHE}"
    git clone --depth 1 -b "${BRANCH}" "https://github.com/${REPO}.git" "${SRC_CACHE}"
  fi
  if ${DO_PULL}; then
    echo "[fast] git pull…"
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

needs_heavy_build() {
  local src="$1"
  local hash stamp prev
  hash="$(deps_fingerprint "${src}")"
  stamp="${BUILD_CACHE}/deps.sha256"
  prev=""
  [[ -f "${stamp}" ]] && prev="$(cat "${stamp}")"
  [[ "${hash}" != "${prev}" ]]
}

ensure_image() {
  local src="$1"
  if docker image inspect nilocardmed:local >/dev/null 2>&1; then
    return 0
  fi

  local ghcr_image
  ghcr_image="$(configure_read_env_value "${CRED}" "NILOCARDMED_IMAGE" 2>/dev/null || true)"
  if [[ -n "${ghcr_image}" && "${ghcr_image}" != "nilocardmed:local" ]]; then
    echo "[fast] Primera vez: descargando imagen ${ghcr_image} (más rápido que compilar)…"
    if docker pull "${ghcr_image}"; then
      docker tag "${ghcr_image}" nilocardmed:local
      return 0
    fi
    echo "[fast] Pull falló; construyendo en la Pi (solo una vez si deps no cambian después)…"
  else
    echo "[fast] Sin imagen local — build inicial (Pi 4: ~3–8 min; luego fast-deploy ~10 s)…"
  fi

  export DOCKER_BUILDKIT=1
  mkdir -p "${BUILD_CACHE}"
  local cache_args=()
  if [[ -d "${BUILD_CACHE}/v1" ]]; then
    cache_args+=(--cache-from "type=local,src=${BUILD_CACHE}/v1")
  fi
  docker build --progress=plain \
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

main() {
  require_docker_access
  local src t0
  src="$(resolve_src)"
  t0="$(date +%s)"

  if needs_heavy_build "${src}"; then
    if docker image inspect nilocardmed:local >/dev/null 2>&1; then
      echo ""
      echo "[fast] ⚠ Cambiaron requirements.txt, Dockerfile o deps BLE."
      echo "      Ejecuta UNA vez: ./update.sh build"
      echo "      Luego vuelve a ./fast-deploy.sh"
      exit 2
    fi
  fi

  ensure_image "${src}"

  configure_update_env_file "${CRED}" "NILOCARDMED_LIVE_SRC" "${src}"
  configure_update_env_file "${CRED}" "NILOCARDMED_IMAGE" "nilocardmed:local"
  configure_update_env_file "${CRED}" "SKIP_GHCR_PULL" "1"

  # shellcheck disable=SC1091
  set -a && source "${CRED}" && set +a
  mkdir -p "${HOST_DATA_DIR:-/var/lib/nilocardmed/data}" "${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"

  "${DIR}/compose.sh" up -d --remove-orphans
  if ! ${SKIP_RESTART}; then
    "${DIR}/compose.sh" restart nilocardmed 2>/dev/null || \
      "${DIR}/compose.sh" up -d --force-recreate
  fi

  local elapsed=$(( $(date +%s) - t0 ))
  echo ""
  echo "Listo en ~${elapsed}s — código vivo en ${src}/nilocardmed"
  echo "GUI: http://127.0.0.1:8080/  |  Siguiente cambio: git pull (o edita) + ./fast-deploy.sh"
}

main "$@"