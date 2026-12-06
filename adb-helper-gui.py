#!/usr/bin/env python3
"""
ADB Helper Tool — Cross-Platform Desktop GUI
Launches a local hardware-bench web UI backed by Python's stdlib HTTP server.
Works on Windows, Linux, and macOS with zero extra web frameworks.
"""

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
import urllib.parse
import webbrowser
from datetime import datetime
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
GUI_DIR = SCRIPT_DIR / "gui"
RECENT_FILE = SCRIPT_DIR / "recent-devices.json"
IS_WINDOWS = platform.system() == "Windows"


# ------------------------------------------------------------------
# Tool discovery (auto-detect local scrcpy-win64-* on Windows)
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
            # Prepend to PATH for subprocesses
            folder = str(candidates[0])
            if folder not in os.environ.get("PATH", ""):
                os.environ["PATH"] = folder + os.pathsep + os.environ.get("PATH", "")

    return adb_bin, scrcpy_bin


ADB_BIN, SCRCPY_BIN = resolve_binaries()


def run_adb(args, timeout=20):
    if not ADB_BIN:
        return 1, "", "adb executable not found. Place scrcpy-win64-* next to this tool or install adb."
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


# ------------------------------------------------------------------
# Recent devices persistence (shared with CLI scripts)
# ------------------------------------------------------------------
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


# ------------------------------------------------------------------
# Device listing & telemetry
# ------------------------------------------------------------------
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
        transport = "wifi" if ":" in serial else "usb"
        devices.append({
            "serial": serial,
            "state": state,
            "model": meta.get("model", "").replace("_", " "),
            "device": meta.get("device", ""),
            "transport": transport,
        })
    return devices, ""


def get_device_info(serial: str):
    def prop(name):
        _, out, _ = run_adb(["-s", serial, "shell", "getprop", name], timeout=6)
        return out.strip()

    brand = prop("ro.product.manufacturer")
    model = prop("ro.product.model")
    android = prop("ro.build.version.release")
    sdk = prop("ro.build.version.sdk")

    _, batt_out, _ = run_adb(["-s", serial, "shell", "dumpsys", "battery"], timeout=6)
    batt_m = re.search(r"level:\s*(\d+)", batt_out)
    battery = f"{batt_m.group(1)}%" if batt_m else "Unknown"

    _, size_out, _ = run_adb(["-s", serial, "shell", "wm", "size"], timeout=6)
    size_m = re.search(r"(\d+x\d+)", size_out)
    resolution = size_m.group(1) if size_m else "Unknown"

    _, wlan_out, _ = run_adb(["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout=6)
    ip_m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)", wlan_out)
    wifi_ip = ip_m.group(1) if ip_m else "Not connected"

    return {
        "serial": serial,
        "model": f"{brand} {model}".strip() or serial,
        "android": f"{android} (API {sdk})" if android else "Unknown",
        "battery": battery,
        "resolution": resolution,
        "wifiIp": wifi_ip,
    }


# ------------------------------------------------------------------
# QR Pairing session state (background thread for mDNS discovery)
# ------------------------------------------------------------------
QR_LOCK = threading.Lock()
QR_SESSION = {
    "id": 0,
    "status": "idle",  # idle | waiting | pairing | connecting | connected | timeout | error
    "message": "",
    "payload": "",
    "svg": "",
    "endpoint": "",
}


def build_qr_svg(data: str) -> str:
    try:
        import qrcode
        import qrcode.image.svg
    except ImportError:
        return ""
    qr = qrcode.QRCode(border=2, box_size=8)
    qr.add_data(data)
    qr.make(fit=True)
    factory = qrcode.image.svg.SvgPathImage
    img = qr.make_image(image_factory=factory)
    buf = io.BytesIO()
    img.save(buf)
    return buf.getvalue().decode("utf-8")


def mdns_discover(target_name: str, service_type: str, target_ip: str = "", timeout_sec: float = 45.0):
    try:
        from zeroconf import ServiceBrowser, Zeroconf
    except ImportError:
        return None, "Python 'zeroconf' library is not installed. Run: pip install zeroconf"

    result = {}

    class Listener:
        def add_service(self, zc, svc_type, name):
            info = zc.get_service_info(svc_type, name)
            if info and (target_name == "*" or target_name in name):
                addrs = [socket.inet_ntoa(a) for a in info.addresses if len(a) == 4]
                for addr in addrs:
                    if not target_ip or addr == target_ip:
                        result["ip"] = addr
                        result["port"] = info.port
                        return

        def remove_service(self, *a):
            pass

        def update_service(self, *a):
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
    return None, "Discovery timed out. Ensure phone and computer are on the same Wi-Fi network."


def start_qr_session():
    svc_name = "adbwifi" + "".join(random.choices(string.digits, k=6))
    password = "".join(random.choices(string.ascii_letters + string.digits, k=12))
    payload = f"WIFI:T:ADB;S:{svc_name};P:{password};;"
    svg = build_qr_svg(payload)

    with QR_LOCK:
        session_id = QR_SESSION["id"] + 1
        QR_SESSION.update({
            "id": session_id,
            "status": "waiting",
            "message": "Scan with Wireless Debugging → Pair device with QR code",
            "payload": payload,
            "svg": svg,
            "endpoint": "",
        })

    def worker():
        pair_ep, err = mdns_discover(svc_name, "_adb-tls-pairing._tcp.local.", timeout_sec=60.0)
        with QR_LOCK:
            if QR_SESSION["id"] != session_id:
                return
            if not pair_ep:
                QR_SESSION["status"] = "timeout" if "timed out" in err else "error"
                QR_SESSION["message"] = err
                return
            QR_SESSION["status"] = "pairing"
            QR_SESSION["message"] = f"Found device at {pair_ep}. Pairing..."

        code, out, err_out = run_adb(["pair", pair_ep, password], timeout=15)
        if code != 0:
            with QR_LOCK:
                if QR_SESSION["id"] == session_id:
                    QR_SESSION["status"] = "error"
                    QR_SESSION["message"] = err_out or out or "Pairing failed."
            return

        pair_ip = pair_ep.split(":")[0]
        with QR_LOCK:
            if QR_SESSION["id"] != session_id:
                return
            QR_SESSION["status"] = "connecting"
            QR_SESSION["message"] = f"Paired with {pair_ip}. Discovering connection port..."

        time.sleep(1.0)
        conn_ep, err = mdns_discover("*", "_adb-tls-connect._tcp.local.", target_ip=pair_ip, timeout_sec=25.0)
        if not conn_ep:
            with QR_LOCK:
                if QR_SESSION["id"] == session_id:
                    QR_SESSION["status"] = "error"
                    QR_SESSION["message"] = f"Paired, but could not auto-detect connect port for {pair_ip}. Connect manually via IP:Port."
            return

        code, out, err_out = run_adb(["connect", conn_ep], timeout=12)
        combined = f"{out} {err_out}".strip()
        if code == 0 and re.search(r"connected to|already connected", combined, re.I):
            save_recent_device(conn_ep)
            with QR_LOCK:
                if QR_SESSION["id"] == session_id:
                    QR_SESSION["status"] = "connected"
                    QR_SESSION["endpoint"] = conn_ep
                    QR_SESSION["message"] = f"Connected to {conn_ep}"
        else:
            with QR_LOCK:
                if QR_SESSION["id"] == session_id:
                    QR_SESSION["status"] = "error"
                    QR_SESSION["message"] = combined or "Connection failed."

    threading.Thread(target=worker, daemon=True).start()
    with QR_LOCK:
        return dict(QR_SESSION)


# ------------------------------------------------------------------
# HTTP Request Handler
# ------------------------------------------------------------------
class AdbGuiHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(GUI_DIR), **kwargs)

    def log_message(self, format, *args):
        # Quiet console logs
        pass

    def send_json(self, data, status=HTTPStatus.OK):
        body = json.dumps(data).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def read_json(self):
        length = int(self.headers.get("Content-Length", "0"))
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        try:
            return json.loads(raw.decode("utf-8"))
        except Exception:
            return {}

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)

        if path == "/api/status":
            devices, err = get_devices()
            self.send_json({
                "adb": bool(ADB_BIN),
                "scrcpy": bool(SCRCPY_BIN),
                "platform": platform.system(),
                "devices": devices,
                "recent": load_recent_devices(),
                "error": err,
            })
            return

        if path == "/api/qr/status":
            with QR_LOCK:
                self.send_json(dict(QR_SESSION))
            return

        if path == "/api/info":
            serial = qs.get("serial", [""])[0]
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."}, HTTPStatus.BAD_REQUEST)
                return
            self.send_json({"ok": True, "info": get_device_info(serial)})
            return

        if path == "/api/packages":
            serial = qs.get("serial", [""])[0]
            q = qs.get("q", [""])[0].strip().lower()
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."}, HTTPStatus.BAD_REQUEST)
                return
            code, out, err = run_adb(["-s", serial, "shell", "pm", "list", "packages", "-3"], timeout=12)
            if code != 0:
                self.send_json({"ok": False, "error": err or "Failed to list packages."})
                return
            pkgs = sorted([
                line.replace("package:", "").strip()
                for line in out.splitlines()
                if line.strip() and (not q or q in line.lower())
            ])
            self.send_json({"ok": True, "packages": pkgs[:80], "total": len(pkgs)})
            return

        if path == "/api/logcat":
            serial = qs.get("serial", [""])[0]
            flt = qs.get("filter", [""])[0].strip()
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."}, HTTPStatus.BAD_REQUEST)
                return
            args = ["-s", serial, "logcat", "-d", "-v", "time", "-t", "120"]
            if flt and re.match(r"^[A-Za-z0-9_*.-]+:[VDIWEFS]$", flt):
                args.extend([flt, "*:S"])
            code, out, err = run_adb(args, timeout=10)
            if code != 0:
                self.send_json({"ok": False, "error": err or "Failed to read logcat."})
                return
            lines = out.splitlines()
            if flt and not re.match(r"^[A-Za-z0-9_*.-]+:[VDIWEFS]$", flt):
                lines = [l for l in lines if flt.lower() in l.lower()]
            self.send_json({"ok": True, "lines": lines[-120:]})
            return

        if path.startswith("/api/screenshot-file/"):
            fname = os.path.basename(path.split("/api/screenshot-file/", 1)[1])
            fpath = SCRIPT_DIR / fname
            if fname.startswith("screenshot_") and fname.endswith(".png") and fpath.exists():
                data = fpath.read_bytes()
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            self.send_error(HTTPStatus.NOT_FOUND)
            return

        super().do_GET()

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        body = self.read_json()

        if path == "/api/connect":
            ip = str(body.get("ip", "")).strip()
            port = str(body.get("port", "5555")).strip() or "5555"
            endpoint = str(body.get("endpoint", "")).strip()
            if not endpoint:
                if not ip:
                    self.send_json({"ok": False, "error": "Enter an IP address."})
                    return
                if not port.isdigit() or not (1 <= int(port) <= 65535):
                    self.send_json({"ok": False, "error": f"Invalid port: {port}"})
                    return
                endpoint = f"{ip}:{port}"
            code, out, err = run_adb(["connect", endpoint], timeout=12)
            msg = f"{out} {err}".strip()
            ok = code == 0 and bool(re.search(r"connected to|already connected", msg, re.I))
            if ok:
                save_recent_device(endpoint)
            self.send_json({"ok": ok, "message": msg or "Connection attempt finished.", "endpoint": endpoint})
            return

        if path == "/api/recent/clear":
            if RECENT_FILE.exists():
                RECENT_FILE.unlink(missing_ok=True)
            self.send_json({"ok": True, "message": "Recent devices cleared."})
            return

        if path == "/api/usb-tcpip":
            _, wlan_out, _ = run_adb(["-d", "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout=6)
            ip_m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)", wlan_out)
            ip = ip_m.group(1) if ip_m else ""
            if not ip:
                _, route_out, _ = run_adb(["-d", "shell", "ip", "route"], timeout=6)
                ip_m = re.search(r"src\s+(\d+\.\d+\.\d+\.\d+)", route_out)
                ip = ip_m.group(1) if ip_m else ""

            code, out, err = run_adb(["-d", "tcpip", "55555"], timeout=10)
            if code != 0:
                self.send_json({"ok": False, "error": err or out or "Connect a single USB device with USB Debugging enabled."})
                return

            time.sleep(2.0)
            if not ip:
                self.send_json({"ok": True, "message": "TCP/IP enabled on port 55555, but IP could not be detected. Connect manually via IP:55555."})
                return

            endpoint = f"{ip}:55555"
            c_code, c_out, c_err = run_adb(["connect", endpoint], timeout=12)
            msg = f"{c_out} {c_err}".strip()
            ok = c_code == 0 and bool(re.search(r"connected to|already connected", msg, re.I))
            if ok:
                save_recent_device(endpoint)
            self.send_json({"ok": ok, "message": msg, "endpoint": endpoint})
            return

        if path == "/api/qr/start":
            session = start_qr_session()
            self.send_json({"ok": True, "session": session})
            return

        if path == "/api/disconnect":
            code, out, err = run_adb(["disconnect"], timeout=8)
            self.send_json({"ok": code == 0, "message": out or err or "Disconnected all wireless devices."})
            return

        if path == "/api/restart-adb":
            run_adb(["kill-server"], timeout=8)
            code, out, err = run_adb(["start-server"], timeout=12)
            self.send_json({"ok": code == 0, "message": out or err or "ADB server restarted."})
            return

        if path == "/api/mirror":
            if not SCRCPY_BIN:
                self.send_json({"ok": False, "error": "scrcpy is not installed or not found."})
                return
            serial = str(body.get("serial", "")).strip()
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."})
                return
            preset = str(body.get("preset", "quick"))
            scrcpy_args = [SCRCPY_BIN, "-s", serial]

            if preset == "perf":
                scrcpy_args += ["--max-size", "1280", "--video-bit-rate", "4M", "--max-fps", "60"]
            elif preset == "screen-off":
                scrcpy_args += ["--turn-screen-off", "--stay-awake"]
            elif preset == "record":
                fname = str(SCRIPT_DIR / f"screen_{datetime.now().strftime('%Y%m%d_%H%M%S')}.mp4")
                scrcpy_args += ["--record", fname]
            elif preset == "custom":
                if body.get("maxSize"):
                    scrcpy_args += ["--max-size", str(body["maxSize"])]
                if body.get("bitrate"):
                    scrcpy_args += ["--video-bit-rate", str(body["bitrate"])]
                if body.get("maxFps"):
                    scrcpy_args += ["--max-fps", str(body["maxFps"])]
                if body.get("noAudio"):
                    scrcpy_args += ["--no-audio"]
                if body.get("screenOff"):
                    scrcpy_args += ["--turn-screen-off", "--stay-awake"]
                if body.get("recordFile"):
                    scrcpy_args += ["--record", str(body["recordFile"])]

            creationflags = subprocess.DETACHED_PROCESS if IS_WINDOWS else 0
            try:
                subprocess.Popen(
                    scrcpy_args,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    creationflags=creationflags,
                )
                self.send_json({"ok": True, "message": f"Launched scrcpy ({preset}) for {serial}."})
            except Exception as exc:
                self.send_json({"ok": False, "error": str(exc)})
            return

        if path == "/api/screenshot":
            serial = str(body.get("serial", "")).strip()
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."})
                return
            ts = datetime.now().strftime("%Y%m%d_%H%M%S")
            fname = f"screenshot_{ts}.png"
            remote = f"/sdcard/adb_helper_shot_{ts}.png"
            local = SCRIPT_DIR / fname
            code, _, err = run_adb(["-s", serial, "shell", "screencap", "-p", remote], timeout=15)
            if code != 0:
                self.send_json({"ok": False, "error": err or "Failed to capture screenshot."})
                return
            p_code, _, p_err = run_adb(["-s", serial, "pull", remote, str(local)], timeout=15)
            run_adb(["-s", serial, "shell", "rm", "-f", remote], timeout=6)
            if p_code != 0 or not local.exists():
                self.send_json({"ok": False, "error": p_err or "Failed to pull screenshot."})
                return
            self.send_json({"ok": True, "file": fname, "path": str(local), "url": f"/api/screenshot-file/{fname}"})
            return

        if path == "/api/install":
            serial = str(body.get("serial", "")).strip()
            apk_path = str(body.get("path", "")).strip().strip('"').strip("'")
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."})
                return
            if not apk_path or not Path(apk_path).is_file():
                self.send_json({"ok": False, "error": f"APK file not found: {apk_path}"})
                return
            code, out, err = run_adb(["-s", serial, "install", "-r", apk_path], timeout=90)
            self.send_json({"ok": code == 0, "message": out or err or "Install finished."})
            return

        if path == "/api/transfer":
            serial = str(body.get("serial", "")).strip()
            direction = str(body.get("direction", "push"))
            src = str(body.get("source", "")).strip().strip('"').strip("'")
            dst = str(body.get("destination", "")).strip().strip('"').strip("'")
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."})
                return
            if not src:
                self.send_json({"ok": False, "error": "Source path is required."})
                return
            if direction == "push":
                if not Path(src).exists():
                    self.send_json({"ok": False, "error": f"Local path not found: {src}"})
                    return
                dst = dst or "/sdcard/Download/"
                code, out, err = run_adb(["-s", serial, "push", src, dst], timeout=120)
            else:
                dst = dst or str(SCRIPT_DIR)
                code, out, err = run_adb(["-s", serial, "pull", src, dst], timeout=120)
            self.send_json({"ok": code == 0, "message": out or err or "Transfer finished."})
            return

        if path == "/api/package-action":
            serial = str(body.get("serial", "")).strip()
            pkg = str(body.get("package", "")).strip()
            action = str(body.get("action", "")).strip()
            if not serial or not pkg:
                self.send_json({"ok": False, "error": "Device and package name are required."})
                return
            if action == "clear":
                code, out, err = run_adb(["-s", serial, "shell", "pm", "clear", pkg], timeout=15)
            elif action == "stop":
                code, out, err = run_adb(["-s", serial, "shell", "am", "force-stop", pkg], timeout=10)
            elif action == "uninstall":
                code, out, err = run_adb(["-s", serial, "uninstall", pkg], timeout=30)
            else:
                self.send_json({"ok": False, "error": f"Unknown action: {action}"})
                return
            self.send_json({"ok": code == 0, "message": out or err or f"Completed {action} for {pkg}."})
            return

        if path == "/api/reboot":
            serial = str(body.get("serial", "")).strip()
            mode = str(body.get("mode", "normal"))
            if not serial:
                self.send_json({"ok": False, "error": "Select a connected device first."})
                return
            args = ["-s", serial, "reboot"] if mode == "normal" else ["-s", serial, "reboot", mode]
            code, out, err = run_adb(args, timeout=10)
            self.send_json({"ok": code == 0, "message": out or err or f"Rebooting device ({mode})..."})
            return

        self.send_error(HTTPStatus.NOT_FOUND)


def find_free_port(preferred=8765):
    for port in (preferred, 0):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            try:
                s.bind(("127.0.0.1", port))
                return s.getsockname()[1]
            except OSError:
                continue
    return 8765


def main():
    no_browser = "--no-browser" in sys.argv
    port = find_free_port(8765)
    url = f"http://127.0.0.1:{port}"
    server = ThreadingHTTPServer(("127.0.0.1", port), AdbGuiHandler)

    print(f"ADB Helper GUI running at {url}")
    print("Press Ctrl+C to stop.")

    if not no_browser:
        threading.Timer(0.4, lambda: webbrowser.open(url)).start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down ADB Helper GUI.")
        server.shutdown()


if __name__ == "__main__":
    main()
