#!/bin/bash
# Quick start: delegates to the manager's terminal start mode.
exec bash "$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)/dst-server-manager.sh" start-terminals "$@"
