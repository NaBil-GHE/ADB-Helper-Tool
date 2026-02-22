# ADB Helper Tool

> Made by **NABIL GHENISSA**

A portable Windows utility for managing Android devices wirelessly via ADB — no manual commands needed.

## Features

| Option | Description |
|--------|-------------|
| **1** USB → TCP/IP | Switch a USB-connected device to wireless mode on port `55555`, auto-detects IP and connects |
| **2** Connect by IP | Manually enter IP and port to connect directly |
| **3** QR Code Pairing | Fully automatic wireless pairing for Android 11+ — no IP or port typing required |
| **4** List devices | Show all currently connected devices |
| **5** Disconnect all | Disconnect all wireless ADB connections |
| **6** Mirror screen | Stream the phone screen to PC via scrcpy |

---

## Requirements

| Tool | Notes |
|------|-------|
| `adb` | Included in the bundled `scrcpy-win64-*` folder — no separate install needed |
| `scrcpy` | Place the `scrcpy-win64-*` folder next to `adb-helper.exe` |
| Python 3 | Required for QR code display and mDNS auto-discovery |
| Python libs | `qrcode`, `zeroconf` — installed automatically on first use |

---

## Folder Structure

```
Adb Dev\
├── adb-helper.exe          ← Run this
├── adb-helper.ps1          ← Source script
└── scrcpy-win64-v3.x.x\
    ├── scrcpy.exe
    ├── adb.exe
    └── ...
```

> `adb.exe` and `scrcpy.exe` are auto-detected from the `scrcpy-win64-*` subfolder.  
> No need to add anything to the system PATH.

---

## Usage

### Option 1 — USB to Wireless
1. Connect phone via USB with **USB Debugging** enabled
2. Run `adb-helper.exe` → choose **[1]**
3. Unplug the USB cable — device is now connected wirelessly

### Option 2 — Connect by IP
1. Make sure phone and PC are on the same Wi-Fi
2. On phone: Settings → Developer Options → Wireless Debugging → note the IP and port
3. Run `adb-helper.exe` → choose **[2]** → enter IP and port

### Option 3 — QR Code Pairing (Android 11+)
1. On phone: Settings → Developer Options → Wireless Debugging → **Pair device with QR code**
2. Run `adb-helper.exe` → choose **[3]**
3. Scan the QR code displayed in the terminal
4. Everything else (pairing + connecting) happens **automatically**

### Option 6 — Mirror Screen
After connecting the device, choose **[6]** and pick a launch mode:

| Mode | Description |
|------|-------------|
| **1** Quick launch | Full quality, no limits |
| **2** Performance | 1280p + 4 Mbps — optimized for Wi-Fi |
| **3** Record screen | Saves `screen_YYYYMMDD_HHmmss.mp4` in current folder |
| **4** Custom | Choose resolution, bitrate, and output file manually |

---

## Building the EXE

Requires the [ps2exe](https://github.com/MScholtes/PS2EXE) PowerShell module:

```powershell
Install-Module -Name ps2exe -Scope CurrentUser -Force

Invoke-PS2EXE -InputFile "adb-helper.ps1" `
              -OutputFile "adb-helper.exe" `
              -Title "ADB Helper Tool" `
              -Version "1.0.6.0"
```

---

## Download scrcpy

https://github.com/Genymobile/scrcpy/releases/latest

Download the `scrcpy-win64-vX.X.X.zip`, extract it next to `adb-helper.exe`, and you're done.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `adb` not found | Make sure the `scrcpy-win64-*` folder is next to the EXE |
| QR code shows `?` | Terminal doesn't support UTF-8 — run via `adb-helper.exe` directly, not from a legacy `cmd` window |
| QR pairing timeout | Make sure phone and PC are on the **same Wi-Fi network** |
| scrcpy not found | Extract the scrcpy zip next to `adb-helper.exe` |
| EXE blocked by Windows | Right-click → Properties → Unblock, or run `Set-ExecutionPolicy RemoteSigned` |
