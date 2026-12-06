#!/usr/bin/env bash
# =============================================================
#  ADB Helper Tool (Linux / macOS)
#  Features:
#    1) USB -> TCP/IP (wireless switch)
#    2) Connect directly by IP:Port (with recent history)
#    3) QR Code Pairing (Android 11+)
#    4) List devices
#    5) Disconnect all
#    6) Mirror phone screen (scrcpy)
#    7) Device tools (info, screenshot, APK, reboot, ADB server)
# =============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECENT_FILE="$SCRIPT_DIR/recent-devices.json"

# ANSI colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
DARKYELLOW='\033[0;33m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
GRAY='\033[0;37m'
DARKGRAY='\033[0;90m'
NC='\033[0m'

find_python() {
    if command -v python3 >/dev/null 2>&1; then
        echo "python3"
    elif command -v python >/dev/null 2>&1; then
        echo "python"
    else
        echo ""
    fi
}

get_ready_device_count() {
    if ! command -v adb >/dev/null 2>&1; then
        echo "N/A"
        return
    fi
    adb devices 2>/dev/null | tail -n +2 | awk '$2=="device" && $1 !~ /_adb-tls/ {c++} END {print c+0}'
}

save_recent_device() {
    local endpoint="$1"
    local py
    py="$(find_python)"
    [ -z "$endpoint" ] || [ -z "$py" ] && return
    "$py" - "$RECENT_FILE" "$endpoint" <<'PYEOF' 2>/dev/null
import json, sys, os
from datetime import datetime

path, endpoint = sys.argv[1], sys.argv[2]
items = []
if os.path.exists(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, list):
                items = [x for x in data if isinstance(x, dict) and x.get("endpoint") != endpoint]
    except Exception:
        items = []

items.insert(0, {"endpoint": endpoint, "lastUsed": datetime.now().strftime("%Y-%m-%d %H:%M")})
with open(path, "w", encoding="utf-8") as f:
    json.dump(items[:10], f, indent=2)
PYEOF
}

connect_adb_endpoint() {
    local endpoint="$1"
    local out
    out="$(adb connect "$endpoint" 2>&1)"
    echo "  $out"
    if echo "$out" | grep -Eiq 'connected to|already connected'; then
        save_recent_device "$endpoint"
    fi
}

show_menu() {
    clear
    local adb_text adb_color scrcpy_text scrcpy_color dev_count dev_color

    if command -v adb >/dev/null 2>&1; then
        adb_text="OK"; adb_color="$GREEN"
    else
        adb_text="MISSING"; adb_color="$RED"
    fi

    if command -v scrcpy >/dev/null 2>&1; then
        scrcpy_text="OK"; scrcpy_color="$GREEN"
    else
        scrcpy_text="MISSING"; scrcpy_color="$DARKYELLOW"
    fi

    dev_count="$(get_ready_device_count)"
    if [[ "$dev_count" =~ ^[1-9][0-9]*$ ]]; then
        dev_color="$CYAN"
    else
        dev_color="$DARKGRAY"
    fi

    echo ""
    echo -e "  ${CYAN}╔══════════════════════════════════╗${NC}"
    echo -e "  ${CYAN}║        ADB Helper Tool           ║${NC}"
    echo -e "  ${CYAN}╚══════════════════════════════════╝${NC}"
    echo -e "  ${DARKGRAY}ADB: ${adb_color}${adb_text}${DARKGRAY}  |  scrcpy: ${scrcpy_color}${scrcpy_text}${DARKGRAY}  |  Devices: ${dev_color}${dev_count}${NC}"
    echo ""
    echo -e "  ${GREEN}[1]  USB  ->  TCP/IP  (port 55555)${NC}"
    echo -e "  ${GREEN}[2]  Connect by IP : Port${NC}"
    echo -e "  ${GREEN}[3]  Pair with QR Code  (Android 11+)${NC}"
    echo -e "  ${YELLOW}[4]  List connected devices${NC}"
    echo -e "  ${YELLOW}[5]  Disconnect all${NC}"
    echo -e "  ${MAGENTA}[6]  Mirror phone screen  (scrcpy)${NC}"
    echo -e "  ${CYAN}[7]  Device tools  (info, screenshot, APK, reboot)${NC}"
    echo -e "  ${RED}[Q]  Quit${NC}"
    echo ""
}

# ------------------------------------------------------------------
# Helper: Select a ready ADB device -> sets SELECTED_SERIAL
# ------------------------------------------------------------------
select_ready_device() {
    SELECTED_SERIAL=""
    local lines unauth offline
    lines="$(adb devices 2>/dev/null | tail -n +2 | grep -v '^[[:space:]]*$')"

    unauth="$(echo "$lines" | grep -cE '[[:space:]]unauthorized[[:space:]]*$')"
    offline="$(echo "$lines" | grep -cE '[[:space:]]offline[[:space:]]*$')"

    if [ "$unauth" -gt 0 ]; then
        echo -e "  ${DARKYELLOW}[!] Unauthorized device detected — accept the USB Debugging prompt on your phone.${NC}"
    fi
    if [ "$offline" -gt 0 ]; then
        echo -e "  ${DARKYELLOW}[!] Offline device detected — try reconnecting it.${NC}"
    fi

    local -a devices=()
    while IFS= read -r serial; do
        [ -n "$serial" ] && devices+=("$serial")
    done < <(echo "$lines" | awk '$2=="device" && $1 !~ /_adb-tls/ {print $1}' | sort -u)

    if [ "${#devices[@]}" -gt 1 ]; then
        echo -e "  ${YELLOW}Multiple devices found:${NC}"
        local i
        for i in "${!devices[@]}"; do
            echo -e "    ${CYAN}[$((i + 1))]  ${devices[$i]}${NC}"
        done
        local pick
        read -rp "  Choose device number: " pick
        if [[ ! "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#devices[@]}" ]; then
            echo -e "  ${RED}[-] Invalid device selection.${NC}"
            return 1
        fi
        SELECTED_SERIAL="${devices[$((pick - 1))]}"
        return 0
    elif [ "${#devices[@]}" -eq 1 ]; then
        SELECTED_SERIAL="${devices[0]}"
        echo -e "  ${CYAN}[+] Device: $SELECTED_SERIAL${NC}"
        return 0
    else
        echo -e "  ${RED}[-] No ready device connected. Connect first via USB or Wi-Fi.${NC}"
        return 1
    fi
}

# ------------------------------------------------------------------
# 1) Switch connected USB device to TCP/IP on port 55555
# ------------------------------------------------------------------
switch_usb_to_tcpip() {
    echo ""
    echo -e "  ${YELLOW}[*] Detecting USB device IP address ...${NC}"

    local ip=""
    ip="$(adb -d shell ip -f inet addr show wlan0 2>/dev/null | grep -oE 'inet [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
    if [ -z "$ip" ]; then
        ip="$(adb -d shell ip route 2>/dev/null | grep -oE 'src [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
    fi

    echo -e "  ${YELLOW}[*] Switching USB device to TCP/IP mode on port 55555 ...${NC}"
    if ! adb -d tcpip 55555 >/dev/null 2>&1; then
        echo -e "  ${RED}[-] Failed. Make sure a single device is connected via USB with USB Debugging ON.${NC}"
        return
    fi

    echo -e "  ${GREEN}[+] TCP/IP mode enabled. You can unplug the USB cable now.${NC}"
    sleep 2

    if [ -n "$ip" ]; then
        echo -e "  ${CYAN}[+] Device IP detected: $ip${NC}"
        local ans
        read -rp "  Connect to ${ip}:55555 now? (y/n): " ans
        if [[ "${ans,,}" == "y" ]]; then
            connect_adb_endpoint "${ip}:55555"
        fi
    else
        echo -e "  ${DARKYELLOW}[!] Could not auto-detect IP. Enter it manually.${NC}"
        read -rp "  Device IP: " ip
        ip="${ip// /}"
        if [ -z "$ip" ]; then
            echo -e "  ${RED}[-] No IP entered. Skipping connect.${NC}"
            return
        fi
        connect_adb_endpoint "${ip}:55555"
    fi
}

# ------------------------------------------------------------------
# 2) Direct connect by IP and port (with Recent Devices history)
# ------------------------------------------------------------------
connect_by_ip() {
    echo ""
    local py
    py="$(find_python)"
    if [ -n "$py" ] && [ -f "$RECENT_FILE" ]; then
        local -a endpoints=()
        local -a timestamps=()
        while IFS=$'\t' read -r ep ts; do
            [ -n "$ep" ] && endpoints+=("$ep") && timestamps+=("$ts")
        done < <("$py" - "$RECENT_FILE" <<'PYEOF' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        for item in json.load(f):
            if isinstance(item, dict) and item.get("endpoint"):
                print(f"{item['endpoint']}\t{item.get('lastUsed', '')}")
except Exception:
    pass
PYEOF
)

        if [ "${#endpoints[@]}" -gt 0 ]; then
            echo -e "  ${CYAN}Recent devices:${NC}"
            local i
            for i in "${!endpoints[@]}"; do
                printf "    [%d]  %-22s (%s)\n" "$((i + 1))" "${endpoints[$i]}" "${timestamps[$i]}"
            done
            echo -e "    ${GREEN}[0]  Enter new IP : Port${NC}"
            echo -e "    ${DARKYELLOW}[C]  Clear history${NC}"
            echo ""
            local sel
            read -rp "  Choose device or [0] for new: " sel
            sel="${sel// /}"

            if [[ "${sel^^}" == "C" ]]; then
                rm -f "$RECENT_FILE"
                echo -e "  ${GREEN}[+] Recent devices history cleared.${NC}"
                return
            fi

            if [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#endpoints[@]}" ]; then
                local ep="${endpoints[$((sel - 1))]}"
                echo -e "  ${YELLOW}[*] Connecting to $ep ...${NC}"
                connect_adb_endpoint "$ep"
                return
            elif [ -n "$sel" ] && [ "$sel" != "0" ]; then
                echo -e "  ${RED}[-] Invalid selection.${NC}"
                return
            fi
            echo ""
        fi
    fi

    local ip port
    read -rp "  Enter IP address: " ip
    ip="${ip// /}"
    if [ -z "$ip" ]; then
        echo -e "  ${RED}[-] IP address cannot be empty.${NC}"
        return
    fi

    read -rp "  Enter port  (press Enter for 5555): " port
    port="${port// /}"
    [ -z "$port" ] && port="5555"

    if [[ ! "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        echo -e "  ${RED}[-] Invalid port number: $port${NC}"
        return
    fi

    echo -e "  ${YELLOW}[*] Connecting to ${ip}:${port} ...${NC}"
    connect_adb_endpoint "${ip}:${port}"
}

# ------------------------------------------------------------------
# 3) QR Code Pairing (Android 11+)
# ------------------------------------------------------------------
pair_with_qr() {
    echo ""
    echo -e "  ${YELLOW}[*] QR Code Pairing — Android 11 and above${NC}"
    echo -e "  ${DARKGRAY}─────────────────────────────────────────────────────────${NC}"
    echo -e "  ${GRAY}On your phone:${NC}"
    echo -e "  ${GRAY}  Settings > Developer Options > Wireless Debugging${NC}"
    echo -e "  ${GRAY}  Tap  'Pair device with QR code'  then scan the code below${NC}"
    echo -e "  ${DARKGRAY}─────────────────────────────────────────────────────────${NC}"
    echo ""

    local py
    py="$(find_python)"
    if [ -z "$py" ]; then
        echo -e "  ${RED}[-] Python 3 is required for QR rendering and mDNS auto-discovery.${NC}"
        return
    fi

    local svc_name password qr_data
    svc_name="adbwifi$("$py" -c 'import random,string; print("".join(random.choices(string.digits, k=6)))')"
    password="$("$py" -c 'import random,string; print("".join(random.choices(string.ascii_letters+string.digits, k=12)))')"
    qr_data="WIFI:T:ADB;S:${svc_name};P:${password};;"

    echo -e "  ${DARKGRAY}QR payload: $qr_data${NC}"
    echo ""

    if ! "$py" -c "import qrcode" >/dev/null 2>&1; then
        echo -e "  ${YELLOW}[*] Installing Python 'qrcode' library ...${NC}"
        "$py" -m pip install qrcode --quiet
    fi

    echo -e "  ${CYAN}Scan this QR code with your phone:${NC}"
    echo ""
    "$py" - "$qr_data" <<'PYEOF'
import qrcode, sys
qr = qrcode.QRCode(border=2)
qr.add_data(sys.argv[1])
qr.make(fit=True)
qr.print_ascii(invert=True)
PYEOF
    echo ""

    mdns_discover() {
        local target_name="$1"
        local svc_type="$2"
        local target_ip="${3:-}"
        local short_type="${svc_type%.local.}"

        adb start-server >/dev/null 2>&1
        if adb mdns services >/dev/null 2>&1; then
            local i ep
            for ((i = 0; i < 120; i++)); do
                ep="$(adb mdns services 2>/dev/null | awk -v tname="$target_name" -v stype="$short_type" -v tip="$target_ip" '
                    NR > 1 && NF >= 3 {
                        if (index($2, stype) > 0 && (tname == "*" || index($1, tname) > 0) && (tip == "" || index($3, tip ":") == 1)) {
                            print $3; exit
                        }
                    }')"
                if [ -n "$ep" ]; then
                    echo "$ep"
                    return
                fi
                sleep 0.5
            done
            echo "TIMEOUT"
            return
        fi

        if ! "$py" -c "import zeroconf" >/dev/null 2>&1; then
            "$py" -m pip install zeroconf --quiet >/dev/null 2>&1
        fi
        "$py" - "$target_name" "$svc_type" "$target_ip" <<'PYEOF'
import sys, time, socket
from zeroconf import Zeroconf, ServiceBrowser

target_name = sys.argv[1]
service_type = sys.argv[2]
target_ip = sys.argv[3] if len(sys.argv) > 3 else ""
result = {}

class Listener:
    def _inspect(self, zc, svc_type, name):
        info = zc.get_service_info(svc_type, name)
        if info and (target_name == '*' or target_name in name):
            addrs = [socket.inet_ntoa(a) for a in info.addresses if len(a) == 4]
            for addr in addrs:
                if not target_ip or addr == target_ip:
                    result['ip'] = addr
                    result['port'] = info.port
                    return
    def add_service(self, zc, svc_type, name): self._inspect(zc, svc_type, name)
    def update_service(self, zc, svc_type, name): self._inspect(zc, svc_type, name)
    def remove_service(self, *a): pass

zc = Zeroconf()
ServiceBrowser(zc, service_type, Listener())
for _ in range(150):
    if result:
        print(f"{result['ip']}:{result['port']}")
        break
    time.sleep(0.2)
zc.close()
if not result:
    print("TIMEOUT")
PYEOF
    }

    echo -e "  ${YELLOW}[*] Waiting for phone to broadcast after QR scan ...${NC}"
    echo -e "  ${DARKGRAY}    (Scan the QR code now if you haven't already)${NC}"
    echo ""

    local pair_result pair_ip pair_port
    pair_result="$(mdns_discover "$svc_name" "_adb-tls-pairing._tcp.local." | tail -n 1 | tr -d '\r')"

    if [ "$pair_result" = "TIMEOUT" ] || [ -z "$pair_result" ]; then
        echo -e "  ${DARKYELLOW}[-] Auto-discovery timed out. Enter manually:${NC}"
        read -rp "  Phone IP: " pair_ip
        read -rp "  Pairing port: " pair_port
        pair_ip="${pair_ip// /}"; pair_port="${pair_port// /}"
        if [ -z "$pair_ip" ] || [ -z "$pair_port" ]; then
            echo -e "  ${RED}[-] IP and pairing port are required. Aborting.${NC}"
            return
        fi
        pair_result="${pair_ip}:${pair_port}"
    else
        echo -e "  ${GREEN}[+] Found device: $pair_result${NC}"
        pair_ip="${pair_result%%:*}"
    fi

    echo -e "  ${YELLOW}[*] Pairing with $pair_result ...${NC}"
    if adb pair "$pair_result" "$password"; then
        echo -e "  ${GREEN}[+] Paired! Waiting for connection port ...${NC}"
        sleep 1

        local conn_result conn_port
        conn_result="$(mdns_discover "*" "_adb-tls-connect._tcp.local." "$pair_ip" | tail -n 1 | tr -d '\r')"

        if [ "$conn_result" = "TIMEOUT" ] || [ -z "$conn_result" ]; then
            echo -e "  ${DARKYELLOW}[!] Could not auto-detect connection port.${NC}"
            read -rp "  Enter connection port shown in Wireless Debugging: " conn_port
            conn_port="${conn_port// /}"
            if [ -z "$conn_port" ]; then
                echo -e "  ${RED}[-] Connection port is required. Aborting.${NC}"
                return
            fi
            conn_result="${pair_ip}:${conn_port}"
        else
            echo -e "  ${GREEN}[+] Connection endpoint: $conn_result${NC}"
        fi

        echo -e "  ${YELLOW}[*] Connecting to $conn_result ...${NC}"
        connect_adb_endpoint "$conn_result"
    else
        echo -e "  ${RED}[-] Pairing failed. Make sure phone is on the same Wi-Fi network.${NC}"
    fi
}

# ------------------------------------------------------------------
# 4) List devices
# ------------------------------------------------------------------
list_devices() {
    echo ""
    echo -e "  ${YELLOW}[*] Connected devices:${NC}"
    echo ""
    adb devices -l
}

# ------------------------------------------------------------------
# 5) Disconnect all
# ------------------------------------------------------------------
disconnect_all() {
    echo ""
    echo -e "  ${YELLOW}[*] Disconnecting all wireless connections ...${NC}"
    adb disconnect
    echo -e "  ${GREEN}[+] Done.${NC}"
}

# ------------------------------------------------------------------
# 6) Mirror phone screen via scrcpy
# ------------------------------------------------------------------
mirror_screen() {
    echo ""
    if ! command -v scrcpy >/dev/null 2>&1; then
        echo -e "  ${DARKYELLOW}[!] scrcpy not found in PATH.${NC}"
        echo -e "  ${DARKGRAY}    Install via your package manager (e.g. sudo apt install scrcpy / brew install scrcpy)${NC}"
        return
    fi

    select_ready_device || return
    local serial="$SELECTED_SERIAL"

    echo ""
    echo -e "  ${GRAY}Launch options:${NC}"
    echo -e "  ${CYAN}[1]  Quick launch        (full quality)${NC}"
    echo -e "  ${CYAN}[2]  Performance         (1280p, 4M bitrate, 60fps — good for Wi-Fi)${NC}"
    echo -e "  ${CYAN}[3]  Screen-off & Awake  (turns phone screen off, stays awake)${NC}"
    echo -e "  ${CYAN}[4]  Record screen       (saves to screen_YYYYMMDD_HHmmss.mp4)${NC}"
    echo -e "  ${CYAN}[5]  Custom              (resolution, bitrate, FPS, audio, screen-off, record)${NC}"
    echo ""
    local mode
    read -rp "  Choose mode: " mode

    local -a scrcpy_args=()
    [ -n "$serial" ] && scrcpy_args+=(-s "$serial")

    case "${mode// /}" in
        1) ;;
        2) scrcpy_args+=(--max-size 1280 --video-bit-rate 4M --max-fps 60) ;;
        3) scrcpy_args+=(--turn-screen-off --stay-awake) ;;
        4)
            local fname="$SCRIPT_DIR/screen_$(date +%Y%m%d_%H%M%S).mp4"
            scrcpy_args+=(--record "$fname")
            echo -e "  ${DARKGRAY}[+] Recording to: $fname${NC}"
            ;;
        5)
            local res bitrate fps no_audio scr_off record
            read -rp "  Max resolution   (e.g. 1280, Enter = full): " res
            read -rp "  Bitrate          (e.g. 8M,   Enter = default): " bitrate
            read -rp "  Max FPS          (e.g. 60,   Enter = default): " fps
            read -rp "  Disable audio?   (y/n,       Enter = n): " no_audio
            read -rp "  Turn screen off? (y/n,       Enter = n): " scr_off
            read -rp "  Record to file?  (e.g. screen.mp4, Enter = no): " record
            [ -n "$res" ] && scrcpy_args+=(--max-size "$res")
            [ -n "$bitrate" ] && scrcpy_args+=(--video-bit-rate "$bitrate")
            [ -n "$fps" ] && scrcpy_args+=(--max-fps "$fps")
            [[ "${no_audio,,}" == "y" ]] && scrcpy_args+=(--no-audio)
            [[ "${scr_off,,}" == "y" ]] && scrcpy_args+=(--turn-screen-off --stay-awake)
            [ -n "$record" ] && scrcpy_args+=(--record "$record")
            ;;
        *) echo -e "  ${DARKYELLOW}[!] Invalid mode, launching with defaults.${NC}" ;;
    esac

    local bg
    read -rp "  Run scrcpy in background so menu stays usable? (y/n, Enter = y): " bg
    echo ""
    echo -e "  ${MAGENTA}[*] Launching scrcpy ...${NC}"
    if [[ "${bg,,}" == "n" ]]; then
        scrcpy "${scrcpy_args[@]}"
    else
        nohup scrcpy "${scrcpy_args[@]}" >/dev/null 2>&1 &
        echo -e "  ${GREEN}[+] scrcpy launched in background.${NC}"
    fi
}

# ------------------------------------------------------------------
# 7) Device tools submenu
# ------------------------------------------------------------------
show_device_tools() {
    echo ""
    echo -e "  ${CYAN}Device Tools:${NC}"
    echo -e "  ${GRAY}[1]  Device info        (model, Android, battery, IP)${NC}"
    echo -e "  ${GRAY}[2]  Take screenshot    (saves PNG to tool folder)${NC}"
    echo -e "  ${GRAY}[3]  Install APK        (drag & drop or paste path)${NC}"
    echo -e "  ${GRAY}[4]  File transfer      (push to phone / pull from phone)${NC}"
    echo -e "  ${GRAY}[5]  App manager        (search, uninstall, clear data)${NC}"
    echo -e "  ${GRAY}[6]  Live Logcat        (optional filter, Ctrl+C to stop)${NC}"
    echo -e "  ${GRAY}[7]  Reboot device      (normal / recovery / bootloader)${NC}"
    echo -e "  ${YELLOW}[8]  Restart ADB server (kill-server + start-server)${NC}"
    echo -e "  ${DARKGRAY}[0]  Back to main menu${NC}"
    echo ""
    local tool_choice
    read -rp "  Choose tool: " tool_choice
    tool_choice="${tool_choice// /}"

    [ -z "$tool_choice" ] || [ "$tool_choice" = "0" ] && return

    if [ "$tool_choice" = "8" ]; then
        echo -e "  ${YELLOW}[*] Restarting ADB server ...${NC}"
        adb kill-server 2>/dev/null
        adb start-server
        echo -e "  ${GREEN}[+] ADB server restarted.${NC}"
        return
    fi

    select_ready_device || return
    local serial="$SELECTED_SERIAL"

    case "$tool_choice" in
        1)
            echo ""
            echo -e "  ${YELLOW}[*] Fetching device info ...${NC}"
            local brand model android sdk battery resolution dev_ip
            brand="$(adb -s "$serial" shell getprop ro.product.manufacturer 2>/dev/null | tr -d '\r')"
            model="$(adb -s "$serial" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
            android="$(adb -s "$serial" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')"
            sdk="$(adb -s "$serial" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')"
            battery="$(adb -s "$serial" shell dumpsys battery 2>/dev/null | awk '/level:/ {print $2"%"; exit}')"
            [ -z "$battery" ] && battery="Unknown"
            resolution="$(adb -s "$serial" shell wm size 2>/dev/null | grep -oE '[0-9]+x[0-9]+' | head -n 1)"
            [ -z "$resolution" ] && resolution="Unknown"
            dev_ip="$(adb -s "$serial" shell ip -f inet addr show wlan0 2>/dev/null | grep -oE 'inet [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
            [ -z "$dev_ip" ] && dev_ip="Not connected"

            echo ""
            echo -e "  ${CYAN}Model      : $brand $model${NC}"
            echo -e "  ${CYAN}Android    : $android (API $sdk)${NC}"
            echo -e "  ${CYAN}Battery    : $battery${NC}"
            echo -e "  ${CYAN}Resolution : $resolution${NC}"
            echo -e "  ${CYAN}Wi-Fi IP   : $dev_ip${NC}"
            ;;
        2)
            local ts remote_path local_path
            ts="$(date +%Y%m%d_%H%M%S)"
            remote_path="/sdcard/adb_helper_shot_${ts}.png"
            local_path="$SCRIPT_DIR/screenshot_${ts}.png"
            echo -e "  ${YELLOW}[*] Capturing screenshot ...${NC}"
            if adb -s "$serial" shell screencap -p "$remote_path"; then
                adb -s "$serial" pull "$remote_path" "$local_path" >/dev/null
                adb -s "$serial" shell rm -f "$remote_path" 2>/dev/null
                if [ -f "$local_path" ]; then
                    echo -e "  ${GREEN}[+] Saved screenshot: $local_path${NC}"
                else
                    echo -e "  ${RED}[-] Failed to pull screenshot.${NC}"
                fi
            else
                echo -e "  ${RED}[-] Failed to capture screenshot.${NC}"
            fi
            ;;
        3)
            local apk_path
            read -rp "  Enter APK path (or drag & drop file here): " apk_path
            apk_path="${apk_path#\"}"
            apk_path="${apk_path%\"}"
            apk_path="${apk_path#\'}"
            apk_path="${apk_path%\'}"
            if [ -z "$apk_path" ] || [ ! -f "$apk_path" ]; then
                echo -e "  ${RED}[-] APK file not found: $apk_path${NC}"
                return
            fi
            echo -e "  ${YELLOW}[*] Installing APK ...${NC}"
            adb -s "$serial" install -r "$apk_path"
            ;;
        4)
            echo ""
            echo -e "  ${GRAY}File Transfer:${NC}"
            echo -e "  ${CYAN}[1]  Push  (PC -> Phone /sdcard/Download)${NC}"
            echo -e "  ${CYAN}[2]  Pull  (Phone -> PC)${NC}"
            local fmode
            read -rp "  Choose mode: " fmode
            case "${fmode// /}" in
                1)
                    local local_src remote_dest
                    read -rp "  Local file/folder path (or drag & drop): " local_src
                    local_src="${local_src#\"}"; local_src="${local_src%\"}"
                    local_src="${local_src#\'}"; local_src="${local_src%\'}"
                    if [ -z "$local_src" ] || [ ! -e "$local_src" ]; then
                        echo -e "  ${RED}[-] Local path not found: $local_src${NC}"
                        return
                    fi
                    read -rp "  Phone destination (Enter = /sdcard/Download/): " remote_dest
                    [ -z "$remote_dest" ] && remote_dest="/sdcard/Download/"
                    echo -e "  ${YELLOW}[*] Pushing to $remote_dest ...${NC}"
                    adb -s "$serial" push "$local_src" "$remote_dest"
                    ;;
                2)
                    local remote_src local_dest
                    read -rp "  Phone path (e.g. /sdcard/Download/file.pdf): " remote_src
                    if [ -z "$remote_src" ]; then
                        echo -e "  ${RED}[-] Phone path cannot be empty.${NC}"
                        return
                    fi
                    read -rp "  Local destination (Enter = tool folder): " local_dest
                    local_dest="${local_dest#\"}"; local_dest="${local_dest%\"}"
                    local_dest="${local_dest#\'}"; local_dest="${local_dest%\'}"
                    [ -z "$local_dest" ] && local_dest="$SCRIPT_DIR"
                    echo -e "  ${YELLOW}[*] Pulling $remote_src ...${NC}"
                    adb -s "$serial" pull "$remote_src" "$local_dest"
                    ;;
                *) echo -e "  ${DARKYELLOW}[-] Cancelled.${NC}" ;;
            esac
            ;;
        5)
            echo ""
            local query
            read -rp "  Search package name (Enter = list 3rd-party apps): " query
            local -a pkgs=()
            while IFS= read -r p; do
                [ -n "$p" ] && pkgs+=("$p")
            done < <(adb -s "$serial" shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://' | grep -iF "$query" | sort)

            if [ "${#pkgs[@]}" -eq 0 ]; then
                echo -e "  ${DARKYELLOW}[-] No matching 3rd-party packages found.${NC}"
                return
            fi

            echo ""
            local max_show="${#pkgs[@]}"
            [ "$max_show" -gt 30 ] && max_show=30
            local i
            for ((i = 0; i < max_show; i++)); do
                printf "    [%2d]  %s\n" "$((i + 1))" "${pkgs[$i]}"
            done
            if [ "${#pkgs[@]}" -gt "$max_show" ]; then
                echo -e "    ${DARKGRAY}... showing $max_show of ${#pkgs[@]} (narrow your search)${NC}"
            fi

            echo ""
            local pick
            read -rp "  Select package number (Enter = cancel): " pick
            pick="${pick// /}"
            [ -z "$pick" ] && return
            if [[ ! "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "$max_show" ]; then
                echo -e "  ${RED}[-] Invalid package selection.${NC}"
                return
            fi
            local pkg="${pkgs[$((pick - 1))]}"

            echo ""
            echo -e "  ${YELLOW}Selected: $pkg${NC}"
            echo -e "  ${CYAN}[1]  Clear app data  (pm clear)${NC}"
            echo -e "  ${CYAN}[2]  Force stop      (am force-stop)${NC}"
            echo -e "  ${RED}[3]  Uninstall app   (adb uninstall)${NC}"
            local act
            read -rp "  Choose action: " act
            case "${act// /}" in
                1) adb -s "$serial" shell pm clear "$pkg" ;;
                2) adb -s "$serial" shell am force-stop "$pkg" && echo -e "  ${GREEN}[+] Force-stopped $pkg${NC}" ;;
                3)
                    local confirm
                    read -rp "  Confirm uninstall '$pkg'? (y/n): " confirm
                    if [[ "${confirm,,}" == "y" ]]; then
                        adb -s "$serial" uninstall "$pkg"
                    else
                        echo -e "  ${DARKYELLOW}[-] Cancelled.${NC}"
                    fi
                    ;;
                *) echo -e "  ${DARKYELLOW}[-] Cancelled.${NC}" ;;
            esac
            ;;
        6)
            echo ""
            local filter
            read -rp "  Filter keyword/tag (Enter = all, *:E = errors only): " filter
            echo -e "  ${YELLOW}[*] Starting Logcat (press Ctrl+C to stop) ...${NC}"
            echo ""
            if [ -z "$filter" ]; then
                adb -s "$serial" logcat -v time
            elif [[ "$filter" =~ ^[A-Za-z0-9_*.-]+:[VDIWEFS]$ ]]; then
                adb -s "$serial" logcat -v time "$filter" '*:S'
            else
                adb -s "$serial" logcat -v time | grep --line-buffered -iF "$filter"
            fi
            ;;
        7)
            echo ""
            echo -e "  ${GRAY}Reboot mode:${NC}"
            echo -e "  ${CYAN}[1]  Normal${NC}"
            echo -e "  ${YELLOW}[2]  Recovery${NC}"
            echo -e "  ${RED}[3]  Bootloader${NC}"
            local rmode
            read -rp "  Choose mode: " rmode
            case "${rmode// /}" in
                1) adb -s "$serial" reboot && echo -e "  ${GREEN}[+] Rebooting device ...${NC}" ;;
                2) adb -s "$serial" reboot recovery && echo -e "  ${GREEN}[+] Rebooting to recovery ...${NC}" ;;
                3) adb -s "$serial" reboot bootloader && echo -e "  ${GREEN}[+] Rebooting to bootloader ...${NC}" ;;
                *) echo -e "  ${DARKYELLOW}[-] Cancelled.${NC}" ;;
            esac
            ;;
        *)
            echo -e "  ${RED}[-] Invalid tool option.${NC}"
            ;;
    esac
}

# ------------------------------------------------------------------
# CLI Quick Commands (non-interactive flags)
# ------------------------------------------------------------------
show_cli_help() {
    cat <<EOF
ADB Helper Tool — CLI Usage

  ./adb-helper.sh                         Start interactive menu
  ./adb-helper.sh --usb                   Switch USB device to TCP/IP (55555) & auto-connect
  ./adb-helper.sh --connect <ip[:port]>   Connect to IP:Port (default port: 5555)
  ./adb-helper.sh --reconnect             Reconnect to most recent saved device
  ./adb-helper.sh --qr                    Start QR Code pairing (Android 11+)
  ./adb-helper.sh --list                  List connected devices
  ./adb-helper.sh --disconnect            Disconnect all wireless connections
  ./adb-helper.sh --mirror [mode]         Launch scrcpy (modes: quick, perf, screen-off, record)
  ./adb-helper.sh --screenshot            Capture screenshot to tool folder
  ./adb-helper.sh --info                  Show connected device info
  ./adb-helper.sh -h, --help              Show this help message
EOF
}

cli_quick_usb() {
    local ip=""
    ip="$(adb -d shell ip -f inet addr show wlan0 2>/dev/null | grep -oE 'inet [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
    [ -z "$ip" ] && ip="$(adb -d shell ip route 2>/dev/null | grep -oE 'src [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
    echo -e "  ${YELLOW}[*] Switching USB device to TCP/IP (55555) ...${NC}"
    if ! adb -d tcpip 55555 >/dev/null 2>&1; then
        echo -e "  ${RED}[-] Failed. Connect a single device via USB with USB Debugging ON.${NC}"
        exit 1
    fi
    sleep 2
    if [ -n "$ip" ]; then
        echo -e "  ${CYAN}[+] Connecting to ${ip}:55555 ...${NC}"
        connect_adb_endpoint "${ip}:55555"
    else
        echo -e "  ${DARKYELLOW}[!] TCP/IP enabled on 55555, but could not auto-detect IP.${NC}"
        exit 1
    fi
}

cli_quick_reconnect() {
    local py last_ep
    py="$(find_python)"
    if [ -z "$py" ] || [ ! -f "$RECENT_FILE" ]; then
        echo -e "  ${RED}[-] No recent devices found.${NC}"
        exit 1
    fi
    last_ep="$("$py" - "$RECENT_FILE" <<'PYEOF' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
        if data and isinstance(data[0], dict):
            print(data[0].get("endpoint", ""))
except Exception:
    pass
PYEOF
)"
    if [ -z "$last_ep" ]; then
        echo -e "  ${RED}[-] No recent devices found.${NC}"
        exit 1
    fi
    echo -e "  ${YELLOW}[*] Reconnecting to $last_ep ...${NC}"
    connect_adb_endpoint "$last_ep"
}

cli_quick_mirror() {
    local mode="${1:-quick}"
    if ! command -v scrcpy >/dev/null 2>&1; then
        echo -e "  ${RED}[-] scrcpy not found in PATH.${NC}"
        exit 1
    fi
    select_ready_device || exit 1
    local -a scrcpy_args=(-s "$SELECTED_SERIAL")
    case "$mode" in
        quick) ;;
        perf) scrcpy_args+=(--max-size 1280 --video-bit-rate 4M --max-fps 60) ;;
        screen-off) scrcpy_args+=(--turn-screen-off --stay-awake) ;;
        record)
            local fname="$SCRIPT_DIR/screen_$(date +%Y%m%d_%H%M%S).mp4"
            scrcpy_args+=(--record "$fname")
            echo -e "  ${DARKGRAY}[+] Recording to: $fname${NC}"
            ;;
        *)
            echo -e "  ${RED}[-] Unknown mirror mode '$mode'. Use: quick, perf, screen-off, record${NC}"
            exit 1
            ;;
    esac
    echo -e "  ${MAGENTA}[*] Launching scrcpy ($mode) ...${NC}"
    nohup scrcpy "${scrcpy_args[@]}" >/dev/null 2>&1 &
    echo -e "  ${GREEN}[+] scrcpy launched in background.${NC}"
}

cli_quick_screenshot() {
    select_ready_device || exit 1
    local ts remote_path local_path
    ts="$(date +%Y%m%d_%H%M%S)"
    remote_path="/sdcard/adb_helper_shot_${ts}.png"
    local_path="$SCRIPT_DIR/screenshot_${ts}.png"
    if adb -s "$SELECTED_SERIAL" shell screencap -p "$remote_path"; then
        adb -s "$SELECTED_SERIAL" pull "$remote_path" "$local_path" >/dev/null
        adb -s "$SELECTED_SERIAL" shell rm -f "$remote_path" 2>/dev/null
        echo -e "  ${GREEN}[+] Saved screenshot: $local_path${NC}"
    else
        echo -e "  ${RED}[-] Failed to capture screenshot.${NC}"
        exit 1
    fi
}

cli_quick_info() {
    select_ready_device || exit 1
    local serial="$SELECTED_SERIAL"
    local brand model android sdk battery resolution dev_ip
    brand="$(adb -s "$serial" shell getprop ro.product.manufacturer 2>/dev/null | tr -d '\r')"
    model="$(adb -s "$serial" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
    android="$(adb -s "$serial" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')"
    sdk="$(adb -s "$serial" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')"
    battery="$(adb -s "$serial" shell dumpsys battery 2>/dev/null | awk '/level:/ {print $2"%"; exit}')"
    [ -z "$battery" ] && battery="Unknown"
    resolution="$(adb -s "$serial" shell wm size 2>/dev/null | grep -oE '[0-9]+x[0-9]+' | head -n 1)"
    [ -z "$resolution" ] && resolution="Unknown"
    dev_ip="$(adb -s "$serial" shell ip -f inet addr show wlan0 2>/dev/null | grep -oE 'inet [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1)"
    [ -z "$dev_ip" ] && dev_ip="Not connected"
    echo -e "  ${CYAN}Model      : $brand $model${NC}"
    echo -e "  ${CYAN}Android    : $android (API $sdk)${NC}"
    echo -e "  ${CYAN}Battery    : $battery${NC}"
    echo -e "  ${CYAN}Resolution : $resolution${NC}"
    echo -e "  ${CYAN}Wi-Fi IP   : $dev_ip${NC}"
}

if [ "$#" -gt 0 ]; then
    case "$1" in
        -h|--help) show_cli_help ;;
        --usb) cli_quick_usb ;;
        --connect)
            if [ -z "${2:-}" ]; then
                echo -e "  ${RED}[-] Usage: ./adb-helper.sh --connect <ip[:port]>${NC}"
                exit 1
            fi
            target="$2"
            [[ "$target" != *:* ]] && target="${target}:5555"
            connect_adb_endpoint "$target"
            ;;
        --reconnect) cli_quick_reconnect ;;
        --qr) pair_with_qr ;;
        --list) list_devices ;;
        --disconnect) disconnect_all ;;
        --mirror) cli_quick_mirror "${2:-quick}" ;;
        --screenshot) cli_quick_screenshot ;;
        --info) cli_quick_info ;;
        *)
            echo -e "  ${RED}[-] Unknown option: $1${NC}"
            show_cli_help
            exit 1
            ;;
    esac
    exit 0
fi

# ------------------------------------------------------------------
# Main loop
# ------------------------------------------------------------------
while true; do
    show_menu
    read -rp "  Choose an option: " choice

    case "${choice^^}" in
        1) switch_usb_to_tcpip ;;
        2) connect_by_ip ;;
        3) pair_with_qr ;;
        4) list_devices ;;
        5) disconnect_all ;;
        6) mirror_screen ;;
        7) show_device_tools ;;
        Q)
            echo ""
            echo -e "  ${CYAN}Bye!${NC}"
            echo ""
            exit 0
            ;;
        *)
            echo -e "  ${RED}[-] Invalid option, try again.${NC}"
            ;;
    esac

    echo ""
    read -n 1 -s -r -p "  Press any key to go back to menu ..."
done
