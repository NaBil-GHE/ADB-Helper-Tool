# ADB Helper Tool

> Made by **NABIL GHENISSA**

A portable cross-platform utility (**Windows** & **Linux / macOS**) for managing Android devices wirelessly via ADB and `scrcpy` — no manual commands needed.

## Features

| Option | Description |
|--------|-------------|
| **1** USB → TCP/IP | Switch a USB-connected device (`adb -d`) to wireless mode on port `55555`, auto-detects `wlan0` IP and connects |
| **2** Connect by IP | Connect directly by IP:Port or pick from **Recent Devices** history (`recent-devices.json`) |
| **3** QR Code Pairing | Fully automatic wireless pairing for Android 11+ with mDNS auto-discovery matched to the paired device IP |
| **4** List devices | Show all currently connected devices (`adb devices -l`) |
| **5** Disconnect all | Disconnect all wireless ADB connections |
| **6** Mirror screen | Stream or record the phone screen via `scrcpy` (with screen-off/awake, FPS, audio, and background launch) |
| **7** Device tools | Device info (model, Android, battery, IP), take screenshot (PNG), install APK, reboot, and restart ADB server |

> The main menu also displays a live status bar for `ADB`, `scrcpy`, and connected ready devices.

---

## Requirements

| Tool | Windows | Linux / macOS |
|------|---------|---------------|
| `adb` | Bundled in `scrcpy-win64-*` folder | Install via package manager (`android-tools-adb` / `brew install android-platform-tools`) |
| `scrcpy` | Place `scrcpy-win64-*` next to `adb-helper.exe` | Install via package manager (`sudo apt install scrcpy` / `brew install scrcpy`) |
| Python 3 | Required for QR code display and mDNS auto-discovery | Required for QR code, mDNS auto-discovery, and recent devices JSON |
| Python libs | `qrcode`, `zeroconf` — installed automatically on first use | `qrcode`, `zeroconf` — installed automatically on first use |

---

## Folder Structure

```
ADB-Helper-Tool/
├── adb-helper.exe          ← Run on Windows (CLI)
├── adb-helper.ps1          ← Windows PowerShell source
├── adb-helper.sh           ← Run on Linux / macOS (CLI)
├── adb-helper-gui.py       ← Native Desktop GUI (CustomTkinter)
├── requirements.txt        ← Python dependencies for GUI & QR pairing
├── build.ps1               ← Automated EXE build script (ps2exe)
├── .gitignore
└── scrcpy-win64-v3.x.x/
    ├── scrcpy.exe
    ├── adb.exe
    └── ...
```

> On Windows, `adb.exe` and `scrcpy.exe` are auto-detected from the `scrcpy-win64-*` subfolder — no need to add anything to the system PATH.

---

## Usage

### Desktop GUI (Windows / Linux / macOS)
**Option A — Standalone Binary (no Python required):**
Download `adb-helper-gui.exe` (Windows) or `adb-helper-gui-linux` (Linux) from the **GitHub Releases** page and run it directly.

**Option B — From Source (CustomTkinter):**
```bash
pip install -r requirements.txt
```
- **Windows (double-click, no console window)**: run `launch-gui.vbs`
- **Linux (Applications Menu shortcut)**: run `./install-linux-app.sh` once, then open **ADB Helper Workbench** directly from your app launcher
- **Linux / macOS (direct script)**: `./launch-gui.sh` or `python3 adb-helper-gui.py`
Features:
- Real PNG QR Code pairing with live mDNS discovery status
- Live connected devices bay & one-click Recent Connections
- Native file pickers for APK installation and Push/Pull file transfer
- Visual `scrcpy` preset switcher, inline screenshot preview, App Manager, and real-time Live Logcat stream
- Quick Remote: open URLs on phone, type/paste text directly, hardware keys (Back/Home/Recents/Vol/Power), and one-click ADB Shell

### Windows (CLI)
Double-click `adb-helper.exe` or run:
```powershell
.\adb-helper.ps1
```

### Linux / macOS
```bash
chmod +x adb-helper.sh
./adb-helper.sh
```

### Quick CLI Commands (No Menu)

Run actions directly from your terminal or shortcuts:

| Action | Linux / macOS | Windows (`ps1` or `exe`) |
|--------|---------------|--------------------------|
| Switch USB → Wi-Fi | `./adb-helper.sh --usb` | `.\adb-helper.ps1 -Usb` |
| Connect by IP:Port | `./adb-helper.sh --connect 192.168.1.5:5555` | `.\adb-helper.ps1 -Connect 192.168.1.5:5555` |
| Reconnect last device | `./adb-helper.sh --reconnect` | `.\adb-helper.ps1 -Reconnect` |
| QR Code pairing | `./adb-helper.sh --qr` | `.\adb-helper.ps1 -Qr` |
| List devices | `./adb-helper.sh --list` | `.\adb-helper.ps1 -List` |
| Disconnect all | `./adb-helper.sh --disconnect` | `.\adb-helper.ps1 -Disconnect` |
| Mirror screen | `./adb-helper.sh --mirror [quick\|perf\|screen-off\|record]` | `.\adb-helper.ps1 -Mirror [-Mode perf]` |
| Take screenshot | `./adb-helper.sh --screenshot` | `.\adb-helper.ps1 -Screenshot` |
| Device info | `./adb-helper.sh --info` | `.\adb-helper.ps1 -Info` |
| Show help | `./adb-helper.sh --help` | `.\adb-helper.ps1 -Help` |

### Option 1 — USB to Wireless
1. Connect phone via USB with **USB Debugging** enabled
2. Choose **[1]** — the tool detects the Wi-Fi IP (`wlan0`), switches the USB device to TCP/IP on port `55555`, and connects
3. Unplug the USB cable — device is now connected wirelessly and saved to Recent Devices

### Option 2 — Connect by IP (with Recent Devices)
1. Pick a previously connected device from the **Recent devices** list, or choose **[0]** to enter a new IP and port
2. Choose **[C]** anytime to clear the saved history

### Option 3 — QR Code Pairing (Android 11+)
1. On phone: Settings → Developer Options → Wireless Debugging → **Pair device with QR code**
2. Choose **[3]** and scan the QR code displayed in the terminal
3. Pairing and connecting happen **automatically**

### Option 6 — Mirror Screen (`scrcpy`)
After selecting a connected device, pick a launch mode:

| Mode | Description |
|------|-------------|
| **1** Quick launch | Full quality, no limits |
| **2** Performance | 1280p + 4 Mbps + 60fps — optimized for Wi-Fi |
| **3** Screen-off & Awake | Turns phone screen off while keeping device awake (`--turn-screen-off --stay-awake`) |
| **4** Record screen | Saves `screen_YYYYMMDD_HHmmss.mp4` in the tool folder |
| **5** Custom | Choose resolution, bitrate, max FPS, audio mute, screen-off, and recording file |

You can also choose to launch `scrcpy` in the **background** so the menu stays usable.

### Option 7 — Device Tools
- **[1] Device info** — Model, Android version & API level, battery percentage, screen resolution, and Wi-Fi IP
- **[2] Take screenshot** — Saves `screenshot_YYYYMMDD_HHmmss.png` in the tool folder
- **[3] Install APK** — Paste or drag & drop an APK path to install (`adb install -r`)
- **[4] File transfer** — Push files/folders to the phone (`/sdcard/Download/`) or pull files to PC
- **[5] App manager** — Search 3rd-party apps, clear data (`pm clear`), force-stop, or uninstall
- **[6] Live Logcat** — Stream device logs with optional keyword or tag:level filter (e.g. `*:E`)
- **[7] Reboot device** — Normal, Recovery, or Bootloader
- **[8] Restart ADB server** — Runs `adb kill-server` and `adb start-server`

---

## Building the Windows EXE

Run the included build script (automatically installs [ps2exe](https://github.com/MScholtes/PS2EXE) if missing):

```powershell
.\build.ps1
# or specify a custom version:
.\build.ps1 -Version "1.1.0.0"
```

### Automated Builds & Releases (GitHub Actions)
- **CI** (`.github/workflows/ci.yml`): Runs on every push/PR to `main` — validates `adb-helper.sh` and `adb-helper.ps1`, builds `adb-helper.exe`, and uploads it as a downloadable artifact.
- **Release** (`.github/workflows/release.yml`): Push a version tag to automatically build `adb-helper.exe` (CLI), `adb-helper-gui.exe` (Windows GUI), and `adb-helper-gui-linux` (Linux GUI) via PyInstaller and publish a GitHub Release:
  ```bash
  git tag v2.1.0
  git push origin v2.1.0
  ```

---

## Download scrcpy

https://github.com/Genymobile/scrcpy/releases/latest

On Windows, download `scrcpy-win64-vX.X.X.zip` and extract it next to `adb-helper.exe`.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `adb` not found | On Windows, ensure `scrcpy-win64-*` is next to the EXE. On Linux/macOS, install `adb` via your package manager |
| QR code shows `?` | Terminal doesn't support UTF-8 — run via `adb-helper.exe` or Windows Terminal, not legacy `cmd` |
| QR pairing timeout | Make sure phone and PC are on the **same Wi-Fi network** |
| Unauthorized device | Unlock your phone and accept the **Allow USB debugging** prompt |
| EXE blocked by Windows | Right-click → Properties → Unblock, or run `Set-ExecutionPolicy RemoteSigned` |
