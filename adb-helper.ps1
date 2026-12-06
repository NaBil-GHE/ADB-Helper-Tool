# =============================================================
#  ADB Helper Tool
#  Features:
#    1) USB -> TCP/IP (wireless switch)
#    2) Connect directly by IP:Port
#    3) QR Code Pairing (Android 11+)
#    4) List devices
#    5) Disconnect all
#    6) Mirror phone screen (scrcpy)
#    7) Device tools (info, screenshot, APK, reboot, ADB server)
# =============================================================
param(
    [switch]$Help,
    [switch]$Usb,
    [string]$Connect,
    [switch]$Reconnect,
    [switch]$Qr,
    [switch]$List,
    [switch]$Disconnect,
    [switch]$Mirror,
    [ValidateSet('quick', 'perf', 'screen-off', 'record')]
    [string]$Mode = 'quick',
    [switch]$Screenshot,
    [switch]$Info
)

# ------------------------------------------------------------------
# Auto-resolve paths for adb and scrcpy from local folder
# ------------------------------------------------------------------
$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } `
    else { Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }

# Find local scrcpy folder (supports any version name)
$scrcpyDir = Get-ChildItem -Path $ScriptDir -Directory -Filter "scrcpy*" |`
    Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
$scrcpyExe = if ($scrcpyDir) { Join-Path $scrcpyDir "scrcpy.exe" } else { $null }
$localAdb = if ($scrcpyDir) { Join-Path $scrcpyDir "adb.exe" } else { $null }
$RecentDevicesFile = Join-Path $ScriptDir "recent-devices.json"

# Add scrcpy folder to session PATH so adb.exe & scrcpy.exe are found automatically
if ($scrcpyDir -and $env:PATH -notlike "*$scrcpyDir*") {
    $env:PATH = $scrcpyDir + ";" + $env:PATH
}

# Use local adb if system adb not found
if (-not (Get-Command adb -ErrorAction SilentlyContinue) -and $localAdb -and (Test-Path $localAdb)) {
    Set-Alias -Name adb -Value $localAdb -Scope Global
}

function Get-ReadyDeviceCount {
    if (-not (Get-Command adb -ErrorAction SilentlyContinue)) { return $null }
    $lines = adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_ -match '^\S+\s+device\s*$' -and $_ -notmatch '_adb-tls' }
    return @($lines).Count
}

function Get-RecentDevices {
    if (-not (Test-Path $RecentDevicesFile)) { return @() }
    try {
        $raw = Get-Content -Path $RecentDevicesFile -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $parsed = $raw | ConvertFrom-Json
        return @($parsed)
    }
    catch {
        return @()
    }
}

function Save-RecentDevice {
    param([string]$Endpoint)
    if ([string]::IsNullOrWhiteSpace($Endpoint)) { return }
    $list = @(Get-RecentDevices | Where-Object { $_.endpoint -ne $Endpoint })
    $entry = [PSCustomObject]@{
        endpoint = $Endpoint
        lastUsed = (Get-Date -Format "yyyy-MM-dd HH:mm")
    }
    $updated = @($entry) + $list | Select-Object -First 10
    try {
        ConvertTo-Json -InputObject @($updated) -Depth 2 | Set-Content -Path $RecentDevicesFile -Encoding UTF8
    }
    catch { }
}

function Connect-AdbEndpoint {
    param([string]$Endpoint)
    $out = (adb connect $Endpoint 2>&1) -join "`n"
    Write-Host "  $out"
    if ($out -match 'connected to|already connected') {
        Save-RecentDevice -Endpoint $Endpoint
    }
}

function Show-Menu {
    Clear-Host
    $hasAdb = [bool](Get-Command adb -ErrorAction SilentlyContinue)
    $hasScrcpy = ($scrcpyExe -and (Test-Path $scrcpyExe)) -or [bool](Get-Command scrcpy -ErrorAction SilentlyContinue)
    $devCount = Get-ReadyDeviceCount

    $adbText = if ($hasAdb) { "OK" } else { "MISSING" }
    $adbColor = if ($hasAdb) { "Green" } else { "Red" }
    $scrcpyText = if ($hasScrcpy) { "OK" } else { "MISSING" }
    $scrcpyColor = if ($hasScrcpy) { "Green" } else { "DarkYellow" }
    $devText = if ($null -eq $devCount) { "N/A" } else { "$devCount" }
    $devColor = if ($devCount -gt 0) { "Cyan" } else { "DarkGray" }

    Write-Host ""
    Write-Host "  ╔══════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "  ║        ADB Helper Tool           ║" -ForegroundColor Cyan
    Write-Host "  ╚══════════════════════════════════╝" -ForegroundColor Cyan
    Write-Host "  ADB: " -NoNewline -ForegroundColor DarkGray
    Write-Host $adbText -NoNewline -ForegroundColor $adbColor
    Write-Host "  |  scrcpy: " -NoNewline -ForegroundColor DarkGray
    Write-Host $scrcpyText -NoNewline -ForegroundColor $scrcpyColor
    Write-Host "  |  Devices: " -NoNewline -ForegroundColor DarkGray
    Write-Host $devText -ForegroundColor $devColor
    Write-Host ""
    Write-Host "  [1]  USB  ->  TCP/IP  (port 55555)" -ForegroundColor Green
    Write-Host "  [2]  Connect by IP : Port" -ForegroundColor Green
    Write-Host "  [3]  Pair with QR Code  (Android 11+)" -ForegroundColor Green
    Write-Host "  [4]  List connected devices" -ForegroundColor Yellow
    Write-Host "  [5]  Disconnect all" -ForegroundColor Yellow
    Write-Host "  [6]  Mirror phone screen  (scrcpy)" -ForegroundColor Magenta
    Write-Host "  [7]  Device tools  (info, screenshot, APK, reboot)" -ForegroundColor Cyan
    Write-Host "  [Q]  Quit" -ForegroundColor Red
    Write-Host ""
}

# ------------------------------------------------------------------
# 1) Switch connected USB device to TCP/IP on port 55555
# ------------------------------------------------------------------
function Switch-UsbToTcpIp {
    Write-Host ""
    Write-Host "  [*] Detecting USB device IP address ..." -ForegroundColor Yellow

    # Detect IP before switching to tcpip (adbd restarts on tcpip switch)
    $ip = $null
    $wlanOutput = (adb -d shell ip -f inet addr show wlan0 2>$null) -join "`n"
    if ($wlanOutput) {
        $match = [regex]::Match($wlanOutput, 'inet\s+(\d+\.\d+\.\d+\.\d+)')
        if ($match.Success) { $ip = $match.Groups[1].Value }
    }
    if (-not $ip) {
        $routeOutput = (adb -d shell ip route 2>$null) -join "`n"
        if ($routeOutput) {
            $match = [regex]::Match($routeOutput, 'src\s+(\d+\.\d+\.\d+\.\d+)')
            if ($match.Success) { $ip = $match.Groups[1].Value }
        }
    }

    Write-Host "  [*] Switching USB device to TCP/IP mode on port 55555 ..." -ForegroundColor Yellow
    adb -d tcpip 55555 | Out-Null

    if ($LASTEXITCODE -ne 0) {
        Write-Host "  [-] Failed. Make sure a single device is connected via USB with USB Debugging ON." -ForegroundColor Red
        return
    }

    Write-Host "  [+] TCP/IP mode enabled. You can unplug the USB cable now." -ForegroundColor Green
    Start-Sleep -Seconds 2

    if ($ip) {
        Write-Host "  [+] Device IP detected: $ip" -ForegroundColor Cyan
        $ans = (Read-Host "  Connect to ${ip}:55555 now? (y/n)").Trim().ToLower()
        if ($ans -eq 'y') {
            Connect-AdbEndpoint -Endpoint "${ip}:55555"
        }
    }
    else {
        Write-Host "  [!] Could not auto-detect IP. Enter it manually." -ForegroundColor DarkYellow
        $ip = (Read-Host "  Device IP").Trim()
        if ([string]::IsNullOrWhiteSpace($ip)) {
            Write-Host "  [-] No IP entered. Skipping connect." -ForegroundColor Red
            return
        }
        Connect-AdbEndpoint -Endpoint "${ip}:55555"
    }
}

# ------------------------------------------------------------------
# 2) Direct connect by IP and port (with Recent Devices history)
# ------------------------------------------------------------------
function Connect-ByIp {
    Write-Host ""
    $recent = @(Get-RecentDevices)
    if ($recent.Count -gt 0) {
        Write-Host "  Recent devices:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $recent.Count; $i++) {
            Write-Host ("    [{0}]  {1,-22} ({2})" -f ($i + 1), $recent[$i].endpoint, $recent[$i].lastUsed) -ForegroundColor Gray
        }
        Write-Host "    [0]  Enter new IP : Port" -ForegroundColor Green
        Write-Host "    [C]  Clear history" -ForegroundColor DarkYellow
        Write-Host ""
        $sel = (Read-Host "  Choose device or [0] for new").Trim()

        if ($sel.ToUpper() -eq 'C') {
            if (Test-Path $RecentDevicesFile) { Remove-Item -Path $RecentDevicesFile -Force -ErrorAction SilentlyContinue }
            Write-Host "  [+] Recent devices history cleared." -ForegroundColor Green
            return
        }

        $selNum = 0
        if ([int]::TryParse($sel, [ref]$selNum) -and $selNum -ge 1 -and $selNum -le $recent.Count) {
            $endpoint = $recent[$selNum - 1].endpoint
            Write-Host "  [*] Connecting to $endpoint ..." -ForegroundColor Yellow
            Connect-AdbEndpoint -Endpoint $endpoint
            return
        }
        elseif ($sel -ne '' -and $sel -ne '0') {
            Write-Host "  [-] Invalid selection." -ForegroundColor Red
            return
        }
        Write-Host ""
    }

    $ip = (Read-Host "  Enter IP address").Trim()
    if ([string]::IsNullOrWhiteSpace($ip)) {
        Write-Host "  [-] IP address cannot be empty." -ForegroundColor Red
        return
    }

    $port = (Read-Host "  Enter port  (press Enter for 5555)").Trim()
    if ([string]::IsNullOrWhiteSpace($port)) { $port = "5555" }

    $portNum = 0
    if (-not [int]::TryParse($port, [ref]$portNum) -or $portNum -lt 1 -or $portNum -gt 65535) {
        Write-Host "  [-] Invalid port number: $port" -ForegroundColor Red
        return
    }

    Write-Host "  [*] Connecting to ${ip}:${portNum} ..." -ForegroundColor Yellow
    Connect-AdbEndpoint -Endpoint "${ip}:${portNum}"
}

# ------------------------------------------------------------------
# 3) QR Code Pairing (Android 11+)
#    The phone scans the QR code -> adb pair handles the rest
# ------------------------------------------------------------------
function Pair-WithQrCode {
    Write-Host ""
    Write-Host "  [*] QR Code Pairing — Android 11 and above" -ForegroundColor Yellow
    Write-Host "  ─────────────────────────────────────────────────────────" -ForegroundColor DarkGray
    Write-Host "  On your phone:" -ForegroundColor Gray
    Write-Host "    Settings > Developer Options > Wireless Debugging" -ForegroundColor Gray
    Write-Host "    Tap  'Pair device with QR code'  then scan the code below" -ForegroundColor Gray
    Write-Host "  ─────────────────────────────────────────────────────────" -ForegroundColor DarkGray
    Write-Host ""

    # Build the QR payload
    $svcName = "adbwifi" + ( -join ((48..57) | Get-Random -Count 6 | ForEach-Object { [char]$_ }))
    $password = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 12 | ForEach-Object { [char]$_ })
    $qrData = "WIFI:T:ADB;S:${svcName};P:${password};;"

    Write-Host "  QR payload: $qrData" -ForegroundColor DarkGray
    Write-Host ""

    # ---- Generate QR code in terminal using Python ----
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) { $python = Get-Command python3 -ErrorAction SilentlyContinue }

    if ($python) {
        # Check if qrcode is installed; if not, install it
        $check = & $python.Source -c "import qrcode" 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  [*] Installing Python 'qrcode' library ..." -ForegroundColor Yellow
            & $python.Source -m pip install qrcode --quiet
        }

        # Print ASCII QR code to terminal
        $pyScript = @"
import qrcode, sys, io
sys.stdout.reconfigure(encoding='utf-8', errors='replace')
data = sys.argv[1]
qr = qrcode.QRCode(border=2)
qr.add_data(data)
qr.make(fit=True)
qr.print_ascii(invert=True)
"@
        # Force UTF-8 output so block characters render correctly on Windows
        $env:PYTHONIOENCODING = "utf-8"
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        Write-Host "  Scan this QR code with your phone:" -ForegroundColor Cyan
        Write-Host ""
        & $python.Source -X utf8 -c $pyScript $qrData
        Write-Host ""
    }
    else {
        Write-Host "  [!] Python not found — cannot render QR code in terminal." -ForegroundColor DarkYellow
        Write-Host "      Copy the payload above and paste it into any online QR generator." -ForegroundColor DarkYellow
        Write-Host ""
    }

    # ---- mDNS auto-discovery: prefer built-in `adb mdns services`, fallback to Python zeroconf ----
    $discoverScript = @'
import sys, time, socket
from zeroconf import Zeroconf, ServiceBrowser

target_name = sys.argv[1]
service_type = sys.argv[2]   # _adb-tls-pairing._tcp.local. or _adb-tls-connect._tcp.local.
target_ip = sys.argv[3] if len(sys.argv) > 3 else ""
result = {}

class Listener:
    def _inspect(self, zc, svc_type, name):
        info = zc.get_service_info(svc_type, name)
        if info and (target_name == '*' or target_name in name):
            addrs = [socket.inet_ntoa(a) for a in info.addresses if len(a) == 4]
            for addr in addrs:
                if not target_ip or addr == target_ip:
                    result['ip']   = addr
                    result['port'] = info.port
                    return
    def add_service(self, zc, svc_type, name): self._inspect(zc, svc_type, name)
    def update_service(self, zc, svc_type, name): self._inspect(zc, svc_type, name)
    def remove_service(self, *a): pass

zc = Zeroconf()
ServiceBrowser(zc, service_type, Listener())
for _ in range(150):          # 30 seconds max
    if result:
        print(str(result['ip']) + ':' + str(result['port']))
        break
    time.sleep(0.2)
zc.close()
if not result:
    print("TIMEOUT")
'@

    function Find-AdbMdnsService {
        param([string]$TargetName, [string]$ServiceType, [string]$TargetIp = "")
        $shortType = $ServiceType -replace '\.local\.$', ''
        adb start-server 2>$null | Out-Null
        $null = adb mdns services 2>$null
        if ($LASTEXITCODE -eq 0) {
            for ($i = 0; $i -lt 120; $i++) {
                $lines = adb mdns services 2>$null
                foreach ($line in $lines) {
                    $t = $line.Trim()
                    if ([string]::IsNullOrWhiteSpace($t) -or $t -match '^List of') { continue }
                    $parts = $t -split '\s+'
                    if ($parts.Count -lt 3) { continue }
                    $inst = $parts[0]; $svc = $parts[1]; $ep = $parts[2]
                    if ($svc -notlike "*$shortType*") { continue }
                    if ($TargetName -ne '*' -and $inst -notlike "*$TargetName*") { continue }
                    if ($TargetIp -and -not $ep.StartsWith("${TargetIp}:")) { continue }
                    return $ep
                }
                Start-Sleep -Milliseconds 500
            }
            return "TIMEOUT"
        }

        if (-not $python) { return "TIMEOUT" }
        $chk = & $python.Source -c "import zeroconf" 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  [*] Installing 'zeroconf' library ..." -ForegroundColor Yellow
            & $python.Source -m pip install zeroconf --quiet
        }
        $env:PYTHONIOENCODING = "utf-8"
        if ($TargetIp) {
            return (& $python.Source -X utf8 -c $discoverScript $TargetName $ServiceType $TargetIp | Select-Object -Last 1)
        }
        return (& $python.Source -X utf8 -c $discoverScript $TargetName $ServiceType | Select-Object -Last 1)
    }

    Write-Host "  [*] Waiting for phone to broadcast after QR scan ..." -ForegroundColor Yellow
    Write-Host "      (Scan the QR code now if you haven't already)" -ForegroundColor DarkGray
    Write-Host ""

    $pairResult = Find-AdbMdnsService -TargetName $svcName -ServiceType "_adb-tls-pairing._tcp.local."
    if ($pairResult) { $pairResult = $pairResult.Trim() }

    if ($pairResult -eq "TIMEOUT" -or [string]::IsNullOrWhiteSpace($pairResult)) {
        Write-Host "  [-] Auto-discovery timed out. Enter manually:" -ForegroundColor DarkYellow
        $pairIp = (Read-Host "  Phone IP").Trim()
        $pairPort = (Read-Host "  Pairing port").Trim()
        if ([string]::IsNullOrWhiteSpace($pairIp) -or [string]::IsNullOrWhiteSpace($pairPort)) {
            Write-Host "  [-] IP and pairing port are required. Aborting." -ForegroundColor Red
            return
        }
        $pairResult = "${pairIp}:${pairPort}"
    }
    else {
        Write-Host "  [+] Found device: $pairResult" -ForegroundColor Green
        $pairIp = $pairResult.Split(':')[0].Trim()
    }

    Write-Host "  [*] Pairing with $pairResult ..." -ForegroundColor Yellow
    adb pair $pairResult $password

    if ($LASTEXITCODE -eq 0) {
        Write-Host "  [+] Paired! Waiting for connection port ..." -ForegroundColor Green
        Start-Sleep -Seconds 1

        $connResult = Find-AdbMdnsService -TargetName "*" -ServiceType "_adb-tls-connect._tcp.local." -TargetIp $pairIp
        if ($connResult) { $connResult = $connResult.Trim() }

        if ($connResult -eq "TIMEOUT" -or [string]::IsNullOrWhiteSpace($connResult)) {
            Write-Host "  [!] Could not auto-detect connection port." -ForegroundColor DarkYellow
            $connPort = (Read-Host "  Enter connection port shown in Wireless Debugging").Trim()
            if ([string]::IsNullOrWhiteSpace($connPort)) {
                Write-Host "  [-] Connection port is required. Aborting." -ForegroundColor Red
                return
            }
            $connResult = "${pairIp}:${connPort}"
        }
        else {
            Write-Host "  [+] Connection endpoint: $connResult" -ForegroundColor Green
        }

        Write-Host "  [*] Connecting to $connResult ..." -ForegroundColor Yellow
        Connect-AdbEndpoint -Endpoint $connResult
    }
    else {
        Write-Host "  [-] Pairing failed. Make sure phone is on the same Wi-Fi network." -ForegroundColor Red
    }
}

# ------------------------------------------------------------------
# 4) List devices
# ------------------------------------------------------------------
function List-Devices {
    Write-Host ""
    Write-Host "  [*] Connected devices:" -ForegroundColor Yellow
    Write-Host ""
    adb devices -l
}

# ------------------------------------------------------------------
# 5) Disconnect all
# ------------------------------------------------------------------
function Disconnect-All {
    Write-Host ""
    Write-Host "  [*] Disconnecting all wireless connections ..." -ForegroundColor Yellow
    adb disconnect
    Write-Host "  [+] Done." -ForegroundColor Green
}

# ------------------------------------------------------------------
# 6) Mirror phone screen via scrcpy
# ------------------------------------------------------------------
function Mirror-Screen {
    Write-Host ""

    # Resolve scrcpy executable: prefer local folder, fallback to PATH
    $scrcpyBin = $null
    if ($scrcpyExe -and (Test-Path $scrcpyExe)) {
        $scrcpyBin = $scrcpyExe
        Write-Host "  [+] Using local scrcpy: $scrcpyBin" -ForegroundColor DarkGray
    }
    elseif (Get-Command scrcpy -ErrorAction SilentlyContinue) {
        $scrcpyBin = (Get-Command scrcpy).Source
    }
    else {
        Write-Host "  [!] scrcpy not found." -ForegroundColor DarkYellow
        Write-Host "      Download: https://github.com/Genymobile/scrcpy/releases" -ForegroundColor DarkGray
        Write-Host ""
        $dl = Read-Host "  Open download page in browser? (y/n)"
        if ($dl -eq 'y') { Start-Process "https://github.com/Genymobile/scrcpy/releases/latest" }
        return
    }

    $serial = Select-ReadyDevice
    if (-not $serial) { return }

    Write-Host ""
    Write-Host "  Launch options:" -ForegroundColor Gray
    Write-Host "  [1]  Quick launch        (full quality)" -ForegroundColor Cyan
    Write-Host "  [2]  Performance         (1280p, 4M bitrate, 60fps — good for Wi-Fi)" -ForegroundColor Cyan
    Write-Host "  [3]  Screen-off & Awake  (turns phone screen off, stays awake)" -ForegroundColor Cyan
    Write-Host "  [4]  Record screen       (saves to screen_YYYYMMDD_HHmmss.mp4)" -ForegroundColor Cyan
    Write-Host "  [5]  Custom              (resolution, bitrate, FPS, audio, screen-off, record)" -ForegroundColor Cyan
    Write-Host ""
    $mode = Read-Host "  Choose mode"

    $scrcpyArgs = @()
    if ($serial) { $scrcpyArgs += "-s"; $scrcpyArgs += $serial }

    switch ($mode.Trim()) {
        '1' { }   # no extra args — full quality
        '2' { $scrcpyArgs += "--max-size"; $scrcpyArgs += "1280"; $scrcpyArgs += "--video-bit-rate"; $scrcpyArgs += "4M"; $scrcpyArgs += "--max-fps"; $scrcpyArgs += "60" }
        '3' { $scrcpyArgs += "--turn-screen-off"; $scrcpyArgs += "--stay-awake" }
        '4' {
            $fname = Join-Path $ScriptDir "screen_$(Get-Date -Format 'yyyyMMdd_HHmmss').mp4"
            $scrcpyArgs += "--record"; $scrcpyArgs += $fname
            Write-Host "  [+] Recording to: $fname" -ForegroundColor DarkGray
        }
        '5' {
            $res = (Read-Host "  Max resolution   (e.g. 1280, Enter = full)").Trim()
            $bitrate = (Read-Host "  Bitrate          (e.g. 8M,   Enter = default)").Trim()
            $fps = (Read-Host "  Max FPS          (e.g. 60,   Enter = default)").Trim()
            $noAudio = (Read-Host "  Disable audio?   (y/n,       Enter = n)").Trim().ToLower()
            $scrOff = (Read-Host "  Turn screen off? (y/n,       Enter = n)").Trim().ToLower()
            $record = (Read-Host "  Record to file?  (e.g. screen.mp4, Enter = no)").Trim()
            if ($res) { $scrcpyArgs += "--max-size"; $scrcpyArgs += $res }
            if ($bitrate) { $scrcpyArgs += "--video-bit-rate"; $scrcpyArgs += $bitrate }
            if ($fps) { $scrcpyArgs += "--max-fps"; $scrcpyArgs += $fps }
            if ($noAudio -eq 'y') { $scrcpyArgs += "--no-audio" }
            if ($scrOff -eq 'y') { $scrcpyArgs += "--turn-screen-off"; $scrcpyArgs += "--stay-awake" }
            if ($record) { $scrcpyArgs += "--record"; $scrcpyArgs += $record }
        }
        default { Write-Host "  [!] Invalid mode, launching with defaults." -ForegroundColor DarkYellow }
    }

    $bg = (Read-Host "  Run scrcpy in background so menu stays usable? (y/n, Enter = y)").Trim().ToLower()
    Write-Host ""
    Write-Host "  [*] Launching scrcpy ..." -ForegroundColor Magenta
    if ($bg -eq 'n') {
        & $scrcpyBin @scrcpyArgs
    }
    else {
        Start-Process -FilePath $scrcpyBin -ArgumentList $scrcpyArgs
        Write-Host "  [+] scrcpy launched in background." -ForegroundColor Green
    }
}

# ------------------------------------------------------------------
# Helper: Select a ready ADB device (shared by Device Tools)
# ------------------------------------------------------------------
function Select-ReadyDevice {
    $deviceLines = adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_ -match '\S' -and $_ -notmatch 'List of' }
    $unauthorized = @($deviceLines | Where-Object { $_ -match '\sunauthorized\s*$' })
    $offline = @($deviceLines | Where-Object { $_ -match '\soffline\s*$' })

    if ($unauthorized.Count -gt 0) {
        Write-Host "  [!] Unauthorized device detected — accept the USB Debugging prompt on your phone." -ForegroundColor DarkYellow
    }
    if ($offline.Count -gt 0) {
        Write-Host "  [!] Offline device detected — try reconnecting it." -ForegroundColor DarkYellow
    }

    $devices = @($deviceLines |
        Where-Object { $_ -match '^\S+\s+device\s*$' } |
        ForEach-Object { ($_ -split '\s+')[0] } |
        Where-Object { $_ -notmatch '_adb-tls' -and $_ -notmatch '^\s*$' } |
        Select-Object -Unique)

    if ($devices.Count -gt 1) {
        Write-Host "  Multiple devices found:" -ForegroundColor Yellow
        for ($i = 0; $i -lt $devices.Count; $i++) {
            Write-Host "    [$($i+1)]  $($devices[$i])" -ForegroundColor Cyan
        }
        $pick = (Read-Host "  Choose device number").Trim()
        $pickNum = 0
        if (-not [int]::TryParse($pick, [ref]$pickNum) -or $pickNum -lt 1 -or $pickNum -gt $devices.Count) {
            Write-Host "  [-] Invalid device selection." -ForegroundColor Red
            return $null
        }
        return $devices[$pickNum - 1]
    }
    elseif ($devices.Count -eq 1) {
        Write-Host "  [+] Device: $($devices[0])" -ForegroundColor Cyan
        return $devices[0]
    }
    else {
        Write-Host "  [-] No ready device connected. Connect first via USB or Wi-Fi." -ForegroundColor Red
        return $null
    }
}

# ------------------------------------------------------------------
# 7) Device tools submenu
# ------------------------------------------------------------------
function Show-DeviceTools {
    Write-Host ""
    Write-Host "  Device Tools:" -ForegroundColor Cyan
    Write-Host "  [1]  Device info        (model, Android, battery, IP)" -ForegroundColor Gray
    Write-Host "  [2]  Take screenshot    (saves PNG to tool folder)" -ForegroundColor Gray
    Write-Host "  [3]  Install APK        (drag & drop or paste path)" -ForegroundColor Gray
    Write-Host "  [4]  File transfer      (push to phone / pull from phone)" -ForegroundColor Gray
    Write-Host "  [5]  App manager        (search, uninstall, clear data)" -ForegroundColor Gray
    Write-Host "  [6]  Live Logcat        (optional filter, Ctrl+C to stop)" -ForegroundColor Gray
    Write-Host "  [7]  Reboot device      (normal / recovery / bootloader)" -ForegroundColor Gray
    Write-Host "  [8]  Restart ADB server (kill-server + start-server)" -ForegroundColor Yellow
    Write-Host "  [0]  Back to main menu" -ForegroundColor DarkGray
    Write-Host ""
    $toolChoice = (Read-Host "  Choose tool").Trim()

    if ($toolChoice -eq '0' -or [string]::IsNullOrWhiteSpace($toolChoice)) { return }

    if ($toolChoice -eq '8') {
        Write-Host "  [*] Restarting ADB server ..." -ForegroundColor Yellow
        adb kill-server 2>$null
        adb start-server
        Write-Host "  [+] ADB server restarted." -ForegroundColor Green
        return
    }

    $serial = Select-ReadyDevice
    if (-not $serial) { return }

    switch ($toolChoice) {
        '1' {
            Write-Host ""
            Write-Host "  [*] Fetching device info ..." -ForegroundColor Yellow
            $brand = ((adb -s $serial shell getprop ro.product.manufacturer 2>$null) -join "").Trim()
            $model = ((adb -s $serial shell getprop ro.product.model 2>$null) -join "").Trim()
            $android = ((adb -s $serial shell getprop ro.build.version.release 2>$null) -join "").Trim()
            $sdk = ((adb -s $serial shell getprop ro.build.version.sdk 2>$null) -join "").Trim()
            $battRaw = (adb -s $serial shell dumpsys battery 2>$null) -join "`n"
            $battMatch = [regex]::Match($battRaw, 'level:\s*(\d+)')
            $battery = if ($battMatch.Success) { "$($battMatch.Groups[1].Value)%" } else { "Unknown" }
            $sizeRaw = ((adb -s $serial shell wm size 2>$null) -join "`n").Trim()
            $sizeMatch = [regex]::Match($sizeRaw, '(\d+x\d+)')
            $resolution = if ($sizeMatch.Success) { $sizeMatch.Groups[1].Value } else { "Unknown" }
            $wlanRaw = (adb -s $serial shell ip -f inet addr show wlan0 2>$null) -join "`n"
            $ipMatch = [regex]::Match($wlanRaw, 'inet\s+(\d+\.\d+\.\d+\.\d+)')
            $devIp = if ($ipMatch.Success) { $ipMatch.Groups[1].Value } else { "Not connected" }

            Write-Host ""
            Write-Host "  Model      : $brand $model" -ForegroundColor Cyan
            Write-Host "  Android    : $android (API $sdk)" -ForegroundColor Cyan
            Write-Host "  Battery    : $battery" -ForegroundColor Cyan
            Write-Host "  Resolution : $resolution" -ForegroundColor Cyan
            Write-Host "  Wi-Fi IP   : $devIp" -ForegroundColor Cyan
        }
        '2' {
            $ts = Get-Date -Format "yyyyMMdd_HHmmss"
            $remotePath = "/sdcard/adb_helper_shot_${ts}.png"
            $localPath = Join-Path $ScriptDir "screenshot_${ts}.png"
            Write-Host "  [*] Capturing screenshot ..." -ForegroundColor Yellow
            adb -s $serial shell screencap -p $remotePath
            if ($LASTEXITCODE -eq 0) {
                adb -s $serial pull $remotePath $localPath | Out-Null
                adb -s $serial shell rm -f $remotePath 2>$null
                if (Test-Path $localPath) {
                    Write-Host "  [+] Saved screenshot: $localPath" -ForegroundColor Green
                }
                else {
                    Write-Host "  [-] Failed to pull screenshot." -ForegroundColor Red
                }
            }
            else {
                Write-Host "  [-] Failed to capture screenshot." -ForegroundColor Red
            }
        }
        '3' {
            $apkPath = (Read-Host "  Enter APK path (or drag & drop file here)").Trim().Trim('"').Trim("'")
            if ([string]::IsNullOrWhiteSpace($apkPath) -or -not (Test-Path $apkPath)) {
                Write-Host "  [-] APK file not found: $apkPath" -ForegroundColor Red
                return
            }
            Write-Host "  [*] Installing APK ..." -ForegroundColor Yellow
            adb -s $serial install -r $apkPath
        }
        '4' {
            Write-Host ""
            Write-Host "  File Transfer:" -ForegroundColor Gray
            Write-Host "  [1]  Push  (PC -> Phone /sdcard/Download)" -ForegroundColor Cyan
            Write-Host "  [2]  Pull  (Phone -> PC)" -ForegroundColor Cyan
            $fmode = (Read-Host "  Choose mode").Trim()
            switch ($fmode) {
                '1' {
                    $localSrc = (Read-Host "  Local file/folder path (or drag & drop)").Trim().Trim('"').Trim("'")
                    if ([string]::IsNullOrWhiteSpace($localSrc) -or -not (Test-Path $localSrc)) {
                        Write-Host "  [-] Local path not found: $localSrc" -ForegroundColor Red
                        return
                    }
                    $remoteDest = (Read-Host "  Phone destination (Enter = /sdcard/Download/)").Trim()
                    if ([string]::IsNullOrWhiteSpace($remoteDest)) { $remoteDest = "/sdcard/Download/" }
                    Write-Host "  [*] Pushing to $remoteDest ..." -ForegroundColor Yellow
                    adb -s $serial push $localSrc $remoteDest
                }
                '2' {
                    $remoteSrc = (Read-Host "  Phone path (e.g. /sdcard/Download/file.pdf)").Trim()
                    if ([string]::IsNullOrWhiteSpace($remoteSrc)) {
                        Write-Host "  [-] Phone path cannot be empty." -ForegroundColor Red
                        return
                    }
                    $localDest = (Read-Host "  Local destination (Enter = tool folder)").Trim().Trim('"').Trim("'")
                    if ([string]::IsNullOrWhiteSpace($localDest)) { $localDest = $ScriptDir }
                    Write-Host "  [*] Pulling $remoteSrc ..." -ForegroundColor Yellow
                    adb -s $serial pull $remoteSrc $localDest
                }
                default { Write-Host "  [-] Cancelled." -ForegroundColor DarkYellow }
            }
        }
        '5' {
            Write-Host ""
            $query = (Read-Host "  Search package name (Enter = list 3rd-party apps)").Trim()
            $pkgs = @(adb -s $serial shell pm list packages -3 2>$null |
                ForEach-Object { ($_ -replace '^package:', '').Trim() } |
                Where-Object { $_ -and ([string]::IsNullOrWhiteSpace($query) -or $_ -like "*$query*") } |
                Sort-Object)

            if ($pkgs.Count -eq 0) {
                Write-Host "  [-] No matching 3rd-party packages found." -ForegroundColor DarkYellow
                return
            }

            Write-Host ""
            $maxShow = [Math]::Min($pkgs.Count, 30)
            for ($i = 0; $i -lt $maxShow; $i++) {
                Write-Host ("    [{0,2}]  {1}" -f ($i + 1), $pkgs[$i]) -ForegroundColor Cyan
            }
            if ($pkgs.Count -gt $maxShow) {
                Write-Host "    ... showing $maxShow of $($pkgs.Count) (narrow your search)" -ForegroundColor DarkGray
            }

            Write-Host ""
            $pick = (Read-Host "  Select package number (Enter = cancel)").Trim()
            $pickNum = 0
            if ([string]::IsNullOrWhiteSpace($pick)) { return }
            if (-not [int]::TryParse($pick, [ref]$pickNum) -or $pickNum -lt 1 -or $pickNum -gt $maxShow) {
                Write-Host "  [-] Invalid package selection." -ForegroundColor Red
                return
            }
            $pkg = $pkgs[$pickNum - 1]

            Write-Host ""
            Write-Host "  Selected: $pkg" -ForegroundColor Yellow
            Write-Host "  [1]  Clear app data  (pm clear)" -ForegroundColor Cyan
            Write-Host "  [2]  Force stop      (am force-stop)" -ForegroundColor Cyan
            Write-Host "  [3]  Uninstall app   (adb uninstall)" -ForegroundColor Red
            $act = (Read-Host "  Choose action").Trim()
            switch ($act) {
                '1' { adb -s $serial shell pm clear $pkg }
                '2' { adb -s $serial shell am force-stop $pkg; Write-Host "  [+] Force-stopped $pkg" -ForegroundColor Green }
                '3' {
                    $confirm = (Read-Host "  Confirm uninstall '$pkg'? (y/n)").Trim().ToLower()
                    if ($confirm -eq 'y') { adb -s $serial uninstall $pkg }
                    else { Write-Host "  [-] Cancelled." -ForegroundColor DarkYellow }
                }
                default { Write-Host "  [-] Cancelled." -ForegroundColor DarkYellow }
            }
        }
        '6' {
            Write-Host ""
            $filter = (Read-Host "  Filter keyword/tag (Enter = all, *:E = errors only)").Trim()
            Write-Host "  [*] Starting Logcat (press Ctrl+C to stop) ..." -ForegroundColor Yellow
            Write-Host ""
            if ([string]::IsNullOrWhiteSpace($filter)) {
                adb -s $serial logcat -v time
            }
            elseif ($filter -match '^[A-Za-z0-9_*.-]+:[VDIWEFS]$') {
                adb -s $serial logcat -v time $filter '*:S'
            }
            else {
                adb -s $serial logcat -v time | Select-String -Pattern $filter -SimpleMatch
            }
        }
        '7' {
            Write-Host ""
            Write-Host "  Reboot mode:" -ForegroundColor Gray
            Write-Host "  [1]  Normal" -ForegroundColor Cyan
            Write-Host "  [2]  Recovery" -ForegroundColor Yellow
            Write-Host "  [3]  Bootloader" -ForegroundColor Red
            $rmode = (Read-Host "  Choose mode").Trim()
            switch ($rmode) {
                '1' { adb -s $serial reboot; Write-Host "  [+] Rebooting device ..." -ForegroundColor Green }
                '2' { adb -s $serial reboot recovery; Write-Host "  [+] Rebooting to recovery ..." -ForegroundColor Green }
                '3' { adb -s $serial reboot bootloader; Write-Host "  [+] Rebooting to bootloader ..." -ForegroundColor Green }
                default { Write-Host "  [-] Cancelled." -ForegroundColor DarkYellow }
            }
        }
        default {
            Write-Host "  [-] Invalid tool option." -ForegroundColor Red
        }
    }
}

# ------------------------------------------------------------------
# CLI Quick Commands (non-interactive parameters)
# ------------------------------------------------------------------
function Show-CliHelp {
    Write-Host @"
ADB Helper Tool — CLI Usage

  .\adb-helper.ps1                        Start interactive menu
  .\adb-helper.ps1 -Usb                   Switch USB device to TCP/IP (55555) & auto-connect
  .\adb-helper.ps1 -Connect <ip[:port]>   Connect to IP:Port (default port: 5555)
  .\adb-helper.ps1 -Reconnect             Reconnect to most recent saved device
  .\adb-helper.ps1 -Qr                    Start QR Code pairing (Android 11+)
  .\adb-helper.ps1 -List                  List connected devices
  .\adb-helper.ps1 -Disconnect            Disconnect all wireless connections
  .\adb-helper.ps1 -Mirror [-Mode <m>]    Launch scrcpy (modes: quick, perf, screen-off, record)
  .\adb-helper.ps1 -Screenshot            Capture screenshot to tool folder
  .\adb-helper.ps1 -Info                  Show connected device info
  .\adb-helper.ps1 -Help                  Show this help message
"@
}

function Invoke-CliQuickUsb {
    $ip = $null
    $wlanOutput = (adb -d shell ip -f inet addr show wlan0 2>$null) -join "`n"
    if ($wlanOutput) {
        $m = [regex]::Match($wlanOutput, 'inet\s+(\d+\.\d+\.\d+\.\d+)')
        if ($m.Success) { $ip = $m.Groups[1].Value }
    }
    if (-not $ip) {
        $routeOutput = (adb -d shell ip route 2>$null) -join "`n"
        if ($routeOutput) {
            $m = [regex]::Match($routeOutput, 'src\s+(\d+\.\d+\.\d+\.\d+)')
            if ($m.Success) { $ip = $m.Groups[1].Value }
        }
    }
    Write-Host "  [*] Switching USB device to TCP/IP (55555) ..." -ForegroundColor Yellow
    adb -d tcpip 55555 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  [-] Failed. Connect a single device via USB with USB Debugging ON." -ForegroundColor Red
        exit 1
    }
    Start-Sleep -Seconds 2
    if ($ip) {
        Write-Host "  [+] Connecting to ${ip}:55555 ..." -ForegroundColor Cyan
        Connect-AdbEndpoint -Endpoint "${ip}:55555"
    }
    else {
        Write-Host "  [!] TCP/IP enabled on 55555, but could not auto-detect IP." -ForegroundColor DarkYellow
        exit 1
    }
}

function Invoke-CliQuickReconnect {
    $recent = @(Get-RecentDevices)
    if ($recent.Count -eq 0 -or [string]::IsNullOrWhiteSpace($recent[0].endpoint)) {
        Write-Host "  [-] No recent devices found." -ForegroundColor Red
        exit 1
    }
    $ep = $recent[0].endpoint
    Write-Host "  [*] Reconnecting to $ep ..." -ForegroundColor Yellow
    Connect-AdbEndpoint -Endpoint $ep
}

function Invoke-CliQuickMirror {
    param([string]$Preset)
    $scrcpyBin = $null
    if ($scrcpyExe -and (Test-Path $scrcpyExe)) { $scrcpyBin = $scrcpyExe }
    elseif (Get-Command scrcpy -ErrorAction SilentlyContinue) { $scrcpyBin = (Get-Command scrcpy).Source }
    if (-not $scrcpyBin) {
        Write-Host "  [-] scrcpy not found." -ForegroundColor Red
        exit 1
    }
    $serial = Select-ReadyDevice
    if (-not $serial) { exit 1 }

    $scrcpyArgs = @("-s", $serial)
    switch ($Preset) {
        'quick' { }
        'perf' { $scrcpyArgs += "--max-size"; $scrcpyArgs += "1280"; $scrcpyArgs += "--video-bit-rate"; $scrcpyArgs += "4M"; $scrcpyArgs += "--max-fps"; $scrcpyArgs += "60" }
        'screen-off' { $scrcpyArgs += "--turn-screen-off"; $scrcpyArgs += "--stay-awake" }
        'record' {
            $fname = Join-Path $ScriptDir "screen_$(Get-Date -Format 'yyyyMMdd_HHmmss').mp4"
            $scrcpyArgs += "--record"; $scrcpyArgs += $fname
            Write-Host "  [+] Recording to: $fname" -ForegroundColor DarkGray
        }
    }
    Write-Host "  [*] Launching scrcpy ($Preset) ..." -ForegroundColor Magenta
    Start-Process -FilePath $scrcpyBin -ArgumentList $scrcpyArgs
    Write-Host "  [+] scrcpy launched in background." -ForegroundColor Green
}

function Invoke-CliQuickScreenshot {
    $serial = Select-ReadyDevice
    if (-not $serial) { exit 1 }
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    $remotePath = "/sdcard/adb_helper_shot_${ts}.png"
    $localPath = Join-Path $ScriptDir "screenshot_${ts}.png"
    adb -s $serial shell screencap -p $remotePath
    if ($LASTEXITCODE -eq 0) {
        adb -s $serial pull $remotePath $localPath | Out-Null
        adb -s $serial shell rm -f $remotePath 2>$null
        Write-Host "  [+] Saved screenshot: $localPath" -ForegroundColor Green
    }
    else {
        Write-Host "  [-] Failed to capture screenshot." -ForegroundColor Red
        exit 1
    }
}

function Invoke-CliQuickInfo {
    $serial = Select-ReadyDevice
    if (-not $serial) { exit 1 }
    $brand = ((adb -s $serial shell getprop ro.product.manufacturer 2>$null) -join "").Trim()
    $model = ((adb -s $serial shell getprop ro.product.model 2>$null) -join "").Trim()
    $android = ((adb -s $serial shell getprop ro.build.version.release 2>$null) -join "").Trim()
    $sdk = ((adb -s $serial shell getprop ro.build.version.sdk 2>$null) -join "").Trim()
    $battRaw = (adb -s $serial shell dumpsys battery 2>$null) -join "`n"
    $battMatch = [regex]::Match($battRaw, 'level:\s*(\d+)')
    $battery = if ($battMatch.Success) { "$($battMatch.Groups[1].Value)%" } else { "Unknown" }
    $sizeRaw = ((adb -s $serial shell wm size 2>$null) -join "`n").Trim()
    $sizeMatch = [regex]::Match($sizeRaw, '(\d+x\d+)')
    $resolution = if ($sizeMatch.Success) { $sizeMatch.Groups[1].Value } else { "Unknown" }
    $wlanRaw = (adb -s $serial shell ip -f inet addr show wlan0 2>$null) -join "`n"
    $ipMatch = [regex]::Match($wlanRaw, 'inet\s+(\d+\.\d+\.\d+\.\d+)')
    $devIp = if ($ipMatch.Success) { $ipMatch.Groups[1].Value } else { "Not connected" }
    Write-Host "  Model      : $brand $model" -ForegroundColor Cyan
    Write-Host "  Android    : $android (API $sdk)" -ForegroundColor Cyan
    Write-Host "  Battery    : $battery" -ForegroundColor Cyan
    Write-Host "  Resolution : $resolution" -ForegroundColor Cyan
    Write-Host "  Wi-Fi IP   : $devIp" -ForegroundColor Cyan
}

if ($Help) { Show-CliHelp; exit 0 }
if ($Usb) { Invoke-CliQuickUsb; exit 0 }
if (-not [string]::IsNullOrWhiteSpace($Connect)) {
    $target = $Connect.Trim()
    if ($target -notmatch ':') { $target = "${target}:5555" }
    Connect-AdbEndpoint -Endpoint $target
    exit 0
}
if ($Reconnect) { Invoke-CliQuickReconnect; exit 0 }
if ($Qr) { Pair-WithQrCode; exit 0 }
if ($List) { List-Devices; exit 0 }
if ($Disconnect) { Disconnect-All; exit 0 }
if ($Mirror) { Invoke-CliQuickMirror -Preset $Mode; exit 0 }
if ($Screenshot) { Invoke-CliQuickScreenshot; exit 0 }
if ($Info) { Invoke-CliQuickInfo; exit 0 }

# ------------------------------------------------------------------
# Main loop
# ------------------------------------------------------------------
while ($true) {
    Show-Menu
    $choice = Read-Host "  Choose an option"

    switch ($choice.Trim().ToUpper()) {
        '1' { Switch-UsbToTcpIp }
        '2' { Connect-ByIp }
        '3' { Pair-WithQrCode }
        '4' { List-Devices }
        '5' { Disconnect-All }
        '6' { Mirror-Screen }
        '7' { Show-DeviceTools }
        'Q' {
            Write-Host ""
            Write-Host "  Bye!" -ForegroundColor Cyan
            Write-Host ""
            exit
        }
        default {
            Write-Host "  [-] Invalid option, try again." -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "  Press any key to go back to menu ..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}
