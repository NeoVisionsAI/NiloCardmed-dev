"""Envío espontáneo de muestras JPEG al cliente BLE (Nilo-Node)."""

from __future__ import annotations

import logging
import threading
from datetime import datetime
from pathlib import Path
from uuid import uuid4

from nilocardmed.bluetooth.capture_cache import CachedCapture, CaptureCache
from nilocardmed.bluetooth.runtime_hooks import get_service
from nilocardmed.config.models import AppConfig, BluetoothSettings

logger = logging.getLogger(__name__)

_lock = threading.Lock()
_last_sample_cache = CaptureCache()


def last_sample_cache() -> CaptureCache:
    return _last_sample_cache


def maybe_push_sample_ble(
    image_path: Path,
    captured_at: datetime,
    config: AppConfig,
    *,
    device_path: str | None = None,
) -> bool:
    """Tras un ciclo de muestreo, empuja la imagen por notify si hay cliente BLE."""
    nn = config.nilo_node
    if not nn.ble_push_samples_enabled:
        return False
    if not config.bluetooth.enabled:
        return False

    service = get_service()
    if nn.ble_push_require_client:
        if service is None or not service.has_active_client():
            logger.debug("Push muestra BLE omitido: sin cliente GATT")
            return False

    try:
        data = image_path.read_bytes()
    except OSError as exc:
        logger.warning("No se pudo leer captura para BLE push: %s", exc)
        return False

    chunk_size = config.bluetooth.capture_chunk_size
    capture_id = uuid4().hex[:12]
    cached = CachedCapture(
        capture_id=capture_id,
        device_path=device_path or "",
        capture_path=str(image_path),
        size_bytes=len(data),
        data=data,
        chunk_size=chunk_size,
    )
    meta = cached.metadata()
    meta["captured_at"] = captured_at.isoformat()
    meta["kind"] = "sampler"

    with _lock:
        _last_sample_cache.store(cached)

    pushed = push_sample_cached(cached, config.bluetooth, extra_metadata=meta)
    if pushed:
        logger.info(
            "Muestra %s enviada por BLE (%d bytes, %d chunks)",
            capture_id,
            len(data),
            cached.total_chunks,
        )
    return pushed


def push_sample_cached(
    cached: CachedCapture,
    bt: BluetoothSettings,
    *,
    extra_metadata: dict | None = None,
) -> bool:
    service = get_service()
    if service is None:
        return False

    meta = extra_metadata or cached.metadata()
    meta_msg = {
        "ok": True,
        "cmd": "sample_push",
        "event": "metadata",
        "data": meta,
    }
    if not service.push_json_notify(meta_msg):
        return False

    for index in range(cached.total_chunks):
        chunk_msg = {
            "ok": True,
            "cmd": "sample_push",
            "event": "chunk",
            "data": cached.chunk(index),
        }
        if not service.push_json_notify(chunk_msg):
            logger.warning("Push BLE interrumpido en chunk %s", index)
            return False

    done_msg = {
        "ok": True,
        "cmd": "sample_push",
        "event": "complete",
        "data": {"capture_id": cached.capture_id, "total_chunks": cached.total_chunks},
    }
    return service.push_json_notify(done_msg)