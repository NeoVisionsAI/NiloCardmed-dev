"""Arranque/parada del servicio BLE en caliente (p. ej. desde la GUI HTTP)."""

from __future__ import annotations

import logging
import threading
from typing import TYPE_CHECKING, Any

from nilocardmed.bluetooth import runtime_hooks
from nilocardmed.bluetooth.runtime_hooks import get_service
from nilocardmed.bluetooth.service import BluetoothService
from nilocardmed.bluetooth.supervisor import BluetoothSupervisor
from nilocardmed.config.manager import ConfigManager
from nilocardmed.config.models import BluetoothSettings, EnvironmentSettings

if TYPE_CHECKING:
    from nilocardmed.bluetooth.protocol import CommandRouter

logger = logging.getLogger(__name__)

_lock = threading.Lock()
_shutdown: threading.Event | None = None
_config_manager: ConfigManager | None = None
_env: EnvironmentSettings | None = None
_router: CommandRouter | None = None
_supervisor: BluetoothSupervisor | None = None


def register_control(
    shutdown: threading.Event,
    config_manager: ConfigManager,
    env: EnvironmentSettings,
    router: CommandRouter,
) -> None:
    global _shutdown, _config_manager, _env, _router
    with _lock:
        _shutdown = shutdown
        _config_manager = config_manager
        _env = env
        _router = router


def _sync_router_settings(settings: BluetoothSettings) -> None:
    if _router is not None:
        _router.context.settings = settings


def _maybe_start_supervisor(service: BluetoothService) -> None:
    global _supervisor
    if _config_manager is None or _shutdown is None:
        return
    config = _config_manager.get()
    resilience = config.resilience
    if not resilience.enabled:
        return
    if not (
        resilience.bluetooth_supervisor_enabled
        or resilience.bluetooth_keep_discoverable_enabled
    ):
        return
    if _supervisor is not None and _supervisor._thread and _supervisor._thread.is_alive():
        return
    _supervisor = BluetoothSupervisor(_config_manager, service)
    _supervisor.start(_shutdown)


def sync_bluetooth_runtime(settings: BluetoothSettings) -> dict[str, Any]:
    """Arranca, reinicia o detiene BLE según ``settings.enabled``."""
    with _lock:
        if _shutdown is None or _config_manager is None or _env is None or _router is None:
            return {"ok": False, "reason": "daemon_control_not_ready"}

        _sync_router_settings(settings)
        service = get_service()

        if not settings.enabled:
            if service is not None:
                service.stop(_shutdown)
                runtime_hooks.clear()
            return {"ok": True, "action": "stopped"}

        if service is None or not service.is_started:
            try:
                service = BluetoothService(
                    settings,
                    _config_manager,
                    _env,
                    router=_router,
                )
                runtime_hooks.register(service)
                service.start(_shutdown)
                _maybe_start_supervisor(service)
                logger.info(
                    "Bluetooth arrancado en caliente (backend=%s, name=%s)",
                    service.backend.name,
                    settings.device_name,
                )
                return {"ok": True, "action": "started"}
            except Exception as exc:
                logger.exception("No se pudo arrancar Bluetooth en caliente")
                runtime_hooks.clear()
                return {"ok": False, "reason": str(exc), "action": "start_failed"}

        service.settings = settings
        try:
            service.restart(_shutdown)
            logger.info("Bluetooth reiniciado en caliente (name=%s)", settings.device_name)
            return {"ok": True, "action": "restarted"}
        except Exception as exc:
            logger.exception("Reinicio Bluetooth en caliente fallido")
            return {"ok": False, "reason": str(exc), "action": "restart_failed"}