# stage-c2-openssh-hardened.ps1
# Hardened OpenSSH Server setup for Windows (Stage C2)
#
# Key improvements over naive manual edits:
#   - Installs OpenSSH Server BEFORE writing authorized_keys & editing sshd_config.
#   - Verifies Muse's Ed25519 public key SHA256 fingerprint before writing.
#   - Writes authorized_keys as UTF-8 WITHOUT BOM (avoids PowerShell 5.1 BOM bug).
#   - Uses Windows SIDs (*S-1-5-32-544, *S-1-5-18) for icacls (works on Chinese Windows).
#   - Inserts global sshd_config directives STRICTLY BEFORE the first 'Match' block
#     (avoids breaking 'Match Group administrators' at the bottom of Windows sshd_config).
#   - Creates firewall rule with -Profile Any (Tailscale adapter is often marked Public),
#     scoped to Tailscale adapter + allowed CIDR (or Muse's exact /32 IP).
#   - Disables ALL default OpenSSH-Server-In-TCP rules (which allow broader access).
#   - Runs 'sshd.exe -t' and auto-restores backup if syntax check fails.
#   - Includes -CheckOnly (read-only audit) and -Rollback (clean undo).
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\stage-c2-openssh-hardened.ps1 -CheckOnly
#   powershell -ExecutionPolicy Bypass -File .\stage-c2-openssh-hardened.ps1 -AllowedTailscaleCidr "100.x.y.z/32"   (Admin)
#   powershell -ExecutionPolicy Bypass -File .\stage-c2-openssh-hardened.ps1 -Rollback                                (Admin)

param(
    [switch]$CheckOnly,
    [switch]$Rollback,
    [string]$AllowedUser = "1",
    [string]$AllowedTailscaleCidr = "100.64.0.0/10",
    [string]$MusePublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0lJMzHmkwuzmmiJGi8JZNbJ4oV0qi0wh0sICXcStgH hatch",
    [string]$ExpectedFingerprint = "SHA256:jPayI2kBLoj+HJxQ1PLn1eEx5Z4NbwWZmBXlh0mXkpg",
    [switch]$KeepPasswordAuth,
    [switch]$SkipInterfaceScope
)

$ErrorActionPreference = "Continue"

$SshDir         = "C:\ProgramData\ssh"
$ConfigPath     = Join-Path $SshDir "sshd_config"
$OrigBackupPath = Join-Path $SshDir "sshd_config.bak.orig"
$AdminKeysPath  = Join-Path $SshDir "administrators_authorized_keys"
$CustomRuleName = "OpenSSH-Tailscale-Only-In-TCP"
$SshdExe        = "$env:WINDIR\System32\OpenSSH\sshd.exe"
$SshKeygenExe   = "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe"
$PsExe          = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$Utf8NoBom      = New-Object System.Text.UTF8Encoding($false)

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

function Get-SshKeyFingerprint($keyLine) {
    $parts = ($keyLine.Trim() -split '\s+')
    if ($parts.Count -lt 2) { throw "Invalid SSH public key format." }
    $raw = [Convert]::FromBase64String($parts[1])
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($raw)
        $b64  = [Convert]::ToBase64String($hash).TrimEnd('=')
        return "SHA256:$b64"
    } finally {
        $sha.Dispose()
    }
}

function Normalize-TailscaleCidr($cidr) {
    $c = $cidr.Trim()
    if ($c -match '^100\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') {
        $c = "$c/32"
    }
    if ($c -notmatch '^100\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})$') {
        throw "Refusing non-Tailscale RemoteAddress '$cidr'. Must be inside 100.64.0.0/10 (e.g. 100.64.0.0/10 or 100.x.y.z/32)."
    }
    $oct2 = [int]$Matches[1]
    $oct3 = [int]$Matches[2]
    $oct4 = [int]$Matches[3]
    $mask = [int]$Matches[4]
    if ($oct2 -lt 64 -or $oct2 -gt 127 -or $oct3 -gt 255 -or $oct4 -gt 255 -or $mask -lt 10 -or $mask -gt 32) {
        throw "Refusing out-of-range Tailscale CIDR '$cidr'. Expected 100.64.0.0/10 subnet or /32 host."
    }
    return $c
}

function Test-UserInAdministrators($userName) {
    try {
        $members = Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction Stop
        foreach ($m in $members) {
            $leaf = ($m.Name -split '\\')[-1]
            if ($leaf -ieq $userName -or $m.Name -ieq $userName) {
                return $true
            }
        }
        return $false
    } catch {
        Write-Warn2 "Could not query Administrators via SID (falling back to 'net localgroup'): $_"
        $out = (& net localgroup administrators 2>$null | Out-String)
        return ($out -match "(?m)^$([regex]::Escape($userName))\s*$")
    }
}

function Get-TailscaleAdapters {
    return @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceDescription -like "*Tailscale*" -or $_.Name -like "*Tailscale*"
    })
}

# ---------- ROLLBACK MODE ----------
if ($Rollback) {
    Write-Step "Stage C2 ROLLBACK"
    if (-not (Test-IsAdmin)) {
        Write-Fail "Rollback requires Administrator privileges."
        exit 1
    }

    if (Get-Service -Name sshd -ErrorAction SilentlyContinue) {
        Stop-Service -Name sshd -Force -ErrorAction SilentlyContinue
        Set-Service -Name sshd -StartupType Disabled -ErrorAction SilentlyContinue
        Write-Ok "sshd stopped and set to Disabled."
    } else {
        Write-Info "sshd service not installed."
    }

    Get-NetFirewallRule -DisplayName $CustomRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    Get-NetFirewallRule -Name $CustomRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    Write-Ok "Removed custom firewall rule ($CustomRuleName) if present."

    $keyBody = (($MusePublicKey.Trim() -split '\s+')[1])
    foreach ($kf in @($AdminKeysPath, "C:\Users\$AllowedUser\.ssh\authorized_keys")) {
        if (Test-Path $kf) {
            $lines = [System.IO.File]::ReadAllLines($kf)
            $filtered = @($lines | Where-Object { $_ -notlike "*$keyBody*" })
            [System.IO.File]::WriteAllLines($kf, $filtered, $Utf8NoBom)
            Write-Ok "Removed Muse key line (if present) from: $kf"
        }
    }

    if (Test-Path $OrigBackupPath) {
        Copy-Item -Path $OrigBackupPath -Destination $ConfigPath -Force
        Write-Ok "Restored original sshd_config from: $OrigBackupPath"
    } else {
        Write-Warn2 "Original backup $OrigBackupPath not found; sshd_config left as-is (service is disabled)."
    }

    Write-Host "`nRollback finished. Also remember to remove/disable device 'muse' in Tailscale admin console."
    exit 0
}

# ---------- CHECK / SETUP ----------
$isAdmin = Test-IsAdmin
Write-Step "Stage C2: OpenSSH Server check & harden"
Write-Info "Admin mode  : $isAdmin"
Write-Info "CheckOnly   : $CheckOnly"
Write-Info "Current user: $(& whoami 2>$null)"
Write-Info "Target user : $AllowedUser"

try {
    $NormalizedCidr = Normalize-TailscaleCidr $AllowedTailscaleCidr
    Write-Ok "Allowed Tailscale CIDR validated: $NormalizedCidr"
} catch {
    Write-Fail $_
    exit 1
}

try {
    $computedFp = Get-SshKeyFingerprint $MusePublicKey
    Write-Info "Muse key fingerprint: $computedFp"
    if ($ExpectedFingerprint -and $computedFp -ne $ExpectedFingerprint.Trim()) {
        Write-Fail "Public key fingerprint mismatch! Expected '$ExpectedFingerprint', got '$computedFp'."
        exit 1
    }
    Write-Ok "Muse Ed25519 public key fingerprint verified."
} catch {
    Write-Fail "Public key check failed: $_"
    exit 1
}

$targetIsAdmin = Test-UserInAdministrators $AllowedUser
Write-Info "User '$AllowedUser' in Administrators group (SID S-1-5-32-544): $targetIsAdmin"
$TargetKeyPath = if ($targetIsAdmin) { $AdminKeysPath } else { "C:\Users\$AllowedUser\.ssh\authorized_keys" }
Write-Info "Target authorized_keys path: $TargetKeyPath"

$tsAdapters = Get-TailscaleAdapters
$activeTsAdapter = $tsAdapters | Where-Object { $_.Status -eq "Up" } | Select-Object -First 1
if ($activeTsAdapter) {
    $tsProf = Get-NetConnectionProfile -InterfaceIndex $activeTsAdapter.ifIndex -ErrorAction SilentlyContinue
    Write-Ok "Tailscale adapter found: $($activeTsAdapter.Name) (Status: Up, Profile: $($tsProf.NetworkCategory))"
} elseif ($tsAdapters.Count -gt 0) {
    Write-Warn2 "Tailscale adapter exists ($($tsAdapters[0].Name)) but Status is '$($tsAdapters[0].Status)'. Sign in to Tailscale first."
} else {
    Write-Warn2 "No Tailscale adapter detected yet. Complete Stage C1 first."
}

$cap = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0" -ErrorAction SilentlyContinue
if ($cap) {
    Write-Info "OpenSSH.Server capability state: $($cap.State)"
} else {
    Write-Info "OpenSSH.Server capability check requires Admin (skipped or unavailable)."
}

$sshdSvc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($sshdSvc) {
    Write-Info "sshd service: Status=$($sshdSvc.Status), StartType=$($sshdSvc.StartType)"
} else {
    Write-Info "sshd service: NOT INSTALLED YET"
}

if ($CheckOnly) {
    Write-Step "CheckOnly Summary (read-only)"
    $fwRules = Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -like "*OpenSSH*" -or $_.DisplayName -like "*OpenSSH*"
    }
    if ($fwRules) {
        foreach ($r in $fwRules) {
            Write-Info "Firewall rule: $($r.Name) | Display='$($r.DisplayName)' | Enabled=$($r.Enabled) | Action=$($r.Action) | Profile=$($r.Profile)"
        }
    } else {
        Write-Info "No OpenSSH firewall rules found yet."
    }
    if (Test-Path $ConfigPath) { Write-Info "sshd_config exists: $ConfigPath" }
    if (Test-Path $TargetKeyPath) { Write-Info "authorized_keys exists: $TargetKeyPath" }
    if (Test-Path (Join-Path $SshDir "ssh_host_ed25519_key.pub")) {
        $hostFp = & $SshKeygenExe -lf (Join-Path $SshDir "ssh_host_ed25519_key.pub") 2>&1
        Write-Info "Host Ed25519 fingerprint: $hostFp"
    }
    Write-Ok "CheckOnly finished. No changes were made."
    exit 0
}

# ---------- APPLY CHANGES (ADMIN REQUIRED) ----------
if (-not $isAdmin) {
    Write-Fail "Applying Stage C2 requires Administrator privileges (Admin PowerShell)."
    exit 1
}

if (-not $activeTsAdapter -and -not $SkipInterfaceScope) {
    Write-Fail "Tailscale adapter is not active (Up). Complete Stage C1 login first so firewall can bind safely to Tailscale."
    Write-Info "Wait until 'tailscale status' shows Connected, then re-run this script."
    exit 1
}

# Step 1: Install OpenSSH Server FIRST
Write-Step "1/6 Ensure OpenSSH Server is installed"
$cap = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
if ($cap.State -ne "Installed") {
    Write-Host "Installing OpenSSH.Server~~~~0.0.1.0 ..."
    try {
        Add-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0" -ErrorAction Stop | Out-Null
    } catch {
        Write-Fail "Failed to install OpenSSH Server: $_"
        exit 1
    }
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        Write-Fail "OpenSSH Server install finished, but 'sshd' service is still missing."
        exit 1
    }
    Write-Ok "OpenSSH Server installed."
} else {
    Write-Ok "OpenSSH Server already installed."
}

# Step 2: Lock down firewall BEFORE leaving sshd running
Write-Step "2/6 Lock down Windows Firewall (Tailscale only, TCP 22)"
$defaultRules = Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -like "OpenSSH-Server-In-TCP*" -or ($_.DisplayName -like "*OpenSSH*Server*" -and $_.Name -ne $CustomRuleName)
}
foreach ($dr in $defaultRules) {
    Disable-NetFirewallRule -Name $dr.Name -ErrorAction SilentlyContinue
    Write-Ok "Disabled default rule: $($dr.Name) ($($dr.DisplayName))"
}

# Warn if any other enabled inbound allow rule opens TCP 22 broadly
$other22 = Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -ne $CustomRuleName -and ($_.Name -notlike "OpenSSH-Server-In-TCP*")
} | Where-Object {
    $pf = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $_ -ErrorAction SilentlyContinue
    $pf -and $pf.Protocol -eq "TCP" -and ($pf.LocalPort -contains "22" -or $pf.LocalPort -eq "22")
}
foreach ($orule in $other22) {
    Write-Warn2 "Another enabled TCP 22 allow rule exists: $($orule.Name) ($($orule.DisplayName)). Please inspect it manually."
}

Get-NetFirewallRule -Name $CustomRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
$fwParams = @{
    Name          = $CustomRuleName
    DisplayName   = "OpenSSH Server (Tailscale Only)"
    Direction     = "Inbound"
    Action        = "Allow"
    Protocol      = "TCP"
    LocalPort     = 22
    RemoteAddress = $NormalizedCidr
    Profile       = "Any"
}
if (-not $SkipInterfaceScope -and $activeTsAdapter) {
    $fwParams["InterfaceAlias"] = $activeTsAdapter.Name
}
New-NetFirewallRule @fwParams | Out-Null
Write-Ok "Created firewall rule '$CustomRuleName' -> RemoteAddress=$NormalizedCidr, Profile=Any$(if ($fwParams.ContainsKey('InterfaceAlias')) { ", Interface=$($fwParams['InterfaceAlias'])" })"

# Step 3: Initialize C:\ProgramData\ssh (sshd_config & host keys)
Write-Step "3/6 Initialize OpenSSH config & host keys"
if (-not (Test-Path $ConfigPath) -or -not (Test-Path (Join-Path $SshDir "ssh_host_ed25519_key.pub"))) {
    Start-Service -Name sshd -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
if (-not (Test-Path $ConfigPath)) {
    Write-Fail "sshd_config not found at $ConfigPath even after starting sshd."
    exit 1
}
Write-Ok "sshd_config and host key directory ready."

# Step 4: Write Muse's public key WITHOUT BOM & lock ACL using SIDs
Write-Step "4/6 Write authorized_keys (UTF-8 no BOM) & set strict ACL"
$keyDir = Split-Path -Parent $TargetKeyPath
if (-not (Test-Path $keyDir)) {
    New-Item -ItemType Directory -Path $keyDir -Force | Out-Null
}
$keyBody = ($MusePublicKey.Trim() -split '\s+')[1]
$existingLines = @()
if (Test-Path $TargetKeyPath) {
    $existingLines = @([System.IO.File]::ReadAllLines($TargetKeyPath) | Where-Object { $_ -ne "" })
}
$alreadyHasKey = $false
foreach ($line in $existingLines) {
    if ($line -like "*$keyBody*") { $alreadyHasKey = $true; break }
}
if (-not $alreadyHasKey) {
    $newLines = @($existingLines) + $MusePublicKey.Trim()
    $content = ($newLines -join "`n") + "`n"
    [System.IO.File]::WriteAllText($TargetKeyPath, $content, $Utf8NoBom)
    Write-Ok "Added Muse public key to $TargetKeyPath (no BOM)."
} else {
    Write-Ok "Muse public key already present in $TargetKeyPath."
}

if ($targetIsAdmin) {
    & icacls.exe $TargetKeyPath /setowner "*S-1-5-32-544" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warn2 "icacls /setowner returned exit code $LASTEXITCODE; continuing to lock permissions."
    }
    & icacls.exe $TargetKeyPath /inheritance:r /grant:r "*S-1-5-32-544:(F)" /grant:r "*S-1-5-18:(F)" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "icacls failed on $TargetKeyPath (exit code: $LASTEXITCODE)."
        exit 1
    }
    Write-Ok "Locked ACL on $TargetKeyPath (Administrators + SYSTEM only, via SIDs)."
} else {
    $userSid = (New-Object System.Security.Principal.NTAccount($AllowedUser)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    & icacls.exe $TargetKeyPath /inheritance:r /grant:r "*${userSid}:(F)" /grant:r "*S-1-5-32-544:(F)" /grant:r "*S-1-5-18:(F)" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "icacls failed on $TargetKeyPath (exit code: $LASTEXITCODE)."
        exit 1
    }
    Write-Ok "Locked ACL on $TargetKeyPath (user $AllowedUser + Administrators + SYSTEM)."
}

# Step 5: Safely update sshd_config (global directives strictly BEFORE first Match block)
Write-Step "5/6 Harden sshd_config (respecting Match blocks)"
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$runBackup = "$ConfigPath.bak.$stamp"
Copy-Item -Path $ConfigPath -Destination $runBackup -Force
if (-not (Test-Path $OrigBackupPath)) {
    Copy-Item -Path $ConfigPath -Destination $OrigBackupPath -Force
}
Write-Ok "Backup saved: $runBackup"

$rawLines = [System.IO.File]::ReadAllLines($ConfigPath)
$firstMatchIdx = -1
for ($i = 0; $i -lt $rawLines.Count; $i++) {
    if ($rawLines[$i] -match '^\s*Match\b') {
        $firstMatchIdx = $i
        break
    }
}

if ($firstMatchIdx -gt 0) {
    $globalPart = @($rawLines[0..($firstMatchIdx - 1)])
    $matchPart  = @($rawLines[$firstMatchIdx..($rawLines.Count - 1)])
} elseif ($firstMatchIdx -eq 0) {
    $globalPart = @()
    $matchPart  = @($rawLines)
} else {
    $globalPart = @($rawLines)
    $matchPart  = @()
}

$managedKeys = @(
    "PubkeyAuthentication",
    "PasswordAuthentication",
    "KbdInteractiveAuthentication",
    "AllowUsers",
    "MaxAuthTries",
    "LoginGraceTime",
    "ClientAliveInterval",
    "ClientAliveCountMax",
    "AllowTcpForwarding",
    "AllowAgentForwarding",
    "PermitTunnel"
)
$cleanedGlobal = New-Object System.Collections.Generic.List[string]
foreach ($line in $globalPart) {
    $isManaged = $false
    foreach ($k in $managedKeys) {
        if ($line -match "^\s*#?\s*$k\b") {
            $isManaged = $true
            break
        }
    }
    if ($isManaged) { continue }
    if ($line -match '^\s*Subsystem\s+sftp\b') {
        $cleanedGlobal.Add("# $line")
        continue
    }
    if ($line -match '^\s*#\s*--- Stage C2 Hardening') { continue }
    $cleanedGlobal.Add($line)
}

$pwdSetting = if ($KeepPasswordAuth) { "yes" } else { "no" }
$hardeningBlock = @(
    "",
    "# --- Stage C2 Hardening (global, placed before Match blocks) ---",
    "PubkeyAuthentication yes",
    "PasswordAuthentication $pwdSetting",
    "KbdInteractiveAuthentication no",
    "AllowUsers $AllowedUser",
    "MaxAuthTries 3",
    "LoginGraceTime 30",
    "ClientAliveInterval 60",
    "ClientAliveCountMax 3",
    "AllowTcpForwarding no",
    "AllowAgentForwarding no",
    "PermitTunnel no",
    ""
)

$finalLines = @($cleanedGlobal.ToArray()) + $hardeningBlock + $matchPart
[System.IO.File]::WriteAllText($ConfigPath, ($finalLines -join "`r`n") + "`r`n", $Utf8NoBom)

# Validate syntax BEFORE restarting sshd
$syntaxOut = (& $SshdExe -t -f $ConfigPath 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) {
    Write-Fail "sshd -t syntax validation FAILED (exit code $LASTEXITCODE):"
    Write-Host $syntaxOut -ForegroundColor Red
    Copy-Item -Path $runBackup -Destination $ConfigPath -Force
    Write-Warn2 "Restored previous sshd_config from $runBackup. sshd was NOT restarted with invalid config."
    exit 1
}
Write-Ok "sshd -t syntax validation passed."

# Step 6: Set default shell to PowerShell & restart sshd
Write-Step "6/6 Set default SSH shell to PowerShell & start sshd"
$regPath = "HKLM:\SOFTWARE\OpenSSH"
if (-not (Test-Path $regPath)) { New-Item -Path $regPath -Force | Out-Null }
Set-ItemProperty -Path $regPath -Name "DefaultShell" -Value $PsExe -Type String
Set-ItemProperty -Path $regPath -Name "DefaultShellCommandOption" -Value "-Command" -Type String
Write-Ok "DefaultShell set to $PsExe (-Command)."

Set-Service -Name sshd -StartupType Automatic
Restart-Service -Name sshd
Start-Sleep -Seconds 1
$svcAfter = Get-Service -Name sshd
Write-Ok "sshd service: Status=$($svcAfter.Status), StartType=$($svcAfter.StartType)"

# ---------- REPORT ----------
Write-Step "Final Stage C2 Report (send host fingerprint to Muse)"
Write-Host "ACL on ${TargetKeyPath}:"
& icacls.exe $TargetKeyPath
Write-Host ""
if (Test-Path (Join-Path $SshDir "ssh_host_ed25519_key.pub")) {
    $hostFp = & $SshKeygenExe -lf (Join-Path $SshDir "ssh_host_ed25519_key.pub") 2>&1
    Write-Ok "SSH Host Ed25519 fingerprint: $hostFp"
} else {
    Write-Warn2 "ssh_host_ed25519_key.pub not found!"
}
Write-Ok "AllowUsers configured: $AllowedUser (local whoami: $(& whoami 2>$null))"
Write-Ok "PasswordAuthentication: $pwdSetting"
Write-Ok "Firewall rule '$CustomRuleName': RemoteAddress=$NormalizedCidr, Profile=Any"
Write-Host "`nSTOP here and send the SSH Host Ed25519 fingerprint above to Muse for Stage C3 testing."
