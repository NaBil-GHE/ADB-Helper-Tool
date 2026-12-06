#!/usr/bin/env bash
# Direct launcher for ADB Helper Workbench (Linux / macOS)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$SCRIPT_DIR/adb-helper-gui.py"
