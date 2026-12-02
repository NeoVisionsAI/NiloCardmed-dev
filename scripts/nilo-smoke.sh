#!/usr/bin/env bash
# Alias de nilo-launch.sh (compatibilidad).
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/nilo-launch.sh" "$@"