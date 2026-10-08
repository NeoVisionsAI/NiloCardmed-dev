"""Handlers Bluetooth: sistema, telemetría, almacenamiento."""

from __future__ import annotations

from typing import Any

from nilocardmed.bluetooth.command_errors import BluetoothCommandError
from nilocardmed.bluetooth.models import CommandRequest
from nilocardmed.bluetooth.protocol import CommandContext
from nilocardmed.storage.manager import StorageManager
from nilocardmed.system.info import collect_system_info
from nilocardmed.system.power import collect_battery_status
from nilocardmed.system.device_status import build_device_status
from nilocardmed.system.nilo_node import build_nilo_node_status, check_nilo_node_health, resolve_health_url
from nilocardmed.wifi.exceptions import WifiError
from nilocardmed.wifi.service import WifiService
from nilocardmed.system.time_sync import TimeSyncError, read_system_time, set_system_time
from nilocardmed.telemetry.store import telemetry


def handle_system_info(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    info = collect_system_info(config, ctx.env)
    info["power"] = collect_battery_status()
    return info


def handle_battery_status(_ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return collect_battery_status()


def handle_device_status(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return build_device_status(ctx)


def handle_nilo_node_health(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    wifi_service = WifiService(config.wifi, config_manager=ctx.config_manager)
    try:
        wifi = wifi_service.status(check_connectivity=False).to_dict()
    except WifiError as exc:
        raise BluetoothCommandError("wifi_error", str(exc)) from exc

    status = build_nilo_node_status(wifi, config.nilo_node)
    if not status.get("connected"):
        raise BluetoothCommandError(
            "nilo_node_not_connected",
            "No estás conectado a una WiFi Nilo-Node (SSID debe contener «nilo» y «node»)",
            data=status,
        )

    health_url = status.get("health_url")
    if not health_url:
        gateway = wifi.get("gateway")
        health_url = resolve_health_url(settings=config.nilo_node, gateway=gateway)
    if not health_url:
        raise BluetoothCommandError(
            "nilo_node_no_health_url",
            "No se pudo determinar la URL de health (configura nilo_node.health_base_url)",
            data=status,
        )

    result = check_nilo_node_health(
        health_url,
        timeout_seconds=config.nilo_node.timeout_seconds,
    )
    return {**status, **result}


def handle_storage_status(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    storage = StorageManager(
        config.storage,
        ctx.env,
        captures_dir=_captures_dir(config, ctx),
    )
    return storage.disk_status()


def handle_sampler_history(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    limit = int(request.payload.get("limit", 20))
    return {"cycles": telemetry.get_cycles(limit=limit)}


def handle_events_list(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    limit = int(request.payload.get("limit", 50))
    return {"events": telemetry.get_events(limit=limit)}


def handle_time_get(_ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return read_system_time()


def handle_time_sync(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    epoch = request.payload.get("epoch")
    iso8601 = request.payload.get("iso8601")
    try:
        if epoch is not None:
            result = set_system_time(epoch=float(epoch))
        elif iso8601 is not None:
            result = set_system_time(iso8601=str(iso8601))
        else:
            raise BluetoothCommandError("invalid_parameter", "Indica epoch o iso8601")
    except TimeSyncError as exc:
        raise BluetoothCommandError("time_sync_failed", str(exc)) from exc

    telemetry.record_event("time_sync", "Hora sincronizada desde cliente BLE", data=result)
    return result


def _captures_dir(config, ctx: CommandContext):
    if config.camera.capture_dir:
        from pathlib import Path

        return Path(config.camera.capture_dir)
    return ctx.env.data_dir / "captures"
