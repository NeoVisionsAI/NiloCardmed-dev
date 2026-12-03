#!/usr/bin/env bash
# Ajusta config.json en /data para que coincida con credentials.env (sin rebuild de imagen).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRED="${DIR}/credentials.env"
[[ -f "${CRED}" ]] || exit 0
# shellcheck disable=SC1091
set -a && source "${CRED}" && set +a
DATA="${HOST_DATA_DIR:-/var/lib/nilocardmed/data}"
LOGS="${HOST_LOG_DIR:-/var/lib/nilocardmed/logs}"
CFG="${DATA}/config.json"

if command -v configure_ensure_host_data_dirs >/dev/null 2>&1; then
  configure_ensure_host_data_dirs "${DATA}" "${LOGS}"
else
  sudo mkdir -p "${DATA}" "${LOGS}" 2>/dev/null || mkdir -p "${DATA}" "${LOGS}" 2>/dev/null || true
  sudo chown -R 1000:1000 "${DATA}" "${LOGS}" 2>/dev/null || true
fi

if [[ ! -f "${CFG}" ]]; then
  echo "[sync-runtime-config] Sin ${CFG} — el contenedor lo creará al arrancar; solo preparando directorio."
  exit 0
fi

python3 - "${CFG}" <<'PY'
import json
import os
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)

def env_bool(name: str) -> bool | None:
    v = os.environ.get(name, "").strip().lower()
    if v in ("1", "true", "yes", "on"):
        return True
    if v in ("0", "false", "no", "off"):
        return False
    return None

ble = env_bool("NILOCARDMED_BLUETOOTH__ENABLED")
if ble is not None:
    cfg.setdefault("bluetooth", {})["enabled"] = ble
http_on = env_bool("NILOCARDMED_HTTP__ENABLED")
if http_on is not None:
    cfg.setdefault("http", {})["enabled"] = http_on
if os.environ.get("NILOCARDMED_HTTP__BIND_AP_ONLY", "").strip().lower() in ("0", "false", "no", "off"):
    cfg.setdefault("http", {})["bind_ap_only"] = False
if os.environ.get("NILOCARDMED_HTTP__HOST"):
    cfg.setdefault("http", {})["host"] = os.environ["NILOCARDMED_HTTP__HOST"]

push = env_bool("NILOCARDMED_NILO_NODE__BLE_PUSH_SAMPLES_ENABLED")
if push is not None:
    cfg.setdefault("nilo_node", {})["ble_push_samples_enabled"] = push
pause_wifi = env_bool("NILOCARDMED_RESILIENCE__PAUSE_SAMPLING_WITHOUT_WIFI")
if pause_wifi is not None:
    cfg.setdefault("resilience", {})["pause_sampling_without_wifi"] = pause_wifi
iv = os.environ.get("NILOCARDMED_SAMPLING__INTERVAL_SECONDS", "").strip()
if iv.isdigit():
    cfg.setdefault("sampling", {})["interval_seconds"] = int(iv)

with open(path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
print(f"[sync-runtime-config] Actualizado {path}")
PY