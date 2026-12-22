# install-orca-stack-v3.ps1 (Final)
# Setup for: Git + Node.js LTS + Orca + AGY (Antigravity CLI)
#          + CodeBuddy CLI (WorkBuddy) + DeepSeek Harness (dsh)
#          + Tailscale (optional, for the later Muse connection phase)
#
# Safety boundaries:
#   - Does NOT log in to any account.
#   - Does NOT ask for or store any password or API key.
#   - Does NOT enable SSH, open ports, or change firewall rules.
#   - Does NOT uninstall or overwrite existing desktop apps.
#   - -CheckOnly installs nothing and writes no log file.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\install-orca-stack-v3.ps1 -CheckOnly
#   powershell -ExecutionPolicy Bypass -File .\install-orca-stack-v3.ps1 -SkipTailscale
#   powershell -ExecutionPolicy Bypass -File .\install-orca-stack-v3.ps1 -SkipTailscale -AgyInstallerPath "C:\Users\<you>\AppData\Local\Temp\review-agy.ps1" -AgyInstallerSha256 "<hash from review phase>"

param(
    [switch]$CheckOnly,
    [switch]$SkipTailscale,
    [switch]$SkipAgy,
    [string]$ProjectDir = "",
    [string]$AgyInstallerPath = "",
    [string]$AgyInstallerSha256 = ""
)

$ErrorActionPreference = "Continue"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

if ([string]::IsNullOrWhiteSpace($ProjectDir)) {
    $ProjectDir = Join-Path $HOME "OrcaProjects\test-project"
}
$LogFile = Join-Path $HOME "orca-setup-log.txt"
if (-not $CheckOnly) {
    try { Start-Transcript -Path $LogFile -Append | Out-Null } catch {}
}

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

function Refresh-Path {
    $current = if ($env:Path) { $env:Path -split ";" } else { @() }
    $machine = ([Environment]::GetEnvironmentVariable("Path", "Machine")) -split ";"
    $user    = ([Environment]::GetEnvironmentVariable("Path", "User")) -split ";"
    $extra   = @(
        (Join-Path $env:LOCALAPPDATA "agy\bin"),
        (Join-Path $env:LOCALAPPDATA "Programs\orca"),
        (Join-Path $env:APPDATA "npm"),
        "C:\Program Files\Git\cmd",
        "C:\Program Files\nodejs",
        "C:\Program Files\Tailscale"
    )
    $seen = New-Object "System.Collections.Generic.HashSet[string]" ([StringComparer]::OrdinalIgnoreCase)
    $merged = New-Object "System.Collections.Generic.List[string]"
    foreach ($entry in ($current + $machine + $user + $extra)) {
        if ([string]::IsNullOrWhiteSpace($entry)) { continue }
        $trimmed = $entry.Trim()
        if ($trimmed.Length -gt 3) { $trimmed = $trimmed.TrimEnd('\') }
        if ($trimmed -and $seen.Add($trimmed)) { $merged.Add($trimmed) }
    }
    $env:Path = $merged -join ";"
}

function Test-Cmd($name) { return [bool](Get-Command $name -ErrorAction SilentlyContinue) }

function Get-OrcaExePath {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\orca\Orca.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Orca\Orca.exe"),
        "C:\Program Files\Orca\Orca.exe"
    )
    foreach ($p in $candidates) { if (Test-Path $p) { return $p } }
    return $null
}

function Test-OrcaInstalled {
    if (Get-OrcaExePath) { return $true }
    if (Test-Cmd "winget") {
        $listed = winget list --id StablyAI.Orca -e --accept-source-agreements 2>$null | Out-String
        if ($listed -match "StablyAI\.Orca") { return $true }
    }
    return $false
}

function Show-Version($name, $arg) {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) {
        try {
            $out = & $name $arg 2>&1 | Select-Object -First 1
            Write-Ok "$name : $out  ($($cmd.Source))"
        } catch {
            Write-Warn2 "$name found at $($cmd.Source) but version check failed: $_"
        }
        return $true
    }
    Write-Fail "$name : NOT FOUND"
    return $false
}

function Install-Winget {
    param(
        [string]$Id,
        [string]$Label,
        [string]$ExistingCmd = "",
        [switch]$NeedsAdmin,
        [switch]$UserScope
    )
    if ($ExistingCmd -and (Test-Cmd $ExistingCmd)) {
        Write-Ok "$Label already available in PATH ($((Get-Command $ExistingCmd).Source)), skipping."
        return $true
    }
    if (-not (Test-Cmd "winget")) {
        Write-Fail "winget not found. Install/update 'App Installer' from Microsoft Store first."
        return $false
    }
    $listed = winget list --id $Id -e --accept-source-agreements 2>$null | Out-String
    if ($listed -match [regex]::Escape($Id)) {
        Write-Ok "$Label already installed (winget: $Id), skipping."
        return $true
    }
    if ($CheckOnly) {
        $adminTag = if ($NeedsAdmin) { " [install requires Admin]" } else { " [user-level install]" }
        Write-Warn2 "$Label not installed (CheckOnly, skipping)$adminTag."
        return $false
    }
    if ($NeedsAdmin -and -not (Test-IsAdmin)) {
        Write-Fail "$Label requires Administrator privileges. Install it from an Admin PowerShell first, then re-run this script."
        Write-Info "Admin command: winget install --id $Id -e --accept-package-agreements --accept-source-agreements"
        return $false
    }
    Write-Host "Installing $Label via winget ($Id) ..."
    if ($UserScope) {
        & winget install --id $Id -e --scope user --silent --accept-package-agreements --accept-source-agreements
    } else {
        & winget install --id $Id -e --silent --accept-package-agreements --accept-source-agreements
    }
    $code = $LASTEXITCODE
    Refresh-Path
    if ($code -eq 0 -or $code -eq -1978335189) {
        Write-Ok "$Label installed via winget."
        return $true
    }
    Write-Fail "winget install $Label failed (exit code: $code)."
    return $false
}

$isAdmin = Test-IsAdmin
Write-Host "Orca stack setup v3 - $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
Write-Host "Admin mode : $isAdmin"
Write-Host "ProjectDir : $ProjectDir"
if ($CheckOnly) {
    Write-Warn2 "CheckOnly mode: nothing will be installed, no log file will be written."
} else {
    Write-Host "Log file   : $LogFile"
}
Refresh-Path

# ---------- 1. Base tools ----------
Write-Step "1/6 Base tools (Git, Node.js LTS, Orca, Tailscale)"
Install-Winget -Id "Git.Git"           -Label "Git"         -ExistingCmd "git"  -NeedsAdmin | Out-Null
Install-Winget -Id "OpenJS.NodeJS.LTS" -Label "Node.js LTS" -ExistingCmd "node" -NeedsAdmin | Out-Null

if (Test-OrcaInstalled) {
    $orcaPath = Get-OrcaExePath
    Write-Ok "Orca Desktop already installed$(if ($orcaPath) { " ($orcaPath)" }), skipping."
} else {
    $orcaOk = Install-Winget -Id "StablyAI.Orca" -Label "Orca" -UserScope
    if (-not $CheckOnly -and -not $orcaOk -and -not (Test-OrcaInstalled)) {
        Write-Step "Orca fallback: official GitHub installer"
        try {
            $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
            if ($arch -eq "ARM64") {
                $url = "https://github.com/stablyai/orca/releases/latest/download/orca-windows-setup-arm64.exe"
            } else {
                $url = "https://github.com/stablyai/orca/releases/latest/download/orca-windows-setup.exe"
            }
            $installer = Join-Path $env:TEMP "orca-windows-setup.exe"
            Write-Host "Downloading $url ..."
            Invoke-WebRequest -Uri $url -OutFile $installer -UseBasicParsing
            $sig = Get-AuthenticodeSignature -FilePath $installer
            Write-Info "Installer signature status: $($sig.Status); signer: $($sig.SignerCertificate.Subject)"
            if ($sig.Status -ne "Valid") {
                throw "Orca installer signature is not Valid. Refusing to run it."
            }
            $proc = Start-Process -FilePath $installer -ArgumentList "/S" -Wait -PassThru
            Refresh-Path
            if ($proc.ExitCode -eq 0 -and (Test-OrcaInstalled)) {
                Write-Ok "Orca Desktop installed via GitHub installer."
            } else {
                Write-Fail "Orca installer exited with code $($proc.ExitCode)."
            }
        } catch {
            Write-Fail "Orca fallback failed: $_"
            Write-Warn2 "Download Orca manually from https://orca.dev/download"
        }
    }
}

if (-not $SkipTailscale) {
    Install-Winget -Id "Tailscale.Tailscale" -Label "Tailscale" -ExistingCmd "tailscale" -NeedsAdmin | Out-Null
} else {
    Write-Info "Skipping Tailscale (-SkipTailscale)."
}
Refresh-Path

# ---------- 2. Node version & npm check ----------
Write-Step "2/6 Node.js version & npm check"
$dshNodeOk = $false
if (Test-Cmd "node") {
    $nodeVerRaw = (& node -v 2>$null) -replace '^v',''
    Write-Host "Node.js version: $nodeVerRaw"
    try {
        $v = [version]$nodeVerRaw
        if ($v -ge [version]"24.9.0") {
            Write-Ok "Node.js $nodeVerRaw is new enough for current dsh builds."
            $dshNodeOk = $true
        } elseif ($v -ge [version]"22.19.0") {
            Write-Warn2 "Node.js $nodeVerRaw may work, but current dsh builds can require Node 24.9+. Upgrading Node LTS is recommended."
            $dshNodeOk = $true
        } else {
            Write-Fail "Node.js $nodeVerRaw is too old for DeepSeek Harness."
            Write-Warn2 "Upgrade first in Admin PowerShell: winget upgrade --id OpenJS.NodeJS.LTS -e --accept-package-agreements --accept-source-agreements"
        }
    } catch {
        Write-Warn2 "Could not parse Node.js version '$nodeVerRaw'."
    }
} else {
    Write-Fail "Node.js not found. CodeBuddy CLI and dsh require Node.js."
}

$npmRegistryOk = $false
if (Test-Cmd "npm") {
    $npmRegistry = ((& npm.cmd config get registry 2>$null | Select-Object -First 1) + "").Trim()
    $npmPrefix   = ((& npm.cmd config get prefix 2>$null | Select-Object -First 1) + "").Trim()
    Write-Info "npm registry: $npmRegistry"
    Write-Info "npm global prefix: $npmPrefix"
    Write-Info "If the prefix is under Program Files, npm -g installs may need Admin or a user prefix."
    if ($npmRegistry.TrimEnd('/') -eq "https://registry.npmjs.org") {
        $npmRegistryOk = $true
    } else {
        Write-Warn2 "npm registry is NOT the official npm registry. npm installs in this script will be refused."
        Write-Warn2 "Do not change it automatically; report it and wait for the user to decide."
    }
}

# ---------- 3. AGY ----------
Write-Step "3/6 AGY (Antigravity CLI)"
Refresh-Path
if ($SkipAgy) {
    Write-Info "Skipping AGY (-SkipAgy)."
} elseif (Test-Cmd "agy") {
    Write-Ok "agy already installed ($((Get-Command agy).Source)), skipping."
} elseif (Test-Path (Join-Path $env:LOCALAPPDATA "agy\bin\agy.exe")) {
    Write-Ok "agy.exe exists at $env:LOCALAPPDATA\agy\bin\agy.exe but is not in PATH yet. Reopen the terminal; skipping reinstall."
} elseif ($CheckOnly) {
    Write-Warn2 "agy not installed (CheckOnly). [user-level install]"
} else {
    try {
        if ($AgyInstallerPath) {
            $agyScript = $AgyInstallerPath
            if (-not (Test-Path $agyScript)) { throw "Reviewed AGY installer not found: $agyScript" }
            Write-Host "Using previously reviewed AGY installer: $agyScript"
        } else {
            $agyScript = Join-Path $env:TEMP "agy-install.ps1"
            Write-Host "Downloading official AGY installer to $agyScript ..."
            Invoke-WebRequest -Uri "https://antigravity.google/cli/install.ps1" -OutFile $agyScript -UseBasicParsing
        }
        if (-not (Test-Path $agyScript) -or (Get-Item $agyScript).Length -eq 0) {
            throw "AGY installer file is empty."
        }
        $hash = (Get-FileHash -Path $agyScript -Algorithm SHA256).Hash
        Write-Info "agy installer SHA256: $hash"
        if ($AgyInstallerSha256 -and $hash -ne $AgyInstallerSha256.Trim().ToUpper()) {
            throw "AGY installer hash does not match the reviewed hash. Refusing to run it."
        }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $agyScript
        if ($LASTEXITCODE -ne 0) {
            Write-Fail "agy installer exited with code $LASTEXITCODE."
        } else {
            Refresh-Path
            if (Test-Cmd "agy") { Write-Ok "agy installed successfully." }
            else { Write-Warn2 "agy installer finished, but 'agy' not yet in PATH. Reopen the terminal." }
        }
    } catch {
        Write-Fail "agy install failed: $_"
    }
}

# ---------- 4. CodeBuddy CLI ----------
Write-Step "4/6 CodeBuddy CLI (WorkBuddy)"
Refresh-Path
if (Test-Cmd "codebuddy") {
    Write-Ok "codebuddy already installed ($((Get-Command codebuddy).Source)), skipping."
} elseif ($CheckOnly) {
    Write-Warn2 "codebuddy not installed (CheckOnly). [user-level if npm prefix is user-writable]"
} elseif ((Test-Cmd "npm") -and -not $npmRegistryOk) {
    Write-Fail "Refusing npm install: registry is not https://registry.npmjs.org/ (see section 2)."
} elseif (Test-Cmd "npm") {
    Write-Host "Installing @tencent-ai/codebuddy-code via npm ..."
    & npm.cmd install -g @tencent-ai/codebuddy-code
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "npm install @tencent-ai/codebuddy-code failed (exit code: $LASTEXITCODE)."
    } else {
        Refresh-Path
        Write-Ok "codebuddy installed."
    }
} else {
    Write-Fail "npm not found, cannot install CodeBuddy CLI."
}

# ---------- 5. DeepSeek Harness ----------
Write-Step "5/6 DeepSeek Harness (dsh)"
Refresh-Path
if (Test-Cmd "dsh") {
    Write-Ok "dsh already installed ($((Get-Command dsh).Source)), skipping."
} elseif ($CheckOnly) {
    Write-Warn2 "dsh not installed (CheckOnly). [user-level if npm prefix is user-writable]"
} elseif (-not $dshNodeOk) {
    Write-Fail "Skipping dsh install because Node.js is missing or too old."
} elseif ((Test-Cmd "npm") -and -not $npmRegistryOk) {
    Write-Fail "Refusing npm install: registry is not https://registry.npmjs.org/ (see section 2)."
} elseif (Test-Cmd "npm") {
    Write-Host "Installing @deepseek-ai/dsh via npm ..."
    & npm.cmd install -g @deepseek-ai/dsh
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "npm install @deepseek-ai/dsh failed (exit code: $LASTEXITCODE)."
    } else {
        Refresh-Path
        Write-Ok "dsh installed."
    }
} else {
    Write-Fail "npm not found, cannot install dsh."
}

# ---------- 6. Test project + final check ----------
Write-Step "6/6 Test project folder and final check"
if (-not $CheckOnly) {
    if (-not (Test-Path $ProjectDir)) {
        New-Item -ItemType Directory -Path $ProjectDir -Force | Out-Null
        Set-Content -Path (Join-Path $ProjectDir "README.md") -Value "# Orca test project`nUsed to test AGY / CodeBuddy / DeepSeek Harness inside Orca." -Encoding UTF8
    }
    if ((Test-Cmd "git") -and -not (Test-Path (Join-Path $ProjectDir ".git"))) {
        Push-Location $ProjectDir
        git init | Out-Null
        git add . | Out-Null
        git -c user.name="Orca Test" -c user.email="test@local" commit -m "init test project" | Out-Null
        Pop-Location
    }
    Write-Ok "Test project ready: $ProjectDir"
} else {
    if (Test-Path $ProjectDir) { Write-Ok "Test project exists: $ProjectDir" }
    else { Write-Info "Test project not yet created (CheckOnly): $ProjectDir" }
}

Refresh-Path
Write-Host "`n----- Final check -----"
Show-Version "git"       "--version" | Out-Null
Show-Version "node"      "-v"        | Out-Null
Show-Version "npm"       "-v"        | Out-Null
$orcaExe = Get-OrcaExePath
if ($orcaExe) { Write-Ok "Orca Desktop : Installed ($orcaExe)" }
elseif (Test-OrcaInstalled) { Write-Ok "Orca Desktop : Installed (winget record found)" }
else { Write-Fail "Orca Desktop : NOT FOUND" }
if (Test-Cmd "orca") { Show-Version "orca" "--version" | Out-Null }
else { Write-Info "orca CLI : NOT REGISTERED YET (normal before: open Orca -> Settings -> General -> Orca CLI)" }
Show-Version "agy"       "--version" | Out-Null
Show-Version "codebuddy" "--version" | Out-Null
Show-Version "dsh"       "--version" | Out-Null
if (-not $SkipTailscale) { Show-Version "tailscale" "version" | Out-Null }

$userPolicy = Get-ExecutionPolicy -Scope CurrentUser
Write-Info "PowerShell ExecutionPolicy (CurrentUser): $userPolicy"
if ($userPolicy -eq "Restricted" -or $userPolicy -eq "AllSigned" -or $userPolicy -eq "Undefined") {
    Write-Warn2 "This may block npm .ps1 shims (codebuddy/dsh) in new terminals."
    Write-Warn2 "Fix once, yourself, in PowerShell: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser"
}

Write-Host "`n----- Manual next steps (script cannot do these) -----"
Write-Host "1. Open Orca once: Settings -> General -> Orca CLI -> Register."
Write-Host "2. In Orca: Settings -> Agents -> Refresh."
Write-Host "3. Run 'agy' and sign in with your Google account. Check quota with /usage."
Write-Host "4. Run 'codebuddy' and sign in with your WorkBuddy/CodeBuddy account."
Write-Host "5. DeepSeek: create an API key with a spending limit; paste it inside Orca or dsh settings. Never paste keys into chat."
Write-Host "6. In Orca, open: $ProjectDir and give each agent one small test task."
if (-not $CheckOnly) { Write-Host "`nDone. Log saved to: $LogFile" }

if (-not $CheckOnly) { try { Stop-Transcript | Out-Null } catch {} }
