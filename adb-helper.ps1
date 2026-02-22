# =============================================================
#  ADB Helper Tool
#  Features:
#    1) USB -> TCP/IP (wireless switch)
#    2) Connect directly by IP:Port
#    3) QR Code Pairing (Android 11+)
#    4) List devices
#    5) Disconnect all
# =============================================================

function Show-Menu {
    Clear-Host
    Write-Host ""
    Write-Host "  ╔══════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "  ║        ADB Helper Tool           ║" -ForegroundColor Cyan
    Write-Host "  ╚══════════════════════════════════╝" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [1]  USB  ->  TCP/IP  (port 55555)" -ForegroundColor Green
    Write-Host "  [2]  Connect by IP : Port" -ForegroundColor Green
    Write-Host "  [3]  Pair with QR Code  (Android 11+)" -ForegroundColor Green
    Write-Host "  [4]  List connected devices" -ForegroundColor Yellow
    Write-Host "  [5]  Disconnect all" -ForegroundColor Yellow
    Write-Host "  [Q]  Quit" -ForegroundColor Red
    Write-Host ""
}

# ------------------------------------------------------------------
# 1) Switch connected USB device to TCP/IP on port 55555
# ------------------------------------------------------------------
function Switch-UsbToTcpIp {
    Write-Host ""
    Write-Host "  [*] Switching to TCP/IP mode on port 55555 ..." -ForegroundColor Yellow

    adb tcpip 55555 | Out-Null

    if ($LASTEXITCODE -ne 0) {
        Write-Host "  [-] Failed. Make sure a device is connected via USB with USB Debugging ON." -ForegroundColor Red
        return
    }

    Write-Host "  [+] TCP/IP mode enabled. You can unplug the USB cable now." -ForegroundColor Green
    Start-Sleep -Seconds 2

    # Try to auto-detect the device IP
    Write-Host "  [*] Detecting device IP address ..." -ForegroundColor Yellow
    $routeOutput = adb shell ip route 2>$null
    $ip = $null
    if ($routeOutput) {
        $match = [regex]::Match($routeOutput, 'src\s+(\d+\.\d+\.\d+\.\d+)')
        if ($match.Success) { $ip = $match.Groups[1].Value }
    }

    if ($ip) {
        Write-Host "  [+] Device IP detected: $ip" -ForegroundColor Cyan
        $ans = Read-Host "  Connect to ${ip}:55555 now? (y/n)"
        if ($ans -eq 'y') {
            adb connect "${ip}:55555"
        }
    }
    else {
        Write-Host "  [!] Could not auto-detect IP. Enter it manually." -ForegroundColor DarkYellow
        $ip = Read-Host "  Device IP"
        adb connect "${ip}:55555"
    }
}

# ------------------------------------------------------------------
# 2) Direct connect by IP and port
# ------------------------------------------------------------------
function Connect-ByIp {
    Write-Host ""
    $ip = Read-Host "  Enter IP address"
    $port = Read-Host "  Enter port  (press Enter for 5555)"
    if ([string]::IsNullOrWhiteSpace($port)) { $port = "5555" }

    Write-Host "  [*] Connecting to ${ip}:${port} ..." -ForegroundColor Yellow
    adb connect "${ip}:${port}"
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

    # After the phone scans the QR, it shows an IP + pairing port
    Write-Host "  After scanning, your phone will show an IP and a pairing port." -ForegroundColor Gray
    $pairIp = Read-Host "  Enter phone IP"
    $pairPort = Read-Host "  Enter pairing port"

    Write-Host "  [*] Pairing ..." -ForegroundColor Yellow
    adb pair "${pairIp}:${pairPort}" $password

    if ($LASTEXITCODE -eq 0) {
        Write-Host "  [+] Paired successfully!" -ForegroundColor Green
        Write-Host "  Now go back to Wireless Debugging — note the connection port (different from pairing port)." -ForegroundColor Gray
        $connPort = Read-Host "  Enter connection port"
        adb connect "${pairIp}:${connPort}"
    }
    else {
        Write-Host "  [-] Pairing failed. Make sure the phone is on the same network and retry." -ForegroundColor Red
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
