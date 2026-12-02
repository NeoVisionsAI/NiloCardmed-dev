"""Contraseñas aceptadas para auth / comandos privilegiados."""

from __future__ import annotations

from nilocardmed.bluetooth.privileged import passwords_match
from nilocardmed.bluetooth.protocol import CommandContext


def accepted_auth_passwords(ctx: CommandContext) -> list[str]:
    config = ctx.config_manager.get()
    candidates: list[str] = []
    seen: set[str] = set()
    for raw in (
        config.bluetooth.password.get_secret_value(),
        (
            ctx.env.connection_password.get_secret_value()
            if ctx.env.connection_password is not None
            else None
        ),
    ):
        if raw and raw not in seen:
            seen.add(raw)
            candidates.append(raw)
    return candidates


def auth_password_valid(ctx: CommandContext, provided: str | None) -> bool:
    return any(
        passwords_match(str(provided) if provided is not None else None, expected)
        for expected in accepted_auth_passwords(ctx)
    )