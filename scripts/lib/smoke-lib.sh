#!/usr/bin/env bash
# Funciones compartidas: arranque rápido + comprobaciones (local / Pi).
# shellcheck disable=SC2034

smoke_REPO_ROOT="${smoke_REPO_ROOT:-}"
smoke_PROFILE="${smoke_PROFILE:-local}"
smoke_HTTP_HOST="${smoke_HTTP_HOST:-127.0.0.1}"
smoke_HTTP_PORT="${smoke_HTTP_PORT:-8080}"
smoke_PID_FILE="${smoke_PID_FILE:-}"
smoke_LOG_FILE="${smoke_LOG_FILE:-}"
smoke_PYTHON="${smoke_PYTHON:-}"
smoke_PASSWORD="${smoke_PASSWORD:-changeme}"
smoke_DEPLOY_DIR="${smoke_DEPLOY_DIR:-}"

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

smoke_init_paths() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}")" && pwd)"
  if [[ -z "${smoke_REPO_ROOT}" ]]; then
    smoke_REPO_ROOT="$(cd "${script_dir}/../.." && pwd)"
  fi
  smoke_PID_FILE="${smoke_PID_FILE:-${smoke_REPO_ROOT}/data/nilo-smoke.pid}"
  smoke_LOG_FILE="${smoke_LOG_FILE:-${smoke_REPO_ROOT}/data/nilo-smoke.log}"
  smoke_DEPLOY_DIR="${smoke_DEPLOY_DIR:-${smoke_REPO_ROOT}/deploy/pi-ghcr}"
}

smoke_base_url() {
  echo "http://${smoke_HTTP_HOST}:${smoke_HTTP_PORT}"
}

smoke_load_env_file() {
  local env_file="$1"
  [[ -f "${env_file}" ]] || return 0
  # shellcheck disable=SC1090
  set -a && source "${env_file}" && set +a
  if [[ -n "${NILOCARDMED_CONNECTION_PASSWORD:-}" ]]; then
    smoke_PASSWORD="${NILOCARDMED_CONNECTION_PASSWORD}"
  fi
  smoke_HTTP_PORT="${NILOCARDMED_HTTP__PORT:-${smoke_HTTP_PORT}}"
  if [[ -n "${NILOCARDMED_HTTP__HOST:-}" && "${NILOCARDMED_HTTP__HOST}" != "0.0.0.0" ]]; then
    smoke_HTTP_HOST="${NILOCARDMED_HTTP__HOST}"
  fi
}

smoke_ensure_local_config() {
  local config="${smoke_REPO_ROOT}/data/config.json"
  mkdir -p "${smoke_REPO_ROOT}/data"
  if [[ ! -f "${config}" ]]; then
    log_info "Sin data/config.json — se creará al primer arranque."
    return 0
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    return 0
  fi
  python3 - "${config}" <<'PY'
import json, sys
path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
http = data.setdefault("http", {})
if http.get("bind_ap_only") is True and http.get("ap_ip") == "192.192.192.192":
    http["bind_ap_only"] = False
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print("http.bind_ap_only=false para desarrollo en PC")
PY
}

smoke_free_port() {
  local port="${1:-8080}"
  local pids
  pids="$(ss -tlnp 2>/dev/null | awk -v p=":${port}" '$4 ~ p {gsub(/.*pid=/, "", $6); gsub(/,.*/, "", $6); print $6}' | sort -u)" || true
  if [[ -z "${pids}" ]]; then
    return 0
  fi
  log_warn "Puerto ${port} en uso (PID: ${pids}). Deteniendo procesos anteriores…"
  # shellcheck disable=SC2086
  kill -TERM ${pids} 2>/dev/null || true
  sleep 1
  # shellcheck disable=SC2086
  kill -KILL ${pids} 2>/dev/null || true
}

smoke_resolve_python() {
  if [[ -n "${smoke_PYTHON}" && -x "${smoke_PYTHON}" ]]; then
    return 0
  fi
  local venv_py="${smoke_REPO_ROOT}/.venv/bin/python"
  if [[ -x "${venv_py}" ]]; then
    smoke_PYTHON="${venv_py}"
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    smoke_PYTHON="$(command -v python3)"
    return 0
  fi
  log_error "No se encontró python3 ni .venv"
  return 1
}

smoke_ensure_venv() {
  local venv_py="${smoke_REPO_ROOT}/.venv/bin/python"
  if [[ -x "${venv_py}" ]]; then
    return 0
  fi
  if [[ ! -f "${smoke_REPO_ROOT}/pyproject.toml" ]]; then
    log_error "No es el directorio raíz del proyecto."
    return 1
  fi
  local base_py="${SMOKE_PYTHON_BASE:-/usr/bin/python3}"
  if [[ -x "${base_py}" ]]; then
    log_info "Creando venv con ${base_py} (system-site-packages para dbus del sistema)…"
    "${base_py}" -m venv --system-site-packages "${smoke_REPO_ROOT}/.venv"
  else
    log_info "Creando venv e instalando editable…"
    python3 -m venv "${smoke_REPO_ROOT}/.venv"
  fi
  # shellcheck disable=SC1091
  "${smoke_REPO_ROOT}/.venv/bin/pip" install -q -e "${smoke_REPO_ROOT}[dev]"
  smoke_ensure_ble_python
  smoke_PYTHON="${venv_py}"
}

smoke_ensure_ble_python() {
  smoke_resolve_python || return 0
  if "${smoke_PYTHON}" -c "import dbus, bluezero" 2>/dev/null; then
    return 0
  fi
  if [[ ! -x "${smoke_REPO_ROOT}/.venv/bin/pip" ]]; then
    log_warn "Sin venv: BLE GATT usará mock. Crea .venv con nilo-launch.sh up"
    return 0
  fi
  if ! "${smoke_PYTHON}" -c "import dbus" 2>/dev/null; then
    if grep -q 'miniconda\|conda' "${smoke_REPO_ROOT}/.venv/pyvenv.cfg" 2>/dev/null; then
      log_warn "El .venv usa Python Conda: dbus (Debian) no está disponible → GATT en mock."
      log_warn "Recrea: ./scripts/nilo-launch.sh down && rm -rf .venv && ./scripts/nilo-launch.sh up"
      return 0
    fi
    log_warn "Falta python3-dbus del sistema. sudo apt install python3-dbus python3-gi"
    log_warn "Recrea el venv con: /usr/bin/python3 -m venv --system-site-packages .venv"
    return 0
  fi
  log_info "Instalando bluezero en el venv…"
  if ! "${smoke_REPO_ROOT}/.venv/bin/pip" install -q bluezero; then
    log_warn "No se pudo instalar bluezero; BLE quedará en mock"
    return 0
  fi
  if ! "${smoke_PYTHON}" -c "import dbus, bluezero" 2>/dev/null; then
    log_warn "Reinicia el servicio (nilo-launch.sh down && up) para activar GATT bluez"
  fi
}

smoke_read_pid() {
  [[ -f "${smoke_PID_FILE}" ]] || return 1
  tr -d '[:space:]' <"${smoke_PID_FILE}"
}

smoke_stop_local() {
  local pid
  pid="$(smoke_read_pid 2>/dev/null)" || true
  if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
    log_info "Deteniendo PID ${pid}…"
    kill -TERM "${pid}" 2>/dev/null || true
    sleep 2
    kill -KILL "${pid}" 2>/dev/null || true
  fi
  pkill -f 'python.*nilocardmed\.main run' 2>/dev/null || true
  rm -f "${smoke_PID_FILE}"
  smoke_free_port "${smoke_HTTP_PORT}" || true
}

smoke_wait_http() {
  local url attempts=30
  url="$(smoke_base_url)/api/status"
  while (( attempts > 0 )); do
    if curl -sf --max-time 2 "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
    attempts=$((attempts - 1))
  done
  log_error "HTTP no respondió a tiempo: ${url}"
  return 1
}

smoke_start_local() {
  smoke_resolve_python || smoke_ensure_venv || return 1
  smoke_stop_local
  mkdir -p "$(dirname "${smoke_LOG_FILE}")"
  export NILOCARDMED_DATA_DIR="${NILOCARDMED_DATA_DIR:-${smoke_REPO_ROOT}/data}"
  log_info "Arrancando NiloCardmed (log: ${smoke_LOG_FILE})…"
  local run_cmd
  run_cmd="cd '${smoke_REPO_ROOT}' && export NILOCARDMED_DATA_DIR='${NILOCARDMED_DATA_DIR}' && exec '${smoke_PYTHON}' -m nilocardmed.main run"
  if id -nG "${USER}" 2>/dev/null | grep -qw bluetooth; then
    # shellcheck disable=SC2086
    nohup bash -c "${run_cmd}" >>"${smoke_LOG_FILE}" 2>&1 &
  elif command -v sg >/dev/null 2>&1 && getent group bluetooth >/dev/null 2>&1; then
    nohup sg bluetooth -c "${run_cmd}" >>"${smoke_LOG_FILE}" 2>&1 &
  else
    # shellcheck disable=SC2086
    nohup bash -c "${run_cmd}" >>"${smoke_LOG_FILE}" 2>&1 &
  fi
  echo $! >"${smoke_PID_FILE}"
  smoke_wait_http
  if [[ -f "${smoke_REPO_ROOT}/data/config.json" ]]; then
    "${smoke_PYTHON}" -c "
from pathlib import Path
import json
from nilocardmed.bluetooth.adapter_visibility import apply_bluetooth_adapter_name
data = json.loads(Path('${smoke_REPO_ROOT}/data/config.json').read_text(encoding='utf-8'))
bt = data.get('bluetooth') or {}
name = bt.get('device_name') or ''
if name:
    apply_bluetooth_adapter_name(name, adapter_address=bt.get('adapter_address'), adapter_hint=bt.get('adapter', 'hci0'))
" 2>/dev/null || true
  fi
  log_info "Servicio en $(smoke_base_url)/ (PID $(smoke_read_pid))"
}

smoke_start_pi_docker() {
  local dir="${smoke_DEPLOY_DIR}"
  if [[ ! -f "${dir}/compose.yaml" && ! -f "${dir}/docker-compose.yml" ]]; then
    log_error "No hay compose en ${dir}"
    return 1
  fi
  cd "${dir}"
  if [[ -f credentials.env ]]; then
    smoke_load_env_file "${dir}/credentials.env"
  fi
  smoke_HTTP_HOST="${NILOCARDMED_HTTP__AP_IP:-192.192.192.192}"
  if ! command -v docker >/dev/null 2>&1; then
    log_error "Docker no instalado"
    return 1
  fi
  log_info "docker compose up -d en ${dir}"
  docker compose --env-file credentials.env up -d 2>/dev/null \
    || docker compose up -d
  smoke_wait_http
  log_info "Contenedor en marcha — GUI $(smoke_base_url)/"
}

smoke_curl_json() {
  local method="${1:-GET}"
  local path="$2"
  local body="${3:-}"
  local auth_header="${4:-}"
  local url
  url="$(smoke_base_url)${path}"
  if [[ "${method}" == GET ]]; then
    curl -sf --max-time 15 "${url}"
  elif [[ -n "${auth_header}" ]]; then
    curl -sf --max-time 30 -X "${method}" "${url}" \
      -H "Content-Type: application/json" \
      -H "${auth_header}" \
      -d "${body}"
  else
    curl -sf --max-time 30 -X "${method}" "${url}" \
      -H "Content-Type: application/json" \
      -d "${body}"
  fi
}

smoke_verify() {
  local failures=0 check pass
  log_info "=== Comprobaciones smoke ($(smoke_profile_label)) ==="

  pass=true
  if smoke_curl_json GET "/api/status" | grep -q '"status"[[:space:]]*:[[:space:]]*"ok"'; then
    log_info "[OK] GET /api/status"
  else
    log_error "[FAIL] GET /api/status"
    pass=false
    failures=$((failures + 1))
  fi

  pass=true
  local auth_body auth_resp token
  auth_body="$(printf '{"cmd":"auth","id":"smoke-auth","payload":{"password":"%s"}}' "${smoke_PASSWORD}")"
  if auth_resp="$(smoke_curl_json POST "/api/command" "${auth_body}" 2>/dev/null)"; then
    if echo "${auth_resp}" | grep -q '"ok"[[:space:]]*:[[:space:]]*true'; then
      token="$(echo "${auth_resp}" | python3 -c "import json,sys; print(json.load(sys.stdin).get('data',{}).get('token',''))" 2>/dev/null || true)"
      log_info "[OK] POST /api/command auth"
    else
      log_error "[FAIL] auth (¿contraseña incorrecta? usa NILOCARDMED_CONNECTION_PASSWORD)"
      pass=false
      failures=$((failures + 1))
    fi
  else
    log_error "[FAIL] POST /api/command auth"
    failures=$((failures + 1))
    token=""
  fi

  if [[ -n "${token}" ]]; then
    local st_body
    st_body='{"cmd":"device_status","id":"smoke-dash"}'
    if smoke_curl_json POST "/api/command" "${st_body}" "Authorization: Bearer ${token}" | grep -q '"ok"[[:space:]]*:[[:space:]]*true'; then
      log_info "[OK] device_status (dashboard)"
    else
      log_error "[FAIL] device_status"
      failures=$((failures + 1))
    fi

    st_body='{"cmd":"bluetooth_status","id":"smoke-bt"}'
    if smoke_curl_json POST "/api/command" "${st_body}" "Authorization: Bearer ${token}" | grep -q '"bluetooth"'; then
      log_info "[OK] bluetooth_status"
    else
      log_error "[FAIL] bluetooth_status"
      failures=$((failures + 1))
    fi
  fi

  if command -v bluetoothctl >/dev/null 2>&1; then
    if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
      log_info "[OK] Adaptador Bluetooth encendido (bluetoothctl)"
    else
      log_warn "[SKIP] Adaptador BT apagado o sin permisos (bluetoothctl)"
    fi
  fi

  if (( failures == 0 )); then
    log_info "=== Smoke OK — Abre $(smoke_base_url)/ ==="
    return 0
  fi
  log_error "=== Smoke FALLÓ (${failures} comprobaciones) — ver ${smoke_LOG_FILE} ==="
  return 1
}

smoke_check_prereqs() {
  local ok=0
  case "${smoke_PROFILE}" in
    local|pi-native)
      smoke_resolve_python || { log_warn "Python/venv pendiente (se creará en up)"; ok=1; }
      ;;
    pi-docker)
      command -v docker >/dev/null 2>&1 || { log_error "Falta docker"; ok=1; }
      ;;
  esac
  command -v curl >/dev/null 2>&1 || { log_error "Falta curl"; ok=1; }
  return "${ok}"
}

smoke_profile_label() {
  case "${smoke_PROFILE}" in
    local) echo "local (venv + python run)" ;;
    pi-native) echo "Pi nativo (python run)" ;;
    pi-docker) echo "Pi Docker (deploy/pi-ghcr)" ;;
    *) echo "${smoke_PROFILE}" ;;
  esac
}

smoke_up() {
  case "${smoke_PROFILE}" in
    local|pi-native)
      smoke_start_local
      ;;
    pi-docker)
      smoke_start_pi_docker
      ;;
    *)
      log_error "Perfil desconocido: ${smoke_PROFILE}"
      return 1
      ;;
  esac
}

smoke_down() {
  case "${smoke_PROFILE}" in
    local|pi-native)
      smoke_stop_local
      ;;
    pi-docker)
      (
        cd "${smoke_DEPLOY_DIR}"
        docker compose down 2>/dev/null || true
      )
      ;;
  esac
  log_info "Detenido."
}