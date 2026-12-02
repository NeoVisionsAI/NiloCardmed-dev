"""Tests comandos bluetooth_* (HTTP/BLE)."""

from __future__ import annotations

import json
import tempfile
from pathlib import Path

from nilocardmed.bluetooth.framing import decode_frames
from nilocardmed.bluetooth.runtime_hooks import clear, register
from nilocardmed.bluetooth.service import BluetoothService
from nilocardmed.config.manager import ConfigManager
from nilocardmed.config.models import EnvironmentSettings


def _service() -> BluetoothService:
    temp = Path(tempfile.mkdtemp(prefix="nilocardmed-bt-prov-"))
    env = EnvironmentSettings().model_copy(update={"data_dir": temp})
    cm = ConfigManager(env)
    cfg = cm.load()
    cfg = cfg.model_copy(
        update={
            "bluetooth": cfg.bluetooth.model_copy(
                update={"backend": "mock", "enabled": True, "device_name": "Test-BT"},
            ),
            "wifi": cfg.wifi.model_copy(update={"backend": "mock"}),
        }
    )
    cm._config = cfg
    return BluetoothService(cfg.bluetooth, cm, env)


def _auth_token(service: BluetoothService) -> str:
    raw = json.dumps({"cmd": "auth", "password": "0000"}).encode()
    auth = json.loads(decode_frames(service.process_mock_frames(raw)).decode())
    assert auth["ok"] is True
    return auth["data"]["token"]


def _call(service: BluetoothService, token: str, cmd: str, **fields) -> dict:
    body = {"cmd": cmd, "token": token, **fields}
    raw = json.dumps(body).encode()
    return json.loads(decode_frames(service.process_mock_frames(raw)).decode())


def test_bluetooth_get_and_status():
    service = _service()
    token = _auth_token(service)
    get_resp = _call(service, token, "bluetooth_get")
    assert get_resp["ok"] is True
    assert get_resp["data"]["bluetooth"]["device_name"] == "Test-BT"
    assert "service_uuid" in get_resp["data"]["bluetooth"]

    status_resp = _call(service, token, "bluetooth_status")
    assert status_resp["ok"] is True
    assert "runtime" in status_resp["data"]
    assert status_resp["data"]["runtime"]["service_running"] is False


def test_bluetooth_configure_persists():
    service = _service()
    register(service)
    try:
        token = _auth_token(service)
        resp = _call(
            service,
            token,
            "bluetooth_configure",
            enabled=True,
            device_name="Pi-Lab",
            advertise=False,
        )
        assert resp["ok"] is True
        assert "device_name" in resp["data"]["changed"]
        assert resp["data"]["bluetooth"]["device_name"] == "Pi-Lab"
        assert resp["data"]["bluetooth"]["advertise"] is False
    finally:
        clear()