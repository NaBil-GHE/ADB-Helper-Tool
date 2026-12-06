#!/usr/bin/env bash
# Installs "ADB Helper Workbench" into the Linux Applications menu (~/.local/share/applications)
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$HOME/.local/share/applications"
DESKTOP_FILE="$APP_DIR/adb-helper.desktop"
ICON_PATH="$SCRIPT_DIR/scrcpy-win64-v3.3.4/icon.png"

mkdir -p "$APP_DIR"
chmod +x "$SCRIPT_DIR/adb-helper-gui.py" "$SCRIPT_DIR/launch-gui.sh"

cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=ADB Helper Workbench
Comment=Manage Android devices wirelessly via ADB and scrcpy
Exec=python3 "$SCRIPT_DIR/adb-helper-gui.py"
Path=$SCRIPT_DIR
Icon=$ICON_PATH
Terminal=false
Categories=Development;Utility;
StartupNotify=true
EOF

chmod +x "$DESKTOP_FILE"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APP_DIR" 2>/dev/null || true

echo "[+] Installed desktop entry: $DESKTOP_FILE"
echo "    You can now launch 'ADB Helper Workbench' directly from your Applications menu!"
