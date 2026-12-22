# stage-c1-tailscale.ps1
# Safe installer & checker for Tailscale on Windows (Stage C1)
#
# Safety boundaries:
#   - Does NOT log in to your Tailscale account (you sign in manually in the app).
#   - Does NOT enable subnet routes, exit node, or Funnel.
#   - Does NOT disable key expiry.
#   - Does NOT enable SSH, open ports, or touch Windows Firewall.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\stage-c1-tailscale.ps1 -CheckOnly
#   powershell -ExecutionPolicy Bypass -File .\stage-c1-tailscale.ps1   (Admin PowerShell to install)

param(
    [switch]$CheckOnly
)

$ErrorActionPreference = "Continue"

function Write-Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Gray }
function Write-Warn2($msg){ Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Fail($msg) { Write-Host "[FAIL] $msg" -ForegroundColor Red }

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Refresh-TailscalePath {
    $tsDir = "C:\Program Files\Tailscale"
    if ((Test-Path $tsDir) -and ($env:Path -notlike "*$tsDir*")) {
        $env:Path = "$env:Path;$tsDir"
    }
}

Write-Step "Stage C1: Tailscale check / install"
$isAdmin = Test-IsAdmin
Write-Info "Admin mode : $isAdmin"
Write-Info "CheckOnly  : $CheckOnly"
Refresh-TailscalePath

$tsCmd = Get-Command "tailscale" -ErrorAction SilentlyContinue
if ($tsCmd) {
    Write-Ok "Tailscale already installed: $($tsCmd.Source)"
} else {
    if ($CheckOnly) {
        Write-Warn2 "Tailscale NOT installed (CheckOnly, nothing changed). [install requires Admin]"
        exit 0
    }
    if (-not $isAdmin) {
        Write-Fail "Installing Tailscale requires Administrator privileges (UAC)."
        Write-Info "Run this script from an Admin PowerShell, or run:"
        Write-Info "winget install --id Tailscale.Tailscale -e --accept-package-agreements --accept-source-agreements"
        exit 1
    }
    if (-not (Get-Command "winget" -ErrorAction SilentlyContinue)) {
        Write-Fail "winget not found. Update 'App Installer' from Microsoft Store first."
        exit 1
    }
    Write-Host "Installing Tailscale via winget (Tailscale.Tailscale) ..."
    & winget install --id Tailscale.Tailscale -e --silent --accept-package-agreements --accept-source-agreements
    $code = $LASTEXITCODE
    if ($code -ne 0 -and $code -ne -1978335189) {
        Write-Fail "winget install Tailscale failed (exit code: $code)."
        exit $code
    }
    Refresh-TailscalePath
    $tsCmd = Get-Command "tailscale" -ErrorAction SilentlyContinue
    if ($tsCmd) {
        Write-Ok "Tailscale installed: $($tsCmd.Source)"
    } else {
        Write-Warn2 "Tailscale installer finished, but 'tailscale' is not in PATH yet. Reopen PowerShell or launch Tailscale from Start Menu."
    }
}

Write-Step "Tailscale status (read-only)"
if ($tsCmd) {
    try {
        $ver = (& tailscale version 2>&1 | Select-Object -First 1)
        Write-Ok "Version: $ver"
    } catch {}

    $status = (& tailscale status 2>&1 | Out-String).Trim()
    if ($status) {
        Write-Host $status
    } else {
        Write-Info "Tailscale is installed but not signed in yet."
    }

    $ips = (& tailscale ip -4 2>$null | Out-String).Trim()
    if ($ips) {
        Write-Ok "Tailscale IPv4: $ips"
    } else {
        Write-Info "Tailscale IPv4: (not assigned yet - sign in via the Tailscale app first)"
    }
}

$adapter = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
    $_.InterfaceDescription -like "*Tailscale*" -or $_.Name -like "*Tailscale*"
}
if ($adapter) {
    foreach ($a in $adapter) {
        $prof = Get-NetConnectionProfile -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue
        Write-Ok "Adapter: $($a.Name) | Status: $($a.Status) | Profile: $($prof.NetworkCategory)"
    }
} else {
    Write-Info "Tailscale virtual adapter not active yet (normal before first sign-in)."
}

Write-Host "`n----- Manual next steps (Stage C1) -----"
Write-Host "1. Open the Tailscale desktop app and sign in with your own account."
Write-Host "2. Do NOT enable subnet routes, exit node, or Funnel."
Write-Host "3. Keep key expiry enabled for now (note down the expiry date)."
Write-Host "4. Confirm this PC's device name and 100.x.x.x IP, send them to Muse,"
Write-Host "   then approve device 'muse' in your Tailscale admin console."
