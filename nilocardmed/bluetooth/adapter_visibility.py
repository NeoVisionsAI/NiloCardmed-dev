"""Mantiene el adaptador BlueZ en discoverable/pairable (24/7)."""

from __future__ import annotations

import logging
import re
import subprocess
from typing import Any

logger = logging.getLogger(__name__)

_SHOW_FIELD_RE = re.compile(r"^\s*([A-Za-z][A-Za-z ]*):\s*(.+)\s*$")


def _parse_bluetooth_show(text: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for line in text.splitlines():
        match = _SHOW_FIELD_RE.match(line)
        if not match:
            continue
        key = match.group(1).strip().lower().replace(" ", "_")
        fields[key] = match.group(2).strip()
    return fields


def read_adapter_state(*, timeout: float = 5.0) -> dict[str, str]:
    """Lee estado del adaptador por defecto vía ``bluetoothctl show``."""
    try:
        result = subprocess.run(
            ["bluetoothctl", "show"],
            check=False,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        logger.debug("No se pudo leer bluetoothctl show: %s", exc)
        return {}

    if result.returncode != 0 and not result.stdout.strip():
        logger.debug("bluetoothctl show falló: %s", result.stderr.strip())
        return {}

    return _parse_bluetooth_show(result.stdout)


def _run_bluetoothctl(*args: str, timeout: float = 5.0) -> bool:
    try:
        result = subprocess.run(
            ["bluetoothctl", *args],
            check=False,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        logger.debug("bluetoothctl %s: %s", " ".join(args), exc)
        return False
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        if detail:
            logger.debug("bluetoothctl %s falló: %s", " ".join(args), detail)
    return result.returncode == 0


def _set_discoverable_via_bluezero(adapter_address: str | None) -> None:
    if not adapter_address:
        return
    try:
        from bluezero import adapter as bz_adapter
    except ImportError:
        return

    try:
        dongle = bz_adapter.Adapter(adapter_address)
        if not dongle.powered:
            dongle.powered = True
        dongle.discoverable = True
    except Exception as exc:
        logger.debug("bluezero discoverable (%s): %s", adapter_address, exc)


def resolve_default_adapter_address(adapter_hint: str = "hci0") -> str | None:
    try:
        from bluezero import adapter as bz_adapter
    except ImportError:
        return None
    try:
        adapters = bz_adapter.list_adapters()
        if not adapters:
            return None
        for address in adapters:
            if bz_adapter.Adapter(address).name == adapter_hint:
                return address
        return adapters[0]
    except Exception as exc:
        logger.debug("No se pudo resolver adaptador BT: %s", exc)
        return None


def _set_alias_bluezero(
    name: str,
    *,
    adapter_address: str | None = None,
    adapter_hint: str = "hci0",
) -> bool:
    try:
        from bluezero import adapter as bz_adapter
    except ImportError:
        return False
    address = adapter_address or resolve_default_adapter_address(adapter_hint)
    if not address:
        return False
    try:
        dongle = bz_adapter.Adapter(address)
        if dongle.alias != name:
            dongle.alias = name
        logger.info("Alias BlueZ (D-Bus) → %s", name)
        return True
    except Exception as exc:
        logger.warning("No se pudo fijar alias vía bluezero: %s", exc)
        return False


def apply_bluetooth_adapter_name(
    name: str,
    *,
    adapter_address: str | None = None,
    adapter_hint: str = "hci0",
    timeout: float = 5.0,
) -> dict[str, Any]:
    """Fija el nombre visible (bluetoothctl + D-Bus), sin depender de sudo manual."""
    cleaned = (name or "").strip()
    if not cleaned:
        return {"ok": False, "reason": "empty_name", "name": name}

    ctl_ok = _run_bluetoothctl("system-alias", cleaned, timeout=timeout)
    dbus_ok = _set_alias_bluezero(
        cleaned,
        adapter_address=adapter_address,
        adapter_hint=adapter_hint,
    )
    ok = ctl_ok or dbus_ok
    if ok:
        logger.info(
            "Nombre visible aplicado: %r (bluetoothctl=%s, bluezero=%s)",
            cleaned,
            ctl_ok,
            dbus_ok,
        )
    else:
        logger.warning(
            "No se pudo aplicar nombre visible %r — revisa grupo 'bluetooth' "
            "o ejecuta: sudo bluetoothctl system-alias %r",
            cleaned,
            cleaned,
        )
    return {
        "ok": ok,
        "name": cleaned,
        "bluetoothctl": ctl_ok,
        "bluezero": dbus_ok,
    }


def set_adapter_system_alias(name: str, *, timeout: float = 5.0) -> bool:
    """Compatibilidad; usa apply_bluetooth_adapter_name."""
    return bool(apply_bluetooth_adapter_name(name, timeout=timeout).get("ok"))


def ensure_adapter_visibility(
    *,
    adapter_address: str | None = None,
    alias: str | None = None,
    require_powered: bool = True,
) -> dict[str, Any]:
    """Garantiza Powered/Discoverable/Pairable; reactiva si BlueZ los apagó.

    Returns:
        dict con ``ok``, ``changed``, ``state`` (antes/después).
    """
    before = read_adapter_state()
    changed = False

    if require_powered and before.get("powered") != "yes":
        if _run_bluetoothctl("power", "on"):
            changed = True
            logger.info("Adaptador Bluetooth encendido (estaba Powered=no)")

    if before.get("discoverable") != "yes":
        if _run_bluetoothctl("discoverable", "on"):
            changed = True
            logger.info("BlueZ discoverable reactivado (estaba off)")

    if before.get("pairable") != "yes":
        if _run_bluetoothctl("pairable", "on"):
            changed = True
            logger.info("BlueZ pairable reactivado (estaba off)")

    _set_discoverable_via_bluezero(adapter_address)

    after = read_adapter_state()
    ok = after.get("discoverable") == "yes" and after.get("pairable") == "yes"
    if alias:
        alias_ok = apply_bluetooth_adapter_name(alias, adapter_address=adapter_address).get("ok")
        ok = ok and alias_ok
    if require_powered:
        ok = ok and after.get("powered") == "yes"

    if changed and ok:
        from nilocardmed.operations_log import trace_system

        trace_system(
            event="bluetooth_discoverable_restored",
            detail="Discoverable/pairable restaurados",
            discoverable=after.get("discoverable"),
            pairable=after.get("pairable"),
        )

    return {"ok": ok, "changed": changed, "before": before, "after": after}
