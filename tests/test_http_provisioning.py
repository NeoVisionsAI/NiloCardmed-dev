"""Tests del servidor HTTP de aprovisionamiento WiFi."""

from __future__ import annotations

import json
import random
import tempfile
import threading
from collections.abc import Callable
from http.client import HTTPConnection
from pathlib import Path

from nilocardmed.config.manager import ConfigManager
from nilocardmed.config.models import BluetoothSettings, EnvironmentSettings, HttpSettings
from nilocardmed.bluetooth.protocol import build_router
from nilocardmed.http.server import create_http_server


def _free_port() -> int:
    return random.randint(30000, 60000)


def _make_server(port: int | None = None):
    bind_port = port if port is not None else _free_port()
    data_dir = Path(tempfile.mkdtemp(prefix="nilocardmed-http-"))
    env = EnvironmentSettings(
        data_dir=data_dir,
        bluetooth=BluetoothSettings(enabled=False, password="secret"),
        http=HttpSettings(
            enabled=True,
            port=bind_port,
            bind_ap_only=False,
            host="127.0.0.1",
        ),
    )
    manager = ConfigManager(env)
    manager.load()
    router = build_router(env.bluetooth, manager, env)
    server = create_http_server(env.http, manager, env, env.bluetooth, router=router)
    return server, bind_port


def _with_server(exercise: Callable[[int], None]) -> None:
    server, bound_port = _make_server()
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        exercise(bound_port)
    finally:
        server.shutdown()
        thread.join(timeout=3)
        server.server_close()


def test_api_status():
    def _run(port: int) -> None:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("GET", "/api/status")
        response = conn.getresponse()
        body = json.loads(response.read().decode("utf-8"))
        assert response.status == 200
        assert body["status"] == "ok"
        assert body["device"] == "Nilocardmed"

    _with_server(_run)


def test_api_command_auth():
    def _run(port: int) -> None:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        payload = json.dumps({"cmd": "auth", "payload": {"password": "secret"}})
        conn.request(
            "POST",
            "/api/command",
            body=payload,
            headers={"Content-Type": "application/json"},
        )
        response = conn.getresponse()
        body = json.loads(response.read().decode("utf-8"))
        assert response.status == 200
        assert body["ok"] is True
        assert "token" in body["data"]

    _with_server(_run)


def test_api_command_bluetooth_status_after_auth():
    def _run(port: int) -> None:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        auth_body = json.dumps({"cmd": "auth", "payload": {"password": "secret"}})
        conn.request(
            "POST",
            "/api/command",
            body=auth_body,
            headers={"Content-Type": "application/json"},
        )
        auth_resp = json.loads(conn.getresponse().read().decode("utf-8"))
        token = auth_resp["data"]["token"]

        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        status_body = json.dumps({"cmd": "bluetooth_status", "id": "1"})
        conn.request(
            "POST",
            "/api/command",
            body=status_body,
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {token}",
            },
        )
        status_resp = json.loads(conn.getresponse().read().decode("utf-8"))
        assert status_resp["ok"] is True
        assert "bluetooth" in status_resp["data"]

    _with_server(_run)


def test_cors_preflight():
    def _run(port: int) -> None:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("OPTIONS", "/api/status")
        response = conn.getresponse()
        assert response.status == 204
        assert response.getheader("Access-Control-Allow-Origin") == "*"

    _with_server(_run)


def test_provisioning_gui_index():
    def _run(port: int) -> None:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("GET", "/")
        response = conn.getresponse()
        body = response.read().decode("utf-8")
        assert response.status == 200
        assert "NiloCardmed" in body
        assert "/assets/app.js" in body

        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("GET", "/assets/style.css")
        css = conn.getresponse()
        assert css.status == 200
        assert "text/css" in (css.getheader("Content-Type") or "")

    _with_server(_run)
