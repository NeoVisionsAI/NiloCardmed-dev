"""Handlers de comandos Bluetooth (Fase 7)."""

from __future__ import annotations

import base64
import logging
from typing import Any
from uuid import uuid4

from nilocardmed import __version__
from nilocardmed.bluetooth.capture_cache import CachedCapture, CaptureCache
from nilocardmed.bluetooth.command_errors import BluetoothCommandError
from nilocardmed.bluetooth.models import CommandRequest
from nilocardmed.bluetooth.protocol import CommandContext, CommandHandler
from nilocardmed.camera.exceptions import CameraError
from nilocardmed.camera.service import CameraService
from nilocardmed.config.models import AppConfig
from nilocardmed.bluetooth.provisioning_handlers import (
    handle_bluetooth_configure,
    handle_bluetooth_get,
    handle_bluetooth_refresh,
    handle_bluetooth_restart,
    handle_bluetooth_status,
)
from nilocardmed.cardmed.handlers import (
    handle_cardmed_configure,
    handle_cardmed_get,
    handle_cardmed_scan_qr,
    handle_cardmed_test,
)
from nilocardmed.resilience.handlers import handle_health_status
from nilocardmed.system.handlers import (
    handle_battery_status,
    handle_device_status,
    handle_nilo_node_health,
    handle_events_list,
    handle_sampler_history,
    handle_storage_status,
    handle_system_info,
    handle_time_get,
    handle_time_sync,
)
from nilocardmed.sampler.window import evaluate_window
from nilocardmed.operations_log import trace_config, trace_wifi
from nilocardmed.wifi.exceptions import WifiConnectionError, WifiError
from nilocardmed.wifi.service import WifiService

logger = logging.getLogger(__name__)

REGISTERED_COMMANDS: list[str] = []


def _require_payload_field(request: CommandRequest, field: str) -> Any:
    if field not in request.payload:
        raise BluetoothCommandError("invalid_parameter", f"Falta campo '{field}'")
    return request.payload[field]


def _save_config(ctx: CommandContext, config: AppConfig) -> None:
    ctx.config_manager.save(config)


def _save_config_and_trace(ctx: CommandContext, config: AppConfig, change: str, **fields) -> None:
    _save_config(ctx, config)
    trace_config(change=change, **fields)


def handle_auth(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    from nilocardmed.bluetooth.auth_passwords import auth_password_valid

    password = request.payload.get("password")
    if not auth_password_valid(ctx, str(password) if password is not None else None):
        from nilocardmed.operations_log import trace

        trace("ble", "autenticación BLE fallida", data={"cmd": "auth"})
        raise BluetoothCommandError("invalid_password")
    token, expires_in = ctx.sessions.issue_token()
    ctx.privileged.elevate(token)
    from nilocardmed.operations_log import trace

    trace(
        "ble",
        "autenticación BLE OK",
        data={"device_name": ctx.settings.device_name, "expires_in": expires_in},
    )
    active = ctx.config_manager.get().bluetooth
    return {"token": token, "expires_in": expires_in, "device_name": active.device_name}


def handle_ping(_ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return {"pong": True, "version": __version__}


def handle_commands_list(_ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    return {"commands": REGISTERED_COMMANDS}


def _camera_device_to_dict(device) -> dict[str, Any]:
    return {
        "id": device.id,
        "path": str(device.path),
        "name": device.name,
        "driver": device.driver,
        "bus_info": device.bus_info,
        "supports_capture": device.supports_capture,
    }


def _capture_dimensions(result) -> dict[str, Any]:
    """Dimensiones reales del JPEG capturado (tras reescalado si aplica)."""
    if result.width <= 0 or result.height <= 0:
        return {}
    return {
        "width": result.width,
        "height": result.height,
        "resolution": f"{result.width}x{result.height}",
    }


def handle_camera_list(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    include = request.payload.get("include_non_capture", False)
    service = CameraService(config.camera, data_dir=ctx.env.data_dir)
    try:
        cameras = service.list_cameras(include_non_capture=bool(include))
        if not cameras and not include:
            cameras = service.list_cameras(include_non_capture=True)
    except CameraError as exc:
        raise BluetoothCommandError("camera_error", str(exc)) from exc
    return {"cameras": [_camera_device_to_dict(device) for device in cameras]}


def handle_camera_get_device(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    from nilocardmed.system.device_status import camera_status

    status = camera_status(ctx)
    return {
        "device_path": status.get("saved_device"),
        "saved_device_present": status.get("saved_device_present", False),
        "camera_connected": status.get("connected", False),
        "active_device": status.get("active_device"),
        "cameras": status.get("cameras", []),
    }


def handle_camera_set_device(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    device = str(_require_payload_field(request, "device"))
    config = ctx.config_manager.get()
    config.camera.device_path = device
    _save_config_and_trace(ctx, config, "cámara seleccionada", device_path=device)
    return {"device_path": device}


def handle_camera_capture_test(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    device = request.payload.get("device")
    mode = request.payload.get("mode", ctx.settings.capture_test_mode)
    service = CameraService(config.camera, data_dir=ctx.env.data_dir)

    try:
        result = service.capture(device_path=device)
        image_data = result.output_path.read_bytes()
    except CameraError as exc:
        raise BluetoothCommandError("camera_error", str(exc)) from exc

    capture_id = uuid4().hex[:12]
    cached = CachedCapture(
        capture_id=capture_id,
        device_path=str(result.device_path),
        capture_path=str(result.output_path),
        size_bytes=result.size_bytes,
        data=image_data,
        chunk_size=ctx.settings.capture_chunk_size,
        width=result.width,
        height=result.height,
    )
    ctx.capture_cache.store(cached)
    dimensions = _capture_dimensions(result)

    if mode == "chunked":
        meta = cached.metadata()
        meta["mode"] = "chunked"
        meta["backend"] = result.backend
        return meta

    if mode == "path":
        return {
            "mode": "path",
            "capture_id": capture_id,
            "device_path": str(result.device_path),
            "capture_path": str(result.output_path),
            "size_bytes": result.size_bytes,
            "backend": result.backend,
            **dimensions,
        }

    if len(image_data) > ctx.settings.max_image_response_bytes:
        logger.info(
            "Imagen %s B > límite base64 (%s B); devolviendo modo chunked",
            result.size_bytes,
            ctx.settings.max_image_response_bytes,
        )
        meta = cached.metadata()
        meta["mode"] = "chunked"
        meta["backend"] = result.backend
        meta["hint"] = (
            "Imagen demasiado grande para base64; usa camera_capture_chunk "
            "o aumenta NILOCARDMED_BLUETOOTH__MAX_IMAGE_RESPONSE_BYTES"
        )
        return meta

    return {
        "mode": "base64",
        "capture_id": capture_id,
        "device_path": str(result.device_path),
        "size_bytes": result.size_bytes,
        "backend": result.backend,
        "image_base64": base64.b64encode(image_data).decode("ascii"),
        **dimensions,
    }


def handle_camera_capture_chunk(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    index = int(_require_payload_field(request, "index"))
    capture_id = request.payload.get("capture_id")
    try:
        capture = ctx.capture_cache.get(capture_id)
        return capture.chunk(index)
    except LookupError as exc:
        raise BluetoothCommandError(str(exc)) from exc
    except (IndexError, ValueError) as exc:
        raise BluetoothCommandError("invalid_parameter", str(exc)) from exc


def handle_camera_test(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    """Lista cámaras y captura una imagen (modo chunked por defecto) en un solo flujo."""
    config = ctx.config_manager.get()
    include = bool(request.payload.get("include_non_capture", False))
    service = CameraService(config.camera, data_dir=ctx.env.data_dir)
    try:
        cameras = service.list_cameras(include_non_capture=include)
    except CameraError as exc:
        raise BluetoothCommandError("camera_error", str(exc)) from exc

    camera_items = [_camera_device_to_dict(device) for device in cameras]
    device = request.payload.get("device")
    if not device and len(cameras) == 1:
        device = str(cameras[0].path)
    if not device:
        return {
            "cameras": camera_items,
            "capture": None,
            "hint": "Indica device (p. ej. /dev/video0) y repite camera_test",
        }

    capture_request = CommandRequest(
        cmd="camera_capture_test",
        token=request.token,
        payload={
            "device": device,
            "mode": request.payload.get("mode", ctx.settings.capture_test_mode),
        },
    )
    capture_data = handle_camera_capture_test(ctx, capture_request)
    return {
        "cameras": camera_items,
        "device": device,
        "capture": capture_data,
    }


def handle_sampling_get(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    window = evaluate_window(config.sampling)
    mode = "on_demand" if config.sampling.interval_seconds == 0 else "periodic"
    return {
        "sampling": config.sampling.model_dump(),
        "window": window.to_dict(),
        "mode": mode,
    }


def handle_sampling_set_interval(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    interval = int(_require_payload_field(request, "interval_seconds"))
    if interval < 0:
        raise BluetoothCommandError("invalid_parameter", "interval_seconds debe ser >= 0")

    config = ctx.config_manager.get()
    config.sampling.interval_seconds = interval
    _save_config_and_trace(ctx, config, "intervalo de muestreo", interval_seconds=interval)
    mode = "on_demand" if interval == 0 else "periodic"
    return {"interval_seconds": interval, "mode": mode}


def handle_sample_request(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    """Captura + envío (SER si aplica) + push BLE opcional. Uso con interval_seconds=0."""
    from pathlib import Path

    from nilocardmed.bluetooth.sample_push import last_sample_cache, maybe_push_sample_ble
    from nilocardmed.sampler.engine import SamplerEngine

    config = ctx.config_manager.get()
    push_ble = request.payload.get("push_ble")
    if push_ble is None:
        push_ble = config.nilo_node.ble_push_samples_enabled
    elif isinstance(push_ble, str):
        push_ble = push_ble.strip().lower() in ("1", "true", "yes", "on")

    engine = SamplerEngine(ctx.config_manager, ctx.env)
    cycle = engine.run_once(push_ble_after=False)

    out: dict[str, Any] = {
        "success": cycle.success,
        "capture_path": cycle.capture_path,
        "capture_backend": cycle.capture_backend,
        "captured_at": cycle.captured_at.isoformat() if cycle.captured_at else None,
        "upload_skipped": cycle.skipped_upload,
        "upload_error": cycle.upload_error,
        "storage_action": cycle.storage_action,
        "mode": "on_demand",
    }
    if not cycle.success:
        out["capture_error"] = cycle.capture_error
        return out

    ble_push = False
    if push_ble and cycle.capture_path and cycle.captured_at:
        ble_push = maybe_push_sample_ble(
            Path(cycle.capture_path),
            cycle.captured_at,
            config,
        )

    capture_id = None
    try:
        capture_id = last_sample_cache().get().capture_id
    except LookupError:
        pass

    out["ble_push"] = ble_push
    out["capture_id"] = capture_id
    if capture_id:
        out["pull_fallback"] = {
            "metadata_cmd": "sample_latest_metadata",
            "chunk_cmd": "sample_latest_chunk",
        }
    return out


def handle_sampling_set_window(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    monitor_start = int(_require_payload_field(request, "monitor_start"))
    monitor_end = int(_require_payload_field(request, "monitor_end"))

    config = ctx.config_manager.get()
    config.sampling.monitor_start = monitor_start
    config.sampling.monitor_end = monitor_end
    _save_config_and_trace(
        ctx,
        config,
        "ventana de monitorización",
        monitor_start=monitor_start,
        monitor_end=monitor_end,
    )
    window = evaluate_window(config.sampling)
    return {
        "monitor_start": monitor_start,
        "monitor_end": monitor_end,
        "window": window.to_dict(),
    }


def handle_wifi_scan(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    service = WifiService(config.wifi, config_manager=ctx.config_manager)
    rescan = request.payload.get("rescan")
    if rescan is None:
        rescan = True
    else:
        rescan = bool(rescan)
    try:
        result = service.scan(rescan=rescan)
    except WifiError as exc:
        trace_wifi(event="wifi_scan_error", detail=str(exc))
        raise BluetoothCommandError("wifi_error", str(exc)) from exc
    trace_wifi(
        event="wifi_scan_ok",
        networks=len(result.networks),
        scan_mode=result.scan_mode,
        connected_preserved=result.connected_preserved,
        request_id=request.id,
    )
    return {
        "networks": [network.to_dict() for network in result.networks],
        "scan_mode": result.scan_mode,
        "connected_preserved": result.connected_preserved,
        "connection_restored": result.connection_restored,
        "previous_ssid": result.previous_ssid,
    }


def handle_wifi_connect(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    ssid = str(_require_payload_field(request, "ssid"))
    password = request.payload.get("password")
    persist = bool(request.payload.get("persist", True))

    config = ctx.config_manager.get()
    service = WifiService(config.wifi, config_manager=ctx.config_manager)
    try:
        status = service.connect(ssid, password, persist=persist)
    except WifiConnectionError as exc:
        raise BluetoothCommandError(
            "wifi_connection_failed",
            str(exc),
            data={
                "restored_previous": exc.restored_previous,
                "previous_ssid": exc.previous_ssid,
                "attempted_ssid": exc.attempted_ssid,
            },
        ) from exc
    except WifiError as exc:
        raise BluetoothCommandError("wifi_connection_failed", str(exc)) from exc
    trace_config(
        change="WiFi conectado por BLE",
        ssid=status.ssid,
        ip=status.ip_address,
        persist=persist,
    )
    payload = status.to_dict()
    payload["success"] = bool(status.connected)
    if status.connectivity_ok is False:
        payload["connectivity_warning"] = (
            "WiFi conectado; la comprobación HTTP de internet no respondió "
            "(el enlace puede estar operativo)."
        )
    return payload


def handle_wifi_disconnect(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    service = WifiService(config.wifi, config_manager=ctx.config_manager)
    try:
        status = service.disconnect()
    except WifiError as exc:
        raise BluetoothCommandError("wifi_error", str(exc)) from exc
    payload = status.to_dict()
    payload["success"] = not status.connected
    return payload


def handle_wifi_status(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    check = bool(request.payload.get("check_connectivity", True))
    config = ctx.config_manager.get()
    service = WifiService(config.wifi, config_manager=ctx.config_manager)
    try:
        status = service.status(check_connectivity=check)
    except WifiError as exc:
        raise BluetoothCommandError("wifi_error", str(exc)) from exc
    return status.to_dict()


def handle_sample_latest_metadata(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    from nilocardmed.bluetooth.sample_push import last_sample_cache

    capture_id = request.payload.get("capture_id")
    try:
        return last_sample_cache().get(capture_id).metadata()
    except LookupError as exc:
        raise BluetoothCommandError("no_capture_available", str(exc)) from exc


def handle_sample_latest_chunk(ctx: CommandContext, request: CommandRequest) -> dict[str, Any]:
    from nilocardmed.bluetooth.sample_push import last_sample_cache

    capture_id = request.payload.get("capture_id")
    index = request.payload.get("index", request.payload.get("chunk", 0))
    try:
        cap = last_sample_cache().get(capture_id)
        return cap.chunk(int(index))
    except LookupError as exc:
        raise BluetoothCommandError("no_capture_available", str(exc)) from exc
    except (TypeError, ValueError, IndexError) as exc:
        raise BluetoothCommandError("invalid_parameter", str(exc)) from exc


def handle_wifi_test(ctx: CommandContext, _request: CommandRequest) -> dict[str, Any]:
    config = ctx.config_manager.get()
    service = WifiService(config.wifi, config_manager=ctx.config_manager)
    try:
        ok = service.test_connectivity()
    except WifiError as exc:
        raise BluetoothCommandError("wifi_error", str(exc)) from exc
    return {"connectivity_ok": ok}


def register_operation_handlers(router) -> None:
    """Registra todos los handlers de operaciones."""
    global REGISTERED_COMMANDS

    handler_map: dict[str, CommandHandler] = {}
    definitions: list[tuple[str, CommandHandler, list[str]]] = [
        ("auth", handle_auth, []),
        ("ping", handle_ping, []),
        ("commands_list", handle_commands_list, ["list_commands"]),
        ("camera_list", handle_camera_list, ["list_cameras"]),
        ("camera_get_device", handle_camera_get_device, ["get_camera_device"]),
        ("camera_set_device", handle_camera_set_device, ["set_camera_device"]),
        ("camera_capture_test", handle_camera_capture_test, ["capture_test"]),
        ("camera_capture_chunk", handle_camera_capture_chunk, []),
        ("camera_test", handle_camera_test, ["test_camera"]),
        ("sampling_get", handle_sampling_get, []),
        ("sampling_set_interval", handle_sampling_set_interval, ["set_interval"]),
        ("sampling_set_window", handle_sampling_set_window, ["set_monitor_window"]),
        ("wifi_scan", handle_wifi_scan, []),
        ("wifi_connect", handle_wifi_connect, ["wifi_configure"]),
        ("wifi_disconnect", handle_wifi_disconnect, []),
        ("wifi_status", handle_wifi_status, []),
        ("wifi_test", handle_wifi_test, []),
        ("bluetooth_get", handle_bluetooth_get, ["get_bluetooth_config"]),
        ("bluetooth_status", handle_bluetooth_status, []),
        ("bluetooth_configure", handle_bluetooth_configure, ["configure_bluetooth"]),
        ("bluetooth_refresh", handle_bluetooth_refresh, ["bluetooth_republish"]),
        ("bluetooth_restart", handle_bluetooth_restart, []),
        ("cardmed_get", handle_cardmed_get, ["get_cardmed_config"]),
        ("cardmed_configure", handle_cardmed_configure, ["configure_cardmed", "configurar"]),
        ("cardmed_scan_qr", handle_cardmed_scan_qr, ["scan_cardmed_qr"]),
        ("cardmed_test", handle_cardmed_test, ["probar_cardmed", "test_cardmed", "probar"]),
        ("health_status", handle_health_status, ["health", "system_health"]),
        ("device_status", handle_device_status, ["dashboard", "status_panel"]),
        ("nilo_node_health", handle_nilo_node_health, ["check_nilo_node", "nilo_node_check"]),
        ("system_info", handle_system_info, []),
        ("battery_status", handle_battery_status, ["power_status", "battery"]),
        ("storage_status", handle_storage_status, []),
        ("sampler_history", handle_sampler_history, []),
        ("sample_latest_metadata", handle_sample_latest_metadata, ["sampler_last_metadata"]),
        ("sample_latest_chunk", handle_sample_latest_chunk, ["sampler_last_chunk"]),
        ("sample_request", handle_sample_request, ["sample_on_demand", "request_sample"]),
        ("events_list", handle_events_list, []),
        ("time_get", handle_time_get, []),
        ("time_sync", handle_time_sync, []),
    ]

    for name, handler, aliases in definitions:
        handler_map[name] = handler
        for alias in aliases:
            handler_map[alias] = handler

    for command, handler in handler_map.items():
        router.register(command, handler)

    REGISTERED_COMMANDS = sorted(handler_map.keys())
