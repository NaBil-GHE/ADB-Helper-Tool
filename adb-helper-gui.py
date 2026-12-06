#!/usr/bin/env python3
"""
ADB Helper Tool — Native Desktop GUI (CustomTkinter)
Cross-platform hardware-bench desktop application for Windows, Linux, and macOS.
"""

import base64
import io
import json
import os
import platform
import random
import re
import shutil
import socket
import string
import subprocess
import sys
import threading
import time
import tkinter as tk
from datetime import datetime
from pathlib import Path
from tkinter import filedialog, messagebox

try:
    import customtkinter as ctk
except ImportError:
    print("CustomTkinter is required. Install dependencies with:")
    print("  pip install -r requirements.txt")
    sys.exit(1)

try:
    from PIL import Image
except ImportError:
    Image = None

if getattr(sys, "frozen", False):
    SCRIPT_DIR = Path(sys.executable).resolve().parent
else:
    SCRIPT_DIR = Path(__file__).resolve().parent
RECENT_FILE = SCRIPT_DIR / "recent-devices.json"
IS_WINDOWS = platform.system() == "Windows"

# ------------------------------------------------------------------
# Hardware Bench Design Tokens
# ------------------------------------------------------------------
COLORS = {
    "chassis": "#E8E7E3",
    "panel": "#F6F5F2",
    "well": "#DCDAD4",
    "well_dark": "#181A1D",
    "border": "#CCC9C1",
    "border_strong": "#B5B1A7",
    "ink": "#1A1C1E",
    "ink_secondary": "#5A5E63",
    "ink_muted": "#767A80",
    "cobalt": "#1E56D9",
    "cobalt_hover": "#1746B5",
    "cobalt_tint": "#EDF2FC",
    "forest": "#1C7C54",
    "forest_bg": "#EBF5F0",
    "amber": "#C96B16",
    "crimson": "#B8332A",
    "crimson_bg": "#FBECEB",
    "white": "#FFFFFF",
}

UI_FONT = "Space Grotesk" if platform.system() != "Windows" else "Segoe UI"
MONO_FONT = "JetBrains Mono" if platform.system() != "Windows" else "Consolas"


# ------------------------------------------------------------------
# Tool Discovery & ADB Helpers
# ------------------------------------------------------------------
def resolve_binaries():
    adb_bin = shutil.which("adb")
    scrcpy_bin = shutil.which("scrcpy")

    if IS_WINDOWS:
        candidates = sorted(
            [p for p in SCRIPT_DIR.iterdir() if p.is_dir() and p.name.lower().startswith("scrcpy")],
            key=lambda p: p.name,
            reverse=True,
        )
        if candidates:
            local_scrcpy = candidates[0] / "scrcpy.exe"
            local_adb = candidates[0] / "adb.exe"
            if local_scrcpy.exists():
                scrcpy_bin = str(local_scrcpy)
            if local_adb.exists() and not adb_bin:
                adb_bin = str(local_adb)
            folder = str(candidates[0])
            if folder not in os.environ.get("PATH", ""):
                os.environ["PATH"] = folder + os.pathsep + os.environ.get("PATH", "")

    return adb_bin, scrcpy_bin


ADB_BIN, SCRCPY_BIN = resolve_binaries()


def run_adb(args, timeout=20):
    if not ADB_BIN:
        return 1, "", "ADB executable not found. Place scrcpy-win64-* next to this tool or install adb."
    creationflags = subprocess.CREATE_NO_WINDOW if IS_WINDOWS else 0
    try:
        proc = subprocess.run(
            [ADB_BIN, *args],
            capture_output=True,
            text=True,
            timeout=timeout,
            creationflags=creationflags,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except subprocess.TimeoutExpired:
        return 1, "", f"ADB command timed out after {timeout}s."
    except Exception as exc:
        return 1, "", str(exc)


def load_recent_devices():
    if not RECENT_FILE.exists():
        return []
    try:
        data = json.loads(RECENT_FILE.read_text(encoding="utf-8"))
        if isinstance(data, list):
            return [x for x in data if isinstance(x, dict) and x.get("endpoint")]
    except Exception:
        pass
    return []


def save_recent_device(endpoint: str):
    endpoint = endpoint.strip()
    if not endpoint:
        return
    items = [x for x in load_recent_devices() if x.get("endpoint") != endpoint]
    items.insert(0, {"endpoint": endpoint, "lastUsed": datetime.now().strftime("%Y-%m-%d %H:%M")})
    try:
        RECENT_FILE.write_text(json.dumps(items[:10], indent=2), encoding="utf-8")
    except Exception:
        pass


def get_devices():
    code, out, err = run_adb(["devices", "-l"], timeout=8)
    if code != 0:
        return [], err
    devices = []
    for line in out.splitlines()[1:]:
        line = line.strip()
        if not line or line.startswith("*"):
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        serial, state = parts[0], parts[1]
        if "_adb-tls" in serial:
            continue
        meta = {}
        for token in parts[2:]:
            if ":" in token:
                k, v = token.split(":", 1)
                meta[k] = v
        devices.append({
            "serial": serial,
            "state": state,
            "model": meta.get("model", "").replace("_", " "),
            "transport": "Wi-Fi" if ":" in serial else "USB",
        })
    return devices, ""


def mdns_discover(target_name: str, service_type: str, target_ip: str = "", timeout_sec: float = 60.0):
    """Discover ADB wireless service using built-in `adb mdns services` (fast & reliable on Linux/Win/macOS),
    falling back to Python zeroconf only if `adb mdns services` is unsupported."""
    short_type = service_type.replace(".local.", "").rstrip(".")
    run_adb(["start-server"], timeout=8)

    # Probe whether `adb mdns services` works
    probe_code, _, _ = run_adb(["mdns", "services"], timeout=5)
    if probe_code == 0:
        deadline = time.time() + timeout_sec
        while time.time() < deadline:
            code, out, _ = run_adb(["mdns", "services"], timeout=5)
            if code == 0:
                for line in out.splitlines():
                    line = line.strip()
                    if not line or line.lower().startswith("list of"):
                        continue
                    parts = line.split()
                    if len(parts) < 3:
                        continue
                    inst_name, svc_t, endpoint = parts[0], parts[1], parts[2]
                    if short_type not in svc_t:
                        continue
                    if target_name != "*" and target_name not in inst_name:
                        continue
                    if target_ip and not endpoint.startswith(target_ip + ":"):
                        continue
                    return endpoint, ""
            time.sleep(0.5)
        return None, "Discovery timed out. Ensure phone and PC are on the same Wi-Fi network."

    # Fallback: Python zeroconf
    try:
        from zeroconf import ServiceBrowser, Zeroconf
    except ImportError:
        return None, "ADB mDNS unavailable and Python 'zeroconf' library is missing."

    result = {}

    class Listener:
        def _inspect(self, zc, svc_type, name):
            info = zc.get_service_info(svc_type, name)
            if info and (target_name == "*" or target_name in name):
                addrs = [socket.inet_ntoa(a) for a in info.addresses if len(a) == 4]
                for addr in addrs:
                    if not target_ip or addr == target_ip:
                        result["ip"] = addr
                        result["port"] = info.port
                        return

        def add_service(self, zc, svc_type, name):
            self._inspect(zc, svc_type, name)

        def update_service(self, zc, svc_type, name):
            self._inspect(zc, svc_type, name)

        def remove_service(self, *a):
            pass

    zc = Zeroconf()
    ServiceBrowser(zc, service_type, Listener())
    steps = int(timeout_sec / 0.2)
    try:
        for _ in range(steps):
            if result:
                return f"{result['ip']}:{result['port']}", ""
            time.sleep(0.2)
    finally:
        zc.close()
    return None, "Discovery timed out. Ensure phone and PC are on the same Wi-Fi network."


# ------------------------------------------------------------------
# Main Application Window
# ------------------------------------------------------------------
class AdbHelperApp(ctk.CTk):
    def __init__(self):
        super().__init__()
        ctk.set_appearance_mode("light")

        self.title("ADB Helper Workbench")
        self.geometry("1120x740")
        self.minsize(920, 620)
        self.configure(fg_color=COLORS["chassis"])

        self.devices = []
        self.selected_serial = ""
        self.qr_session_id = 0
        self.qr_img_ref = None
        self.shot_img_ref = None
        self.logcat_running = False
        self.logcat_proc = None

        self.grid_columnconfigure(0, weight=0, minsize=272)
        self.grid_columnconfigure(1, weight=1)
        self.grid_rowconfigure(0, weight=1)

        self._build_rail()
        self._build_stage()

        self.refresh_status()
        self.after(5000, self._poll_devices)
        self.protocol("WM_DELETE_WINDOW", self._on_close)

    # --------------------------------------------------------------
    # Left Device Bay Rail
    # --------------------------------------------------------------
    def _build_rail(self):
        rail = ctk.CTkFrame(
            self,
            fg_color=COLORS["panel"],
            corner_radius=0,
            border_width=1,
            border_color=COLORS["border"],
            width=272,
        )
        rail.grid(row=0, column=0, sticky="nsew")
        rail.grid_propagate(False)
        rail.grid_rowconfigure(2, weight=1)
        rail.grid_rowconfigure(5, weight=1)
        rail.grid_columnconfigure(0, weight=1)

        # Brand Header
        brand = ctk.CTkFrame(rail, fg_color="transparent")
        brand.grid(row=0, column=0, sticky="ew", padx=16, pady=(18, 12))
        badge = ctk.CTkFrame(brand, fg_color=COLORS["ink"], width=34, height=34, corner_radius=6)
        badge.pack(side="left")
        badge.pack_propagate(False)
        ctk.CTkLabel(badge, text="ADB", text_color=COLORS["white"], font=(MONO_FONT, 11, "bold")).pack(expand=True)

        titles = ctk.CTkFrame(brand, fg_color="transparent")
        titles.pack(side="left", padx=(10, 0))
        ctk.CTkLabel(titles, text="ADB Helper", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(anchor="w")
        ctk.CTkLabel(titles, text="Wireless bridge", text_color=COLORS["ink_secondary"], font=(UI_FONT, 12)).pack(anchor="w")

        # Connected Devices Header
        dev_head = ctk.CTkFrame(rail, fg_color="transparent")
        dev_head.grid(row=1, column=0, sticky="ew", padx=16, pady=(6, 4))
        ctk.CTkLabel(dev_head, text="Connected devices", text_color=COLORS["ink_secondary"], font=(UI_FONT, 13, "bold")).pack(side="left")
        ctk.CTkButton(
            dev_head, text="Refresh", width=62, height=26, corner_radius=6,
            fg_color="transparent", hover_color=COLORS["chassis"],
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12),
            command=self.refresh_status,
        ).pack(side="right")

        self.device_list_frame = ctk.CTkScrollableFrame(rail, fg_color="transparent", corner_radius=0)
        self.device_list_frame.grid(row=2, column=0, sticky="nsew", padx=10, pady=(0, 6))
        self.device_list_frame.grid_columnconfigure(0, weight=1)

        ctk.CTkButton(
            rail, text="Disconnect wireless", height=34, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"],
            border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 13, "bold"),
            command=self._disconnect_all,
        ).grid(row=3, column=0, sticky="ew", padx=16, pady=(0, 14))

        # Recent Devices Header
        rec_head = ctk.CTkFrame(rail, fg_color="transparent")
        rec_head.grid(row=4, column=0, sticky="ew", padx=16, pady=(4, 4))
        ctk.CTkLabel(rec_head, text="Recent connections", text_color=COLORS["ink_secondary"], font=(UI_FONT, 13, "bold")).pack(side="left")
        self.btn_clear_recent = ctk.CTkButton(
            rec_head, text="Clear", width=48, height=24, corner_radius=6,
            fg_color="transparent", hover_color=COLORS["chassis"],
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12),
            command=self._clear_recent,
        )
        self.btn_clear_recent.pack(side="right")

        self.recent_list_frame = ctk.CTkScrollableFrame(rail, fg_color="transparent", corner_radius=0)
        self.recent_list_frame.grid(row=5, column=0, sticky="nsew", padx=10, pady=(0, 8))
        self.recent_list_frame.grid_columnconfigure(0, weight=1)

        # Readiness Footer
        footer = ctk.CTkFrame(rail, fg_color=COLORS["chassis"], corner_radius=6, border_width=1, border_color=COLORS["border"])
        footer.grid(row=6, column=0, sticky="ew", padx=16, pady=(4, 16))
        self._add_readiness_row(footer, "ADB bridge", bool(ADB_BIN))
        self._add_readiness_row(footer, "scrcpy engine", bool(SCRCPY_BIN))

    def _add_readiness_row(self, parent, label, ok):
        row = ctk.CTkFrame(parent, fg_color="transparent")
        row.pack(fill="x", padx=10, pady=5)
        ctk.CTkLabel(row, text=label, text_color=COLORS["ink_secondary"], font=(UI_FONT, 12)).pack(side="left")
        ctk.CTkLabel(
            row,
            text="Ready" if ok else "Missing",
            text_color=COLORS["forest"] if ok else COLORS["crimson"],
            font=(UI_FONT, 12, "bold"),
        ).pack(side="right")

    # --------------------------------------------------------------
    # Right Instrument Stage
    # --------------------------------------------------------------
    def _build_stage(self):
        stage = ctk.CTkFrame(self, fg_color=COLORS["chassis"], corner_radius=0)
        stage.grid(row=0, column=1, sticky="nsew", padx=22, pady=18)
        stage.grid_columnconfigure(0, weight=1)
        stage.grid_rowconfigure(2, weight=1)

        # Segmented Mode Bar
        self.mode_bar = ctk.CTkSegmentedButton(
            stage,
            values=["Connect & Pair", "Screen Mirror", "Device Tools", "Live Logcat"],
            command=self._switch_tab,
            height=36,
            corner_radius=8,
            fg_color=COLORS["well"],
            selected_color=COLORS["panel"],
            selected_hover_color=COLORS["panel"],
            unselected_color=COLORS["well"],
            unselected_hover_color=COLORS["chassis"],
            text_color=COLORS["ink"],
            font=(UI_FONT, 13, "bold"),
        )
        self.mode_bar.set("Connect & Pair")
        self.mode_bar.grid(row=0, column=0, sticky="w", pady=(0, 12))

        # Status Banner
        self.banner = ctk.CTkLabel(
            stage,
            text="",
            anchor="w",
            corner_radius=6,
            padx=12,
            pady=8,
            font=(UI_FONT, 13),
            fg_color=COLORS["panel"],
            text_color=COLORS["ink"],
        )
        self.banner.grid(row=1, column=0, sticky="ew", pady=(0, 12))
        self.banner.grid_remove()

        # Tab Container
        self.tab_container = ctk.CTkFrame(stage, fg_color="transparent")
        self.tab_container.grid(row=2, column=0, sticky="nsew")
        self.tab_container.grid_columnconfigure(0, weight=1)
        self.tab_container.grid_rowconfigure(0, weight=1)

        self.tabs = {}
        self._build_tab_connect()
        self._build_tab_mirror()
        self._build_tab_tools()
        self._build_tab_logcat()
        self._switch_tab("Connect & Pair")

    def _plate(self, parent):
        return ctk.CTkFrame(
            parent,
            fg_color=COLORS["panel"],
            corner_radius=10,
            border_width=1,
            border_color=COLORS["border"],
        )

    def _switch_tab(self, name):
        for k, frame in self.tabs.items():
            if k == name:
                frame.grid(row=0, column=0, sticky="nsew")
            else:
                frame.grid_forget()

    def show_banner(self, text, kind="ok"):
        bg = COLORS["forest_bg"] if kind == "ok" else COLORS["crimson_bg"]
        fg = COLORS["forest"] if kind == "ok" else COLORS["crimson"]
        self.banner.configure(text=text, fg_color=bg, text_color=fg)
        self.banner.grid()

    # --------------------------------------------------------------
    # Tab 1: Connect & Pair
    # --------------------------------------------------------------
    def _build_tab_connect(self):
        tab = ctk.CTkFrame(self.tab_container, fg_color="transparent")
        tab.grid_columnconfigure(0, weight=12)
        tab.grid_columnconfigure(1, weight=10)
        tab.grid_rowconfigure(0, weight=1)
        self.tabs["Connect & Pair"] = tab

        # Left Plate: Focal Recessed QR Optical Well
        qr_plate = self._plate(tab)
        qr_plate.grid(row=0, column=0, sticky="nsew", padx=(0, 14))
        qr_plate.grid_columnconfigure(0, weight=1)
        qr_plate.grid_rowconfigure(2, weight=1)

        head = ctk.CTkFrame(qr_plate, fg_color="transparent")
        head.grid(row=0, column=0, sticky="ew", padx=18, pady=(16, 4))
        ctk.CTkLabel(head, text="Wireless QR pairing", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(side="left")
        self.qr_pill = ctk.CTkLabel(
            head, text="Idle", corner_radius=99, padx=10, pady=3,
            fg_color=COLORS["well"], text_color=COLORS["ink_secondary"], font=(UI_FONT, 12, "bold"),
        )
        self.qr_pill.pack(side="right")

        ctk.CTkLabel(
            qr_plate,
            text="On your phone open Developer Options, Wireless Debugging, then Pair device with QR code.",
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5), wraplength=380, justify="left", anchor="w",
        ).grid(row=1, column=0, sticky="ew", padx=18, pady=(0, 10))

        self.qr_well = ctk.CTkFrame(
            qr_plate, fg_color=COLORS["well"], corner_radius=6, border_width=1, border_color=COLORS["border_strong"],
        )
        self.qr_well.grid(row=2, column=0, sticky="nsew", padx=18, pady=4)
        self.qr_well.grid_columnconfigure(0, weight=1)
        self.qr_well.grid_rowconfigure(0, weight=1)

        self.qr_display = ctk.CTkLabel(
            self.qr_well,
            text="Generate a one-time pairing QR code\nto discover and connect automatically.",
            text_color=COLORS["ink_secondary"],
            font=(UI_FONT, 13),
        )
        self.qr_display.grid(row=0, column=0, padx=16, pady=16)

        self.qr_canvas = tk.Canvas(
            self.qr_well,
            width=228,
            height=228,
            bg="#FFFFFF",
            highlightthickness=1,
            highlightbackground=COLORS["border"],
        )

        self.qr_msg_label = ctk.CTkLabel(qr_plate, text="", text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5), wraplength=380, justify="left", anchor="w")
        self.qr_msg_label.grid(row=3, column=0, sticky="ew", padx=18, pady=(8, 4))

        self.btn_qr_start = ctk.CTkButton(
            qr_plate, text="Generate pairing QR", height=38, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 13, "bold"),
            command=self._start_qr_pairing,
        )
        self.btn_qr_start.grid(row=4, column=0, sticky="w", padx=18, pady=(6, 18))

        # Right Column: USB-to-Wireless + Connect by IP
        right_col = ctk.CTkFrame(tab, fg_color="transparent")
        right_col.grid(row=0, column=1, sticky="nsew")
        right_col.grid_columnconfigure(0, weight=1)

        usb_plate = self._plate(right_col)
        usb_plate.grid(row=0, column=0, sticky="ew", pady=(0, 14))
        ctk.CTkLabel(usb_plate, text="USB to wireless", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(anchor="w", padx=18, pady=(16, 4))
        ctk.CTkLabel(
            usb_plate,
            text="Plug in one phone with USB Debugging enabled. Switches it to port 55555 and connects over Wi-Fi.",
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5), wraplength=320, justify="left",
        ).pack(anchor="w", padx=18, pady=(0, 12))
        self.btn_usb = ctk.CTkButton(
            usb_plate, text="Switch USB to wireless", height=36, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 13, "bold"),
            command=self._usb_to_wireless,
        )
        self.btn_usb.pack(anchor="w", padx=18, pady=(0, 16))

        ip_plate = self._plate(right_col)
        ip_plate.grid(row=1, column=0, sticky="ew")
        ctk.CTkLabel(ip_plate, text="Connect by IP address", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(anchor="w", padx=18, pady=(16, 4))
        ctk.CTkLabel(
            ip_plate,
            text="Enter the IP and port shown in Wireless Debugging.",
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5),
        ).pack(anchor="w", padx=18, pady=(0, 10))

        row = ctk.CTkFrame(ip_plate, fg_color="transparent")
        row.pack(fill="x", padx=18, pady=(0, 12))
        self.entry_ip = ctk.CTkEntry(row, placeholder_text="192.168.1.42", height=36, fg_color=COLORS["white"], border_color=COLORS["border_strong"], text_color=COLORS["ink"], font=(MONO_FONT, 13))
        self.entry_ip.pack(side="left", fill="x", expand=True, padx=(0, 8))
        self.entry_port = ctk.CTkEntry(row, width=84, height=36, fg_color=COLORS["white"], border_color=COLORS["border_strong"], text_color=COLORS["ink"], font=(MONO_FONT, 13))
        self.entry_port.insert(0, "5555")
        self.entry_port.pack(side="right")

        ctk.CTkButton(
            ip_plate, text="Connect device", height=36, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"],
            border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 13, "bold"),
            command=self._connect_manual_ip,
        ).pack(anchor="w", padx=18, pady=(0, 18))

    # --------------------------------------------------------------
    # Tab 2: Screen Mirror (scrcpy)
    # --------------------------------------------------------------
    def _build_tab_mirror(self):
        tab = ctk.CTkFrame(self.tab_container, fg_color="transparent")
        tab.grid_columnconfigure(0, weight=1)
        self.tabs["Screen Mirror"] = tab

        plate = self._plate(tab)
        plate.grid(row=0, column=0, sticky="ew")

        head = ctk.CTkFrame(plate, fg_color="transparent")
        head.pack(fill="x", padx=20, pady=(18, 4))
        ctk.CTkLabel(head, text="Mirror phone screen", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(side="left")
        self.mirror_target_lbl = ctk.CTkLabel(
            head, text="No device selected", corner_radius=6, padx=10, pady=4,
            fg_color=COLORS["well"], text_color=COLORS["ink_secondary"], font=(MONO_FONT, 12),
        )
        self.mirror_target_lbl.pack(side="right")

        ctk.CTkLabel(
            plate,
            text="Launches scrcpy in its own window for the device selected in the left bay.",
            text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5),
        ).pack(anchor="w", padx=20, pady=(0, 14))

        self.mirror_preset = tk.StringVar(value="quick")
        presets = [
            ("quick", "Full quality — native resolution and default bitrate"),
            ("perf", "Wi-Fi performance — 1280p, 4 Mbps, capped at 60 fps"),
            ("screen-off", "Screen off & awake — turns phone display off while mirroring"),
            ("record", "Record video — saves MP4 directly in the tool folder"),
            ("custom", "Custom parameters — set resolution, bitrate, FPS, and audio"),
        ]
        for val, label in presets:
            ctk.CTkRadioButton(
                plate, text=label, variable=self.mirror_preset, value=val,
                fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
                text_color=COLORS["ink"], font=(UI_FONT, 13),
                command=self._toggle_custom_mirror,
            ).pack(anchor="w", padx=22, pady=5)

        self.custom_mirror_frame = ctk.CTkFrame(plate, fg_color=COLORS["chassis"], corner_radius=8, border_width=1, border_color=COLORS["border"])
        r1 = ctk.CTkFrame(self.custom_mirror_frame, fg_color="transparent")
        r1.pack(fill="x", padx=12, pady=(12, 8))
        self.entry_m_size = ctk.CTkEntry(r1, placeholder_text="Max size (1280)", width=150, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_m_size.pack(side="left", padx=(0, 8))
        self.entry_m_bit = ctk.CTkEntry(r1, placeholder_text="Bitrate (8M)", width=140, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_m_bit.pack(side="left", padx=(0, 8))
        self.entry_m_fps = ctk.CTkEntry(r1, placeholder_text="Max FPS (60)", width=130, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_m_fps.pack(side="left")

        r2 = ctk.CTkFrame(self.custom_mirror_frame, fg_color="transparent")
        r2.pack(fill="x", padx=12, pady=(0, 12))
        self.chk_no_audio = ctk.CTkCheckBox(r2, text="Disable audio", fg_color=COLORS["cobalt"], text_color=COLORS["ink"], font=(UI_FONT, 12.5))
        self.chk_no_audio.pack(side="left", padx=(0, 16))
        self.chk_scr_off = ctk.CTkCheckBox(r2, text="Turn screen off & stay awake", fg_color=COLORS["cobalt"], text_color=COLORS["ink"], font=(UI_FONT, 12.5))
        self.chk_scr_off.pack(side="left")

        ctk.CTkButton(
            plate, text="Start mirroring", height=38, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 13, "bold"),
            command=self._launch_mirror,
        ).pack(anchor="w", padx=20, pady=(16, 20))

    def _toggle_custom_mirror(self):
        if self.mirror_preset.get() == "custom":
            self.custom_mirror_frame.pack(fill="x", padx=20, pady=(10, 0))
        else:
            self.custom_mirror_frame.pack_forget()

    # --------------------------------------------------------------
    # Tab 3: Device Tools
    # --------------------------------------------------------------
    def _build_tab_tools(self):
        tab = ctk.CTkScrollableFrame(self.tab_container, fg_color="transparent")
        tab.grid_columnconfigure(0, weight=1)
        tab.grid_columnconfigure(1, weight=1)
        self.tabs["Device Tools"] = tab

        # Telemetry
        info_plate = self._plate(tab)
        info_plate.grid(row=0, column=0, sticky="nsew", padx=(0, 10), pady=(0, 12))
        ih = ctk.CTkFrame(info_plate, fg_color="transparent")
        ih.pack(fill="x", padx=16, pady=(14, 8))
        ctk.CTkLabel(ih, text="Device telemetry", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(side="left")
        ctk.CTkButton(
            ih, text="Read info", width=86, height=28, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 12, "bold"), command=self._load_device_info,
        ).pack(side="right")

        self.info_labels = {}
        for key, title in [("model", "Model"), ("android", "Android"), ("battery", "Battery"), ("res", "Resolution"), ("ip", "Wi-Fi IP")]:
            r = ctk.CTkFrame(info_plate, fg_color="transparent")
            r.pack(fill="x", padx=16, pady=3)
            ctk.CTkLabel(r, text=title, text_color=COLORS["ink_secondary"], font=(UI_FONT, 12.5)).pack(side="left")
            lbl = ctk.CTkLabel(r, text="—", text_color=COLORS["ink"], font=(MONO_FONT if key == "ip" else UI_FONT, 12.5, "bold"))
            lbl.pack(side="right")
            self.info_labels[key] = lbl
        ctk.CTkFrame(info_plate, fg_color="transparent", height=8).pack()

        # Screenshot
        shot_plate = self._plate(tab)
        shot_plate.grid(row=0, column=1, sticky="nsew", padx=(10, 0), pady=(0, 12))
        sh = ctk.CTkFrame(shot_plate, fg_color="transparent")
        sh.pack(fill="x", padx=16, pady=(14, 8))
        ctk.CTkLabel(sh, text="Screenshot capture", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(side="left")
        self.btn_shot = ctk.CTkButton(
            sh, text="Capture screenshot", width=136, height=28, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 12, "bold"), command=self._take_screenshot,
        )
        self.btn_shot.pack(side="right")

        self.shot_well = ctk.CTkFrame(
            shot_plate,
            fg_color=COLORS["well"],
            corner_radius=6,
            height=155,
            border_width=1,
            border_color=COLORS["border_strong"],
        )
        self.shot_well.pack(fill="both", expand=True, padx=16, pady=(0, 14))
        self.shot_well.pack_propagate(False)
        self.shot_label = tk.Label(
            self.shot_well,
            text="Captures a PNG directly to the tool folder.",
            bg=COLORS["well"],
            fg=COLORS["ink_secondary"],
            font=(UI_FONT, 10),
        )
        self.shot_label.pack(expand=True, fill="both", padx=6, pady=6)

        # APK Installer
        apk_plate = self._plate(tab)
        apk_plate.grid(row=1, column=0, sticky="nsew", padx=(0, 10), pady=(0, 12))
        ctk.CTkLabel(apk_plate, text="Install APK", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(anchor="w", padx=16, pady=(14, 6))
        apk_row = ctk.CTkFrame(apk_plate, fg_color="transparent")
        apk_row.pack(fill="x", padx=16, pady=(0, 10))
        self.entry_apk = ctk.CTkEntry(apk_row, placeholder_text="Select an .apk file...", height=34, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_apk.pack(side="left", fill="x", expand=True, padx=(0, 6))
        ctk.CTkButton(
            apk_row, text="Browse", width=70, height=34, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], command=self._browse_apk,
        ).pack(side="right")
        ctk.CTkButton(
            apk_plate, text="Install APK", height=34, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 13, "bold"), command=self._install_apk,
        ).pack(anchor="w", padx=16, pady=(0, 14))

        # File Transfer
        tr_plate = self._plate(tab)
        tr_plate.grid(row=1, column=1, sticky="nsew", padx=(10, 0), pady=(0, 12))
        ctk.CTkLabel(tr_plate, text="File transfer", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(anchor="w", padx=16, pady=(14, 6))
        self.tr_dir = tk.StringVar(value="push")
        tr_opts = ctk.CTkFrame(tr_plate, fg_color="transparent")
        tr_opts.pack(fill="x", padx=16, pady=(0, 6))
        ctk.CTkRadioButton(tr_opts, text="Push to phone", variable=self.tr_dir, value="push", fg_color=COLORS["cobalt"], text_color=COLORS["ink"]).pack(side="left", padx=(0, 12))
        ctk.CTkRadioButton(tr_opts, text="Pull to PC", variable=self.tr_dir, value="pull", fg_color=COLORS["cobalt"], text_color=COLORS["ink"]).pack(side="left")

        tr_row = ctk.CTkFrame(tr_plate, fg_color="transparent")
        tr_row.pack(fill="x", padx=16, pady=(0, 6))
        self.entry_tr_src = ctk.CTkEntry(tr_row, placeholder_text="Source path", height=32, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_tr_src.pack(side="left", fill="x", expand=True, padx=(0, 6))
        ctk.CTkButton(
            tr_row, text="File", width=56, height=32, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], command=self._browse_push_file,
        ).pack(side="right")

        self.entry_tr_dst = ctk.CTkEntry(tr_plate, placeholder_text="Destination (default: /sdcard/Download/ or tool folder)", height=32, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_tr_dst.pack(fill="x", padx=16, pady=(0, 8))
        ctk.CTkButton(
            tr_plate, text="Transfer file", height=34, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 13, "bold"), command=self._transfer_file,
        ).pack(anchor="w", padx=16, pady=(0, 14))

        # App Manager
        pkg_plate = self._plate(tab)
        pkg_plate.grid(row=2, column=0, columnspan=2, sticky="ew", pady=(0, 12))
        ph = ctk.CTkFrame(pkg_plate, fg_color="transparent")
        ph.pack(fill="x", padx=16, pady=(14, 8))
        ctk.CTkLabel(ph, text="App manager (third-party packages)", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(side="left")
        ctk.CTkButton(
            ph, text="List apps", width=84, height=30, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 12, "bold"), command=self._load_packages,
        ).pack(side="right")
        self.entry_pkg_q = ctk.CTkEntry(ph, placeholder_text="Filter package...", width=200, height=30, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_pkg_q.pack(side="right", padx=(0, 8))

        self.pkg_list_frame = ctk.CTkScrollableFrame(pkg_plate, fg_color="transparent", height=160)
        self.pkg_list_frame.pack(fill="x", padx=12, pady=(0, 12))
        ctk.CTkLabel(self.pkg_list_frame, text='Click "List apps" to inspect installed third-party packages.', text_color=COLORS["ink_muted"], font=(UI_FONT, 12.5)).pack(anchor="w", padx=6, pady=6)

        # Quick Remote & Send to Phone
        rem_plate = self._plate(tab)
        rem_plate.grid(row=3, column=0, columnspan=2, sticky="ew", pady=(0, 12))
        rh = ctk.CTkFrame(rem_plate, fg_color="transparent")
        rh.pack(fill="x", padx=16, pady=(14, 8))
        ctk.CTkLabel(rh, text="Quick remote & send to phone", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(side="left")
        ctk.CTkButton(
            rh, text="Open ADB shell", width=118, height=28, corner_radius=6,
            fg_color=COLORS["ink"], hover_color="#2D3138",
            text_color=COLORS["white"], font=(UI_FONT, 12, "bold"),
            command=self._open_adb_shell,
        ).pack(side="right")

        url_row = ctk.CTkFrame(rem_plate, fg_color="transparent")
        url_row.pack(fill="x", padx=16, pady=(0, 8))
        self.entry_url = ctk.CTkEntry(url_row, placeholder_text="https://example.com — open link on phone browser", height=32, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_url.pack(side="left", fill="x", expand=True, padx=(0, 8))
        ctk.CTkButton(
            url_row, text="Open URL", width=96, height=32, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 12.5, "bold"),
            command=self._open_url_on_phone,
        ).pack(side="right")

        txt_row = ctk.CTkFrame(rem_plate, fg_color="transparent")
        txt_row.pack(fill="x", padx=16, pady=(0, 10))
        self.entry_text_input = ctk.CTkEntry(txt_row, placeholder_text="Type or paste text directly into focused phone field...", height=32, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_text_input.pack(side="left", fill="x", expand=True, padx=(0, 8))
        ctk.CTkButton(
            txt_row, text="Type text", width=96, height=32, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 12.5, "bold"),
            command=self._send_text_to_phone,
        ).pack(side="right")

        key_row = ctk.CTkFrame(rem_plate, fg_color="transparent")
        key_row.pack(fill="x", padx=16, pady=(0, 14))
        for label, keycode in [
            ("Back", "4"),
            ("Home", "3"),
            ("Recents", "187"),
            ("Vol -", "25"),
            ("Vol +", "24"),
            ("Power", "26"),
        ]:
            ctk.CTkButton(
                key_row, text=label, width=76, height=30, corner_radius=6,
                fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
                text_color=COLORS["ink"], font=(UI_FONT, 12, "bold"),
                command=lambda kc=keycode, lb=label: self._send_keyevent(kc, lb),
            ).pack(side="left", padx=(0, 6))

        # Power & ADB Server
        pwr_plate = self._plate(tab)
        pwr_plate.grid(row=4, column=0, columnspan=2, sticky="ew", pady=(0, 8))
        pr = ctk.CTkFrame(pwr_plate, fg_color="transparent")
        pr.pack(fill="x", padx=16, pady=14)
        ctk.CTkLabel(pr, text="Power & ADB server", text_color=COLORS["ink"], font=(UI_FONT, 15, "bold")).pack(side="left")
        ctk.CTkButton(
            pr, text="Restart ADB server", width=136, height=30, corner_radius=6,
            fg_color="transparent", hover_color=COLORS["crimson_bg"], border_width=1, border_color=COLORS["crimson"],
            text_color=COLORS["crimson"], font=(UI_FONT, 12, "bold"), command=self._restart_adb,
        ).pack(side="right")
        for mode, label in [("bootloader", "Bootloader"), ("recovery", "Recovery"), ("normal", "Reboot")]:
            ctk.CTkButton(
                pr, text=label, width=90, height=30, corner_radius=6,
                fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
                text_color=COLORS["ink"], font=(UI_FONT, 12, "bold"),
                command=lambda m=mode: self._reboot_device(m),
            ).pack(side="right", padx=(0, 6))

    # --------------------------------------------------------------
    # Tab 4: Live Logcat
    # --------------------------------------------------------------
    def _build_tab_logcat(self):
        tab = ctk.CTkFrame(self.tab_container, fg_color="transparent")
        tab.grid_columnconfigure(0, weight=1)
        tab.grid_rowconfigure(0, weight=1)
        self.tabs["Live Logcat"] = tab

        plate = self._plate(tab)
        plate.grid(row=0, column=0, sticky="nsew")
        plate.grid_columnconfigure(0, weight=1)
        plate.grid_rowconfigure(1, weight=1)

        lh = ctk.CTkFrame(plate, fg_color="transparent")
        lh.grid(row=0, column=0, sticky="ew", padx=16, pady=(14, 10))
        ctk.CTkLabel(lh, text="Live Logcat", text_color=COLORS["ink"], font=(UI_FONT, 16, "bold")).pack(side="left")

        ctk.CTkButton(
            lh, text="Clear", width=66, height=30, corner_radius=6,
            fg_color=COLORS["chassis"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
            text_color=COLORS["ink"], font=(UI_FONT, 12, "bold"),
            command=lambda: self.logcat_box.delete("1.0", "end"),
        ).pack(side="right")
        self.btn_logcat = ctk.CTkButton(
            lh, text="Start stream", width=102, height=30, corner_radius=6,
            fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"],
            text_color=COLORS["white"], font=(UI_FONT, 12, "bold"),
            command=self._toggle_logcat,
        )
        self.btn_logcat.pack(side="right", padx=(0, 6))
        self.entry_log_filter = ctk.CTkEntry(lh, placeholder_text="Keyword or *:E", width=180, height=30, fg_color=COLORS["white"], text_color=COLORS["ink"])
        self.entry_log_filter.pack(side="right", padx=(0, 8))

        self.logcat_box = ctk.CTkTextbox(
            plate,
            fg_color=COLORS["well_dark"],
            text_color="#D7DCE2",
            font=(MONO_FONT, 12),
            corner_radius=6,
        )
        self.logcat_box.grid(row=1, column=0, sticky="nsew", padx=16, pady=(0, 16))
        self.logcat_box.insert("1.0", 'Select a device and click "Start stream" to view live logs.\n')

    # --------------------------------------------------------------
    # Status Refresh & Device Selection
    # --------------------------------------------------------------
    def _poll_devices(self):
        self.refresh_status()
        self.after(5000, self._poll_devices)

    def refresh_status(self):
        def worker():
            devs, _ = get_devices()
            recent = load_recent_devices()
            self.after(0, lambda: self._render_rail(devs, recent))
        threading.Thread(target=worker, daemon=True).start()

    def _render_rail(self, devices, recent):
        self.devices = devices
        ready = [d for d in devices if d["state"] == "device"]
        if not any(d["serial"] == self.selected_serial for d in ready):
            self.selected_serial = ready[0]["serial"] if ready else ""

        for w in self.device_list_frame.winfo_children():
            w.destroy()

        if not devices:
            ctk.CTkLabel(
                self.device_list_frame,
                text="No devices detected.\nPair via QR, connect by IP,\nor plug in a USB cable.",
                fg_color=COLORS["well"], corner_radius=6, padx=10, pady=12,
                text_color=COLORS["ink_secondary"], font=(UI_FONT, 12), justify="left", anchor="w",
            ).pack(fill="x", padx=4, pady=4)
        else:
            for d in devices:
                selected = d["serial"] == self.selected_serial
                led = COLORS["forest"] if d["state"] == "device" else (COLORS["amber"] if d["state"] == "unauthorized" else COLORS["crimson"])
                title = d["model"] or f"{d['transport']} device"
                suffix = d["transport"] if d["state"] == "device" else d["state"]
                btn = ctk.CTkButton(
                    self.device_list_frame,
                    text=f"●  {title}\n    {d['serial']} ({suffix})",
                    anchor="w",
                    height=46,
                    corner_radius=6,
                    fg_color=COLORS["cobalt_tint"] if selected else COLORS["chassis"],
                    hover_color=COLORS["cobalt_tint"],
                    border_width=1,
                    border_color=COLORS["cobalt"] if selected else COLORS["border"],
                    text_color=COLORS["ink"],
                    font=(UI_FONT, 12),
                    command=lambda dev=d: self._select_device(dev),
                )
                btn.pack(fill="x", padx=4, pady=3)

        self.mirror_target_lbl.configure(text=self.selected_serial or "No device selected")

        for w in self.recent_list_frame.winfo_children():
            w.destroy()

        if not recent:
            self.btn_clear_recent.pack_forget()
            ctk.CTkLabel(
                self.recent_list_frame,
                text="Saved wireless endpoints appear here after you connect.",
                text_color=COLORS["ink_muted"], font=(UI_FONT, 12), wraplength=220, justify="left", anchor="w",
            ).pack(fill="x", padx=6, pady=4)
        else:
            self.btn_clear_recent.pack(side="right")
            for item in recent:
                ep = item["endpoint"]
                ctk.CTkButton(
                    self.recent_list_frame,
                    text=f"{ep}",
                    anchor="w",
                    height=32,
                    corner_radius=6,
                    fg_color="transparent",
                    hover_color=COLORS["chassis"],
                    border_width=1,
                    border_color=COLORS["border"],
                    text_color=COLORS["ink"],
                    font=(MONO_FONT, 11.5),
                    command=lambda endpoint=ep: self._connect_endpoint(endpoint),
                ).pack(fill="x", padx=4, pady=2)

    def _select_device(self, dev):
        if dev["state"] != "device":
            self.show_banner(f"Device {dev['serial']} is {dev['state']}. Accept the USB Debugging prompt or reconnect.", "err")
            return
        self.selected_serial = dev["serial"]
        self._render_rail(self.devices, load_recent_devices())

    # --------------------------------------------------------------
    # Actions (Background Threads)
    # --------------------------------------------------------------
    def _connect_endpoint(self, endpoint):
        def worker():
            code, out, err = run_adb(["connect", endpoint], timeout=12)
            msg = f"{out} {err}".strip()
            ok = code == 0 and bool(re.search(r"connected to|already connected", msg, re.I))
            if ok:
                save_recent_device(endpoint)
            self.after(0, lambda: (self.show_banner(msg or "Done.", "ok" if ok else "err"), self.refresh_status()))
        threading.Thread(target=worker, daemon=True).start()

    def _connect_manual_ip(self):
        ip = self.entry_ip.get().strip()
        port = self.entry_port.get().strip() or "5555"
        if not ip:
            self.show_banner("Enter an IP address.", "err")
            return
        if not port.isdigit() or not (1 <= int(port) <= 65535):
            self.show_banner(f"Invalid port: {port}", "err")
            return
        self._connect_endpoint(f"{ip}:{port}")

    def _usb_to_wireless(self):
        self.btn_usb.configure(state="disabled", text="Switching USB...")
        def worker():
            _, wlan_out, _ = run_adb(["-d", "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout=6)
            m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)", wlan_out)
            ip = m.group(1) if m else ""
            if not ip:
                _, route_out, _ = run_adb(["-d", "shell", "ip", "route"], timeout=6)
                m = re.search(r"src\s+(\d+\.\d+\.\d+\.\d+)", route_out)
                ip = m.group(1) if m else ""

            code, out, err = run_adb(["-d", "tcpip", "55555"], timeout=10)
            if code != 0:
                msg = err or out or "Connect a single USB device with USB Debugging ON."
                self.after(0, lambda: (self.btn_usb.configure(state="normal", text="Switch USB to wireless"), self.show_banner(msg, "err")))
                return

            time.sleep(2.0)
            if not ip:
                self.after(0, lambda: (
                    self.btn_usb.configure(state="normal", text="Switch USB to wireless"),
                    self.show_banner("TCP/IP enabled on 55555, but IP could not be detected. Connect manually.", "ok"),
                ))
                return

            ep = f"{ip}:55555"
            c_code, c_out, c_err = run_adb(["connect", ep], timeout=12)
            msg = f"{c_out} {c_err}".strip()
            ok = c_code == 0 and bool(re.search(r"connected to|already connected", msg, re.I))
            if ok:
                save_recent_device(ep)
            self.after(0, lambda: (
                self.btn_usb.configure(state="normal", text="Switch USB to wireless"),
                self.show_banner(msg, "ok" if ok else "err"),
                self.refresh_status(),
            ))
        threading.Thread(target=worker, daemon=True).start()

    def _start_qr_pairing(self):
        self.qr_session_id += 1
        sid = self.qr_session_id
        svc_name = "adbwifi" + "".join(random.choices(string.digits, k=6))
        password = "".join(random.choices(string.ascii_letters + string.digits, k=12))
        payload = f"WIFI:T:ADB;S:{svc_name};P:{password};;"

        try:
            import qrcode
            qr = qrcode.QRCode(border=2, box_size=1)
            qr.add_data(payload)
            qr.make(fit=True)
            matrix = qr.get_matrix()
            size = 228
            n = len(matrix)
            cell = size / n
            self.qr_canvas.delete("all")
            for r_idx, row in enumerate(matrix):
                y0 = r_idx * cell
                y1 = (r_idx + 1) * cell
                for c_idx, val in enumerate(row):
                    if val:
                        x0 = c_idx * cell
                        x1 = (c_idx + 1) * cell
                        self.qr_canvas.create_rectangle(x0, y0, x1, y1, fill="#1A1C1E", outline="")
            self.qr_display.grid_remove()
            self.qr_canvas.grid(row=0, column=0, padx=16, pady=16)
        except Exception as exc:
            self.qr_canvas.grid_remove()
            self.qr_display.grid(row=0, column=0, padx=16, pady=16)
            self.qr_display.configure(text=f"QR render error: {exc}\nPayload: {payload}")

        self.qr_pill.configure(text="Listening on Wi-Fi", fg_color=COLORS["cobalt_tint"], text_color=COLORS["cobalt"])
        self.qr_msg_label.configure(text="Scan the QR code with your phone...")

        def worker():
            pair_ep, err = mdns_discover(svc_name, "_adb-tls-pairing._tcp.local.", timeout_sec=60.0)
            if self.qr_session_id != sid:
                return
            if not pair_ep:
                self.after(0, lambda: (
                    self.qr_pill.configure(text="Timed out", fg_color=COLORS["crimson_bg"], text_color=COLORS["crimson"]),
                    self.qr_msg_label.configure(text=err),
                ))
                return

            self.after(0, lambda: (
                self.qr_pill.configure(text="Pairing..."),
                self.qr_msg_label.configure(text=f"Found device at {pair_ep}. Pairing..."),
            ))
            code, out, err_out = run_adb(["pair", pair_ep, password], timeout=15)
            if code != 0:
                msg = err_out or out or "Pairing failed."
                self.after(0, lambda: (
                    self.qr_pill.configure(text="Failed", fg_color=COLORS["crimson_bg"], text_color=COLORS["crimson"]),
                    self.qr_msg_label.configure(text=msg),
                ))
                return

            pair_ip = pair_ep.split(":")[0]
            self.after(0, lambda: self.qr_msg_label.configure(text=f"Paired with {pair_ip}. Discovering connection port..."))
            time.sleep(1.0)
            conn_ep, err = mdns_discover("*", "_adb-tls-connect._tcp.local.", target_ip=pair_ip, timeout_sec=25.0)
            if self.qr_session_id != sid:
                return
            if not conn_ep:
                self.after(0, lambda: (
                    self.qr_pill.configure(text="Paired", fg_color=COLORS["forest_bg"], text_color=COLORS["forest"]),
                    self.qr_msg_label.configure(text=f"Paired, but could not auto-detect connect port for {pair_ip}. Connect via IP:Port."),
                ))
                return

            c_code, c_out, c_err = run_adb(["connect", conn_ep], timeout=12)
            msg = f"{c_out} {c_err}".strip()
            ok = c_code == 0 and bool(re.search(r"connected to|already connected", msg, re.I))
            if ok:
                save_recent_device(conn_ep)
            self.after(0, lambda: (
                self.qr_pill.configure(
                    text="Connected" if ok else "Error",
                    fg_color=COLORS["forest_bg"] if ok else COLORS["crimson_bg"],
                    text_color=COLORS["forest"] if ok else COLORS["crimson"],
                ),
                self.qr_msg_label.configure(text=msg),
                self.show_banner(msg, "ok" if ok else "err"),
                self.refresh_status(),
            ))

        threading.Thread(target=worker, daemon=True).start()

    def _disconnect_all(self):
        def worker():
            code, out, err = run_adb(["disconnect"], timeout=8)
            self.after(0, lambda: (self.show_banner(out or err or "Disconnected.", "ok" if code == 0 else "err"), self.refresh_status()))
        threading.Thread(target=worker, daemon=True).start()

    def _clear_recent(self):
        if RECENT_FILE.exists():
            RECENT_FILE.unlink(missing_ok=True)
        self.refresh_status()

    def _launch_mirror(self):
        if not SCRCPY_BIN:
            self.show_banner("scrcpy is not installed or not found.", "err")
            return
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        preset = self.mirror_preset.get()
        args = [SCRCPY_BIN, "-s", self.selected_serial]
        if preset == "perf":
            args += ["--max-size", "1280", "--video-bit-rate", "4M", "--max-fps", "60"]
        elif preset == "screen-off":
            args += ["--turn-screen-off", "--stay-awake"]
        elif preset == "record":
            args += ["--record", str(SCRIPT_DIR / f"screen_{datetime.now().strftime('%Y%m%d_%H%M%S')}.mp4")]
        elif preset == "custom":
            if self.entry_m_size.get().strip():
                args += ["--max-size", self.entry_m_size.get().strip()]
            if self.entry_m_bit.get().strip():
                args += ["--video-bit-rate", self.entry_m_bit.get().strip()]
            if self.entry_m_fps.get().strip():
                args += ["--max-fps", self.entry_m_fps.get().strip()]
            if self.chk_no_audio.get():
                args += ["--no-audio"]
            if self.chk_scr_off.get():
                args += ["--turn-screen-off", "--stay-awake"]

        creationflags = subprocess.DETACHED_PROCESS if IS_WINDOWS else 0
        try:
            subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=creationflags)
            self.show_banner(f"Launched scrcpy ({preset}) for {self.selected_serial}.", "ok")
        except Exception as exc:
            self.show_banner(str(exc), "err")

    def _load_device_info(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        def worker():
            def prop(name):
                _, o, _ = run_adb(["-s", serial, "shell", "getprop", name], timeout=6)
                return o.strip()
            brand, model = prop("ro.product.manufacturer"), prop("ro.product.model")
            android, sdk = prop("ro.build.version.release"), prop("ro.build.version.sdk")
            _, b_out, _ = run_adb(["-s", serial, "shell", "dumpsys", "battery"], timeout=6)
            bm = re.search(r"level:\s*(\d+)", b_out)
            _, s_out, _ = run_adb(["-s", serial, "shell", "wm", "size"], timeout=6)
            sm = re.search(r"(\d+x\d+)", s_out)
            _, w_out, _ = run_adb(["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout=6)
            wm = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)", w_out)
            vals = {
                "model": f"{brand} {model}".strip() or serial,
                "android": f"{android} (API {sdk})" if android else "Unknown",
                "battery": f"{bm.group(1)}%" if bm else "Unknown",
                "res": sm.group(1) if sm else "Unknown",
                "ip": wm.group(1) if wm else "Not connected",
            }
            self.after(0, lambda: [self.info_labels[k].configure(text=v) for k, v in vals.items()])
        threading.Thread(target=worker, daemon=True).start()

    def _take_screenshot(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        self.btn_shot.configure(state="disabled", text="Capturing...")
        def worker():
            ts = datetime.now().strftime("%Y%m%d_%H%M%S")
            fname = f"screenshot_{ts}.png"
            remote = f"/sdcard/adb_helper_shot_{ts}.png"
            local = SCRIPT_DIR / fname
            code, _, err = run_adb(["-s", serial, "shell", "screencap", "-p", remote], timeout=15)
            if code == 0:
                p_code, _, p_err = run_adb(["-s", serial, "pull", remote, str(local)], timeout=15)
                run_adb(["-s", serial, "shell", "rm", "-f", remote], timeout=6)
                if p_code == 0 and local.exists():
                    def show_img():
                        self.btn_shot.configure(state="normal", text="Capture screenshot")
                        try:
                            if Image is not None:
                                im = Image.open(local)
                                im.thumbnail((260, 140))
                                buf = io.BytesIO()
                                im.save(buf, format="PNG")
                                b64 = base64.b64encode(buf.getvalue()).decode("ascii")
                                self.shot_img_ref = tk.PhotoImage(data=b64)
                            else:
                                self.shot_img_ref = tk.PhotoImage(file=str(local)).subsample(5, 5)
                            self.shot_label.configure(image=self.shot_img_ref, text="")
                        except Exception:
                            self.shot_label.configure(image="", text=f"Saved: {fname}")
                        self.show_banner(f"Saved {fname}", "ok")
                    self.after(0, show_img)
                    return
                err = p_err or "Failed to pull screenshot."
            self.after(0, lambda: (
                self.btn_shot.configure(state="normal", text="Capture screenshot"),
                self.show_banner(err or "Failed to capture screenshot.", "err"),
            ))
        threading.Thread(target=worker, daemon=True).start()

    def _browse_apk(self):
        path = filedialog.askopenfilename(title="Select APK", filetypes=[("Android Package", "*.apk"), ("All files", "*.*")])
        if path:
            self.entry_apk.delete(0, "end")
            self.entry_apk.insert(0, path)

    def _install_apk(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        path = self.entry_apk.get().strip().strip('"').strip("'")
        if not path or not Path(path).is_file():
            self.show_banner(f"APK file not found: {path}", "err")
            return
        serial = self.selected_serial
        self.show_banner("Installing APK...", "ok")
        def worker():
            code, out, err = run_adb(["-s", serial, "install", "-r", path], timeout=90)
            self.after(0, lambda: self.show_banner(out or err or "Install finished.", "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _browse_push_file(self):
        path = filedialog.askopenfilename(title="Select file to push")
        if path:
            self.entry_tr_src.delete(0, "end")
            self.entry_tr_src.insert(0, path)

    def _transfer_file(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        direction = self.tr_dir.get()
        src = self.entry_tr_src.get().strip().strip('"').strip("'")
        dst = self.entry_tr_dst.get().strip().strip('"').strip("'")
        if not src:
            self.show_banner("Source path is required.", "err")
            return
        serial = self.selected_serial
        def worker():
            if direction == "push":
                if not Path(src).exists():
                    self.after(0, lambda: self.show_banner(f"Local path not found: {src}", "err"))
                    return
                code, out, err = run_adb(["-s", serial, "push", src, dst or "/sdcard/Download/"], timeout=120)
            else:
                code, out, err = run_adb(["-s", serial, "pull", src, dst or str(SCRIPT_DIR)], timeout=120)
            self.after(0, lambda: self.show_banner(out or err or "Transfer finished.", "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _load_packages(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        q = self.entry_pkg_q.get().strip().lower()
        def worker():
            code, out, err = run_adb(["-s", serial, "shell", "pm", "list", "packages", "-3"], timeout=12)
            pkgs = sorted([l.replace("package:", "").strip() for l in out.splitlines() if l.strip() and (not q or q in l.lower())]) if code == 0 else []
            self.after(0, lambda: self._render_packages(pkgs[:60], err if code != 0 else ""))
        threading.Thread(target=worker, daemon=True).start()

    def _render_packages(self, pkgs, err):
        for w in self.pkg_list_frame.winfo_children():
            w.destroy()
        if err:
            ctk.CTkLabel(self.pkg_list_frame, text=err, text_color=COLORS["crimson"]).pack(anchor="w", padx=6)
            return
        if not pkgs:
            ctk.CTkLabel(self.pkg_list_frame, text="No matching third-party packages found.", text_color=COLORS["ink_muted"]).pack(anchor="w", padx=6)
            return
        for pkg in pkgs:
            row = ctk.CTkFrame(self.pkg_list_frame, fg_color=COLORS["chassis"], corner_radius=6, border_width=1, border_color=COLORS["border"])
            row.pack(fill="x", padx=4, pady=2)
            ctk.CTkLabel(row, text=pkg, text_color=COLORS["ink"], font=(MONO_FONT, 11.5)).pack(side="left", padx=8, pady=5)
            ctk.CTkButton(
                row, text="Uninstall", width=72, height=24, corner_radius=5,
                fg_color="transparent", hover_color=COLORS["crimson_bg"], border_width=1, border_color=COLORS["crimson"],
                text_color=COLORS["crimson"], font=(UI_FONT, 11.5, "bold"),
                command=lambda p=pkg: self._pkg_action(p, "uninstall"),
            ).pack(side="right", padx=(4, 6), pady=4)
            ctk.CTkButton(
                row, text="Stop", width=52, height=24, corner_radius=5,
                fg_color=COLORS["panel"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
                text_color=COLORS["ink"], font=(UI_FONT, 11.5),
                command=lambda p=pkg: self._pkg_action(p, "stop"),
            ).pack(side="right", padx=2, pady=4)
            ctk.CTkButton(
                row, text="Clear", width=54, height=24, corner_radius=5,
                fg_color=COLORS["panel"], hover_color=COLORS["well"], border_width=1, border_color=COLORS["border_strong"],
                text_color=COLORS["ink"], font=(UI_FONT, 11.5),
                command=lambda p=pkg: self._pkg_action(p, "clear"),
            ).pack(side="right", padx=2, pady=4)

    def _pkg_action(self, pkg, action):
        if action == "uninstall" and not messagebox.askyesno("Confirm uninstall", f"Uninstall {pkg}?"):
            return
        serial = self.selected_serial
        def worker():
            if action == "clear":
                code, out, err = run_adb(["-s", serial, "shell", "pm", "clear", pkg], timeout=15)
            elif action == "stop":
                code, out, err = run_adb(["-s", serial, "shell", "am", "force-stop", pkg], timeout=10)
            else:
                code, out, err = run_adb(["-s", serial, "uninstall", pkg], timeout=30)
            self.after(0, lambda: (
                self.show_banner(out or err or f"Completed {action} for {pkg}.", "ok" if code == 0 else "err"),
                self._load_packages() if action == "uninstall" and code == 0 else None,
            ))
        threading.Thread(target=worker, daemon=True).start()

    def _reboot_device(self, mode):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        args = ["-s", serial, "reboot"] if mode == "normal" else ["-s", serial, "reboot", mode]
        def worker():
            code, out, err = run_adb(args, timeout=10)
            self.after(0, lambda: self.show_banner(out or err or f"Rebooting ({mode})...", "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _restart_adb(self):
        def worker():
            run_adb(["kill-server"], timeout=8)
            code, out, err = run_adb(["start-server"], timeout=12)
            self.after(0, lambda: (self.show_banner(out or err or "ADB server restarted.", "ok" if code == 0 else "err"), self.refresh_status()))
        threading.Thread(target=worker, daemon=True).start()

    # --------------------------------------------------------------
    # Quick Remote & Send to Phone
    # --------------------------------------------------------------
    def _open_url_on_phone(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        url = self.entry_url.get().strip()
        if not url:
            self.show_banner("Enter a URL to open on the phone.", "err")
            return
        if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
            url = "https://" + url
        serial = self.selected_serial
        def worker():
            code, out, err = run_adb(["-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url], timeout=10)
            self.after(0, lambda: self.show_banner(f"Opened {url}" if code == 0 else (err or out or "Failed to open URL."), "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _send_text_to_phone(self):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        raw = self.entry_text_input.get()
        if not raw:
            self.show_banner("Enter text to send to the phone.", "err")
            return
        # Escape characters for Android `input text`
        escaped = raw.replace("\\", "\\\\").replace(" ", "%s")
        for ch in ('"', "'", "(", ")", "<", ">", "|", ";", "&", "*", "~", "$", "`"):
            escaped = escaped.replace(ch, f"\\{ch}")
        serial = self.selected_serial
        def worker():
            code, out, err = run_adb(["-s", serial, "shell", "input", "text", escaped], timeout=10)
            self.after(0, lambda: self.show_banner("Sent text to phone." if code == 0 else (err or out or "Failed to send text."), "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _send_keyevent(self, keycode, label):
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        def worker():
            code, out, err = run_adb(["-s", serial, "shell", "input", "keyevent", keycode], timeout=8)
            self.after(0, lambda: self.show_banner(f"Sent {label} key." if code == 0 else (err or out or f"Failed to send {label}."), "ok" if code == 0 else "err"))
        threading.Thread(target=worker, daemon=True).start()

    def _open_adb_shell(self):
        if not ADB_BIN:
            self.show_banner("ADB executable not found.", "err")
            return
        if not self.selected_serial:
            self.show_banner("Select a connected device first.", "err")
            return
        serial = self.selected_serial
        try:
            if IS_WINDOWS:
                subprocess.Popen(["cmd", "/k", ADB_BIN, "-s", serial, "shell"], creationflags=subprocess.CREATE_NEW_CONSOLE)
            elif platform.system() == "Darwin":
                subprocess.Popen(["osascript", "-e", f'tell application "Terminal" to do script "{ADB_BIN} -s {serial} shell"'])
            else:
                for term_cmd in [
                    ["x-terminal-emulator", "-e", ADB_BIN, "-s", serial, "shell"],
                    ["gnome-terminal", "--", ADB_BIN, "-s", serial, "shell"],
                    ["konsole", "-e", ADB_BIN, "-s", serial, "shell"],
                    ["xfce4-terminal", "-e", f"{ADB_BIN} -s {serial} shell"],
                    ["alacritty", "-e", ADB_BIN, "-s", serial, "shell"],
                    ["kitty", ADB_BIN, "-s", serial, "shell"],
                    ["xterm", "-e", ADB_BIN, "-s", serial, "shell"],
                ]:
                    if shutil.which(term_cmd[0]):
                        subprocess.Popen(term_cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                        self.show_banner(f"Opened ADB shell for {serial}.", "ok")
                        return
                self.show_banner("No terminal emulator found on this system.", "err")
                return
            self.show_banner(f"Opened ADB shell for {serial}.", "ok")
        except Exception as exc:
            self.show_banner(str(exc), "err")

    # --------------------------------------------------------------
    # Live Logcat Stream
    # --------------------------------------------------------------
    def _toggle_logcat(self):
        if self.logcat_running:
            self._stop_logcat()
            return
        if not self.selected_serial or not ADB_BIN:
            self.show_banner("Select a connected device first.", "err")
            return

        self.logcat_running = True
        self.btn_logcat.configure(text="Stop stream", fg_color=COLORS["crimson"], hover_color="#962820")
        self.logcat_box.delete("1.0", "end")
        flt = self.entry_log_filter.get().strip()
        cmd = [ADB_BIN, "-s", self.selected_serial, "logcat", "-v", "time"]
        is_tag_spec = bool(re.match(r"^[A-Za-z0-9_*.-]+:[VDIWEFS]$", flt))
        if is_tag_spec:
            cmd += [flt, "*:S"]

        def reader():
            creationflags = subprocess.CREATE_NO_WINDOW if IS_WINDOWS else 0
            try:
                self.logcat_proc = subprocess.Popen(
                    cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", creationflags=creationflags,
                )
                for line in self.logcat_proc.stdout:
                    if not self.logcat_running:
                        break
                    if flt and not is_tag_spec and flt.lower() not in line.lower():
                        continue
                    self.after(0, lambda l=line: self._append_log_line(l))
            except Exception as exc:
                self.after(0, lambda: self.show_banner(str(exc), "err"))
            finally:
                self.after(0, self._stop_logcat)

        threading.Thread(target=reader, daemon=True).start()

    def _append_log_line(self, line):
        self.logcat_box.insert("end", line)
        self.logcat_box.see("end")

    def _stop_logcat(self):
        self.logcat_running = False
        if self.logcat_proc:
            try:
                self.logcat_proc.terminate()
            except Exception:
                pass
            self.logcat_proc = None
        if self.winfo_exists():
            self.btn_logcat.configure(text="Start stream", fg_color=COLORS["cobalt"], hover_color=COLORS["cobalt_hover"])

    def _on_close(self):
        self._stop_logcat()
        self.destroy()


if __name__ == "__main__":
    app = AdbHelperApp()
    app.mainloop()
