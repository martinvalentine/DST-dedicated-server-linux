#!/bin/bash
# Backward-compatible entry point for the Workshop repair utility.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/scripts/fix-steam-workshop.sh" "$@"
