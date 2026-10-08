"""Detección de enlace a Nilo-Node y comprobación HTTP /health."""

from __future__ import annotations

import logging
from typing import Any
from urllib.parse import urljoin

import httpx

from nilocardmed.config.models import NiloNodeSettings

logger = logging.getLogger(__name__)


def is_nilo_node_ssid(ssid: str | None) -> bool:
    if not ssid or not str(ssid).strip():
        return False
    normalized = str(ssid).lower()
    return "nilo" in normalized and "node" in normalized


def resolve_health_url(
    *,
    settings: NiloNodeSettings,
    gateway: str | None,
) -> str | None:
    if settings.health_base_url:
        base = settings.health_base_url.rstrip("/")
        path = settings.health_path if settings.health_path.startswith("/") else f"/{settings.health_path}"
        if path == "/" or base.endswith(path):
            return base
        return f"{base}{path}"

    if not gateway:
        return None
    base = f"http://{gateway}".rstrip("/")
    path = settings.health_path if settings.health_path.startswith("/") else f"/{settings.health_path}"
    return urljoin(f"{base}/", path.lstrip("/"))


def build_nilo_node_status(
    wifi: dict[str, Any],
    settings: NiloNodeSettings,
) -> dict[str, Any]:
    ssid = wifi.get("ssid")
    on_nilo_node = bool(wifi.get("connected")) and is_nilo_node_ssid(ssid)
    health_url = resolve_health_url(settings=settings, gateway=wifi.get("gateway")) if on_nilo_node else None
    return {
        "connected": on_nilo_node,
        "ssid": ssid,
        "health_url": health_url,
        "health_path": settings.health_path,
    }


def check_nilo_node_health(
    health_url: str,
    *,
    timeout_seconds: int = 8,
) -> dict[str, Any]:
    try:
        response = httpx.get(
            health_url,
            timeout=timeout_seconds,
            follow_redirects=True,
        )
        ok = response.status_code in (200, 204)
        return {
            "ok": ok,
            "status_code": response.status_code,
            "health_url": health_url,
        }
    except httpx.HTTPError as exc:
        logger.warning("Health Nilo-Node falló (%s): %s", health_url, exc)
        return {
            "ok": False,
            "error": str(exc),
            "health_url": health_url,
        }
