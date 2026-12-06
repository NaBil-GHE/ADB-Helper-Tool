# =============================================================
#  Build script for ADB Helper Tool (PowerShell -> EXE)
#  Requires: ps2exe module (auto-installed if missing)
# =============================================================
param(
    [string]$Version = "1.1.0.0",
    [string]$OutputFile = "adb-helper.exe"
)

$ErrorActionPreference = "Stop"
$ScriptDir = $PSScriptRoot
$InputPath = Join-Path $ScriptDir "adb-helper.ps1"
$OutputPath = Join-Path $ScriptDir $OutputFile

if (-not (Test-Path $InputPath)) {
    Write-Host "[-] Source script not found: $InputPath" -ForegroundColor Red
    exit 1
}

if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Write-Host "[*] Installing ps2exe module ..." -ForegroundColor Yellow
    Install-Module -Name ps2exe -Scope CurrentUser -Force
}

Import-Module ps2exe

Write-Host "[*] Building $OutputFile (v$Version) ..." -ForegroundColor Cyan
Invoke-PS2EXE -InputFile $InputPath `
              -OutputFile $OutputPath `
              -Title "ADB Helper Tool" `
              -Description "Portable Windows utility for managing Android devices wirelessly via ADB & scrcpy" `
              -Product "ADB Helper Tool" `
              -Copyright "NABIL GHENISSA" `
              -Version $Version

Write-Host "[+] Build complete: $OutputPath" -ForegroundColor Green
