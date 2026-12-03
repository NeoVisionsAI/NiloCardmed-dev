"""Push espontáneo de muestras BLE."""

from __future__ import annotations

from datetime import UTC, datetime
from pathlib import Path

from nilocardmed.bluetooth.backends import MockBluetoothBackend
from nilocardmed.bluetooth.capture_cache import CachedCapture
from nilocardmed.bluetooth.protocol import build_router
from nilocardmed.bluetooth.runtime_hooks import register, clear
from nilocardmed.bluetooth.sample_push import maybe_push_sample_ble, push_sample_cached
from nilocardmed.bluetooth.service import BluetoothService
from nilocardmed.config.manager import ConfigManager
from nilocardmed.config.models import AppConfig, BluetoothSettings, EnvironmentSettings, NiloNodeSettings


def test_push_sample_cached_mock_backend(tmp_path: Path) -> None:
    env = EnvironmentSettings().model_copy(update={"data_dir": tmp_path})
    config = AppConfig(
        bluetooth=BluetoothSettings(backend="mock"),
        nilo_node=NiloNodeSettings(ble_push_samples_enabled=True),
    )
    manager = ConfigManager(env)
    manager._config = config  # noqa: SLF001

    router = build_router(config.bluetooth, manager, env)
    service = BluetoothService(config.bluetooth, manager, env, router=router)
    register(service)

    backend = MockBluetoothBackend(config.bluetooth, router)
    service._backend = backend  # noqa: SLF001

    jpeg = tmp_path / "x.jpg"
    jpeg.write_bytes(b"\xff\xd8\xff" + b"x" * 500)

    cached = CachedCapture(
        capture_id="abc",
        device_path="/dev/video0",
        capture_path=str(jpeg),
        size_bytes=jpeg.stat().st_size,
        data=jpeg.read_bytes(),
        chunk_size=200,
    )
    assert push_sample_cached(cached, config.bluetooth)
    assert len(backend.pushed_frames) >= 3
    clear()


def test_maybe_push_skips_without_client(tmp_path: Path) -> None:
    clear()
    env = EnvironmentSettings().model_copy(update={"data_dir": tmp_path})
    config = AppConfig(
        nilo_node=NiloNodeSettings(ble_push_samples_enabled=True, ble_push_require_client=True),
    )
    jpeg = tmp_path / "y.jpg"
    jpeg.write_bytes(b"jpeg")
    assert not maybe_push_sample_ble(
        jpeg,
        datetime.now(tz=UTC),
        config,
    )