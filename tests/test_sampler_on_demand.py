"""Muestreo bajo demanda (interval_seconds=0)."""

from __future__ import annotations

import threading
import time

from nilocardmed.config.manager import ConfigManager
from nilocardmed.config.models import (
    AppConfig,
    EnvironmentSettings,
    ResilienceSettings,
    SamplingSettings,
    WifiSettings,
)
from nilocardmed.sampler.engine import SamplerEngine
from nilocardmed.sampler.window import evaluate_window


def test_sampling_interval_zero_valid() -> None:
    s = SamplingSettings(interval_seconds=0)
    assert s.interval_seconds == 0


def test_window_active_with_zero_interval() -> None:
    s = SamplingSettings(interval_seconds=0, monitor_start=-1, monitor_end=-1)
    w = evaluate_window(s)
    assert w.active is True


def test_sampler_on_demand_does_not_capture_immediately(tmp_path) -> None:
    env = EnvironmentSettings().model_copy(update={"data_dir": tmp_path})
    config = AppConfig(
        sampling=SamplingSettings(interval_seconds=0, enabled=True, tick_sleep_seconds=0.1),
        wifi=WifiSettings(enabled=False),
        resilience=ResilienceSettings(
            enabled=False,
            pause_sampling_without_wifi=False,
            pause_sampling_without_camera=False,
        ),
    )
    manager = ConfigManager(env)
    manager.save(config)

    engine = SamplerEngine(manager, env)
    shutdown = threading.Event()

    def _run() -> None:
        engine.run(shutdown)

    t = threading.Thread(target=_run, daemon=True)
    t.start()
    time.sleep(0.3)
    shutdown.set()
    t.join(timeout=2)

    assert engine.state.stop_reason in (None, "shutdown")
    assert engine.state.cycles_total == 0