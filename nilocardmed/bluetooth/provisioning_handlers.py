"""Handlers de configuración Bluetooth (HTTP / BLE)."""

from __future__ import annotations

import logging
from typing import Any

from pydantic import SecretStr

from nilocardmed.bluetooth.adapter_visibility import ensure_adapter_visibility
from nilocardmed.bluetooth.advertising_status import diagnose_bluetooth_visibility
from nilocardmed.bluetooth.command_errors import BluetoothCommandError
from nilocardmed.bluetooth.models import CommandRequest
from nilocardmed.bluetooth.protocol import CommandContext
from nilocardmed.bluetooth.adapter_visibility import apply_bluetooth_adapter_name
from nilocardmed.bluetooth.daemon_control import sync_bluetooth_runtime
from nilocardmed.bluetooth.runtime_hooks import get_service, is_service_running
from nilocardmed.operations_log import trace_config

logger = logging.getLogger(__name__)


def _public_bluetooth_config(ctx: CommandContext) -> dict[str, Any]:
    config = ctx.config_manager.get()
    bt = config.bluetooth
    http = config.http
    return {
        "enabled": bt.enabled,
        "device_name": bt.device_name,
        "advertise": bt.advertise,
        "backend": bt.backend,
        "adapter": bt.adapter,
        "password_configured": bool(bt.password.get_secret_value()),
        "bluetooth_auth_hint": "Contraseña BLE por defecto: 0000 (comando auth GATT)",
        "service_uuid": bt.service_uuid,
        "rx_characteristic_uuid": bt.rx_characteristic_uuid,
        "tx_characteristic_uuid": bt.tx_characteristic_uuid,
        "require_auth": bt.require_auth,
        "ble_framing_enabled": bt.ble_framing_enabled,
        "http_provisioning": {
            "enabled": http.enabled,
            "port": http.port,
            "ap_ip": http.ap_ip,
            "note": (
                "Los clientes en WiFi pueden usar la misma GUI y POST /api/command "
                "con el mismo JSON que por BLE (cmd, token, payload)."
            ),
        },
    }


def _safe_diagnose(adapter_address: str | None) -> dict[str, Any]:
    try:
        return diagnose_bluetooth_visibility(adapter_address=adapter_address)
    except Exception as exc:
        logger.debug("Diagnóstico Bluetooth no disponible: %s", exc)
        return {
            "error": str(exc),
            "visible_for_ble_scan": None,
            "note": "Sin adaptador BlueZ o bluetoothctl no disponible en este entorno.",
        }


def _runtime_snapshot() -> dict[str, Any]:
    service = get_service()
    running = is_service_running()
    snapshot: dict[str, Any] = {
        "service_running": running,
        "gatt_healthy": None,
        "has_active_client": False,
    }
    if service is not None and running:
        snapshot["gatt_healthy"] = service.is_healthy()
        snapshot["has_active_client"] = service.has_active_client()
        try:
            snapshot["backend"] = service.backend.name
        except Exception:
            snapshot["backend"] = None
    return snapshot


def handle_bluetooth_get(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return {"bluetooth": _public_bluetooth_config(ctx)}


def handle_bluetooth_status(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    adapter_address = config.bluetooth.adapter_address
    return {
        "bluetooth": _public_bluetooth_config(ctx),
        "runtime": _runtime_snapshot(),
        "adapter_diag": _safe_diagnose(adapter_address),
    }


def handle_bluetooth_configure(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    payload = request.payload or {}
    config = ctx.config_manager.get()
    bt = config.bluetooth
    restart_required = False
    changed_fields: list[str] = []

    if "enabled" in payload:
        enabled = bool(payload["enabled"])
        if enabled != bt.enabled:
            bt.enabled = enabled
            changed_fields.append("enabled")
            restart_required = True

    if "advertise" in payload:
        advertise = bool(payload["advertise"])
        if advertise != bt.advertise:
            bt.advertise = advertise
            changed_fields.append("advertise")
            restart_required = True

    if "device_name" in payload:
        name = str(payload["device_name"]).strip()
        if not name or len(name) > 32:
            raise BluetoothCommandError(
                "invalid_parameter",
                "device_name debe tener entre 1 y 32 caracteres",
            )
        if name != bt.device_name:
            bt.device_name = name
            changed_fields.append("device_name")
            restart_required = True

    if "password" in payload:
        password = str(payload["password"])
        if len(password) < 4:
            raise BluetoothCommandError(
                "invalid_parameter",
                "password demasiado corta (mínimo 4 caracteres)",
            )
        bt.password = SecretStr(password)
        changed_fields.append("password")

    if not changed_fields:
        raise BluetoothCommandError("invalid_parameter", "No hay cambios en la solicitud")

    config.bluetooth = bt
    ctx.config_manager.save(config)
    ctx.settings = ctx.config_manager.get().bluetooth
    trace_config(change="bluetooth_configure", fields=",".join(changed_fields))

    alias_result = apply_bluetooth_adapter_name(
        bt.device_name,
        adapter_address=bt.adapter_address,
        adapter_hint=bt.adapter,
    )

    apply_now = bool(payload.get("apply_now", True))
    runtime_action: str | None = None
    runtime_error: str | None = None
    if apply_now:
        sync = sync_bluetooth_runtime(bt)
        if sync.get("ok"):
            runtime_action = sync.get("action")
            if runtime_action in {"started", "restarted", "stopped"}:
                restart_required = False
        else:
            runtime_error = str(sync.get("reason") or "sync_failed")

    service = get_service()
    applied_runtime = False
    if service is not None and service.is_started:
        service.ensure_adapter_visibility()
        applied_runtime = service.request_advertising_refresh()

    hint: str | None = None
    if restart_required:
        hint = (
            "Reinicia el servicio NiloCardmed (contenedor o systemd) para aplicar "
            "cambios de enable/nombre/anuncio GATT."
        )
    elif runtime_error:
        hint = f"No se pudo aplicar Bluetooth en caliente: {runtime_error}"
    elif runtime_action == "started":
        hint = "Bluetooth activado en este proceso. Espera unos segundos y actualiza el estado."
    if not alias_result.get("ok"):
        alias_hint = (
            f"No se pudo aplicar el nombre en el adaptador ({bt.device_name}). "
            "Añade tu usuario al grupo bluetooth y reinicia sesión, o usa sudo bluetoothctl system-alias."
        )
        hint = f"{hint} {alias_hint}" if hint else alias_hint

    return {
        "ok": True,
        "changed": changed_fields,
        "restart_required": restart_required,
        "applied_runtime": applied_runtime,
        "runtime_action": runtime_action,
        "runtime_error": runtime_error,
        "alias_applied": alias_result,
        "bluetooth": _public_bluetooth_config(ctx),
        "hint": hint,
    }


def handle_bluetooth_refresh(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    bt = config.bluetooth
    alias_result = apply_bluetooth_adapter_name(
        bt.device_name,
        adapter_address=bt.adapter_address,
        adapter_hint=bt.adapter,
    )
    ensure_adapter_visibility(
        adapter_address=bt.adapter_address,
        alias=bt.device_name,
    )

    service = get_service()
    refreshed = False
    if service is not None and service.is_started:
        service.ensure_adapter_visibility()
        refreshed = service.request_advertising_refresh()

    return {
        "refreshed": refreshed,
        "alias_applied": alias_result,
        "adapter_diag": _safe_diagnose(config.bluetooth.adapter_address),
        "runtime": _runtime_snapshot(),
    }


def handle_bluetooth_restart(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    service = get_service()
    sync: dict[str, Any] = {}
    if service is None or not service.is_started:
        if config.bluetooth.enabled:
            sync = sync_bluetooth_runtime(config.bluetooth)
            service = get_service()
        if service is None or not service.is_started:
            detail = sync.get("reason") or "El servicio BLE no está activo en este proceso"
            raise BluetoothCommandError("bluetooth_not_running", str(detail))
    else:
        service.restart()
    config = ctx.config_manager.get()
    bt = config.bluetooth
    alias_result = apply_bluetooth_adapter_name(
        bt.device_name,
        adapter_address=bt.adapter_address,
        adapter_hint=bt.adapter,
    )
    if service is not None and service.is_started:
        service.ensure_adapter_visibility()
    return {
        "restarted": True,
        "alias_applied": alias_result,
        "runtime": _runtime_snapshot(),
        "adapter_diag": _safe_diagnose(config.bluetooth.adapter_address),
    }