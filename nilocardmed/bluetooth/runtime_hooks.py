"""Referencia al servicio BLE en ejecución (comandos HTTP/GATT)."""

from __future__ import annotations

import threading
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from nilocardmed.bluetooth.service import BluetoothService

_lock = threading.Lock()
_service: BluetoothService | None = None


def register(service: BluetoothService | None) -> None:
    global _service
    with _lock:
        _service = service


def clear() -> None:
    register(None)


def get_service() -> BluetoothService | None:
    with _lock:
        return _service


def is_service_running() -> bool:
    service = get_service()
    return bool(service and service.is_started)