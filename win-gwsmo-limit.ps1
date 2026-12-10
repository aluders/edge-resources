# ==============================================================================
# Set-GwsmoMailboxSize.ps1
# Sets the Google Workspace Sync for Microsoft Outlook (GWSMO) local mailbox
# size limit through the MaxStorePstSizeMegaBytes registry value.
#
# Usage:
#   irm gwsmo.vcc.net | iex
#
# Notes:
#   - Run as the logged-in user, non-elevated. The setting lives in HKCU, so
#     running as SYSTEM or another admin account would set the wrong user.
#   - Applies to the primary mailbox and any delegated mailboxes the user opens.
#   - While the value is set, GWSMO hides "Set mailbox size limit" in its tray
#     menu. Choose [R] to remove the value and hand control back to the tray.
#   - Mail beyond the limit stays in Gmail; it just isn't kept in the local PST.
#   - For 32-bit Outlook on 64-bit Windows, the value is also written to the
#     Wow6432Node path, as Google's documentation describes.
#
# Changelog:
#   1.0 - Initial release
# ==============================================================================

& {

# ---- CONFIG ------------------------------------------------------------------
$Version    = '1.0'
$MinGB      = 1
$MaxGB      = 49    # Outlook's default PST cap is 50 GB; stay under it
$RegPath    = 'HKCU:\Software\Google\Google Apps Sync\EmailSync'
$RegPathWow = 'HKCU:\Software\Wow6432Node\Google\Google Apps Sync\EmailSync'
$ValueName  = 'MaxStorePstSizeMegaBytes'
$PstRoot    = Join-Path $env:LOCALAPPDATA 'Google\Google Apps Sync'
$CloseWait  = 30    # seconds to wait for Outlook to close
# ------------------------------------------------------------------------------

function Write-Ok   ($m) { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Info ($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn ($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[x] $m" -ForegroundColor Red }

function Get-OutlookBitness {
    # Click-to-Run first, then MSI installs
    $c2r = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue
    if ($c2r.Platform) { return $c2r.Platform }
    foreach ($p in 'HKLM:\SOFTWARE\Microsoft\Office\16.0\Outlook',
                   'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Office\16.0\Outlook') {
        $b = (Get-ItemProperty $p -ErrorAction SilentlyContinue).Bitness
        if ($b) { return $b }
    }
    return $null
}

function Get-LimitMB ($path) {
    (Get-ItemProperty -Path $path -Name $ValueName -ErrorAction SilentlyContinue).$ValueName
}

function Format-GB ($bytes) { '{0:N1} GB' -f ($bytes / 1GB) }

Write-Host ""
Write-Host "GWSMO Mailbox Size Limit v$Version" -ForegroundColor White
Write-Host ""

# ---- Preflight ---------------------------------------------------------------
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($id.IsSystem) {
    Write-Err "Running as SYSTEM. Run this as the user whose mailbox you're changing."
    return
}
Write-Info "User: $($id.Name)"

$gwsmoInstalled = (Test-Path 'HKCU:\Software\Google\Google Apps Sync') -or
                  (Test-Path "${env:ProgramFiles(x86)}\Google\Google Apps Sync") -or
                  (Test-Path "$env:ProgramFiles\Google\Google Apps Sync")
if (-not $gwsmoInstalled) {
    Write-Warn "GWSMO doesn't appear to be installed or set up for this user."
    $a = Read-Host "Continue anyway? [y/N]"
    if ($a -notmatch '^[Yy]') { Write-Info "Cancelled. No changes made."; return }
}

$bitness = Get-OutlookBitness
$useWow  = ($bitness -eq 'x86') -and [Environment]::Is64BitOperatingSystem
if ($bitness) { Write-Info "Outlook: $bitness" } else { Write-Warn "Couldn't detect Outlook bitness." }

$targets = @($RegPath)
if ($useWow) { $targets += $RegPathWow }

# ---- Current state -----------------------------------------------------------
$current = Get-LimitMB $RegPath
if ($null -eq $current -and $useWow) { $current = Get-LimitMB $RegPathWow }
if ($null -ne $current) {
    Write-Info ("Current limit: {0} MB ({1:N1} GB, set by registry)" -f $current, ($current / 1024))
} else {
    Write-Info "Current limit: not set in registry (GWSMO tray setting applies)"
}

$psts = Get-ChildItem -Path $PstRoot -Recurse -Filter *.pst -ErrorAction SilentlyContinue
$largestPst = 0
foreach ($p in $psts) {
    Write-Info "PST: $($p.FullName) ($(Format-GB $p.Length))"
    if ($p.Length -gt $largestPst) { $largestPst = $p.Length }
}
if (-not $psts) { Write-Info "No GWSMO PST files found under $PstRoot" }

Write-Host ""

# ---- Prompt ------------------------------------------------------------------
$mode = $null
while (-not $mode) {
    $in = Read-Host "Limit in GB ($MinGB-$MaxGB), R to remove, or Enter to cancel"
    if ([string]::IsNullOrWhiteSpace($in)) { Write-Info "Cancelled. No changes made."; return }
    $in = $in.Trim()
    $gb = 0
    if ($in -match '^[Rr]$') {
        $mode = 'remove'
    } elseif ([int]::TryParse($in, [ref]$gb) -and $gb -ge $MinGB -and $gb -le $MaxGB) {
        $mode = 'set'
    } else {
        Write-Warn "Enter a whole number from $MinGB to $MaxGB."
    }
}

$mb = $gb * 1024
if ($mode -eq 'set' -and $current -eq $mb) {
    Write-Ok "Limit is already $gb GB. Nothing to change."
    return
}
if ($mode -eq 'remove' -and $null -eq $current) {
    Write-Ok "No registry limit is set. Nothing to remove."
    return
}

# ---- Close Outlook -----------------------------------------------------------
$wasRunning = $false
$ol = Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue
if ($ol) {
    Write-Warn "Outlook is running and should be closed while the limit changes."
    $a = Read-Host "Close Outlook now? [Y/n]"
    if ($a -notmatch '^[Nn]') {
        $wasRunning = $true
        $ol | ForEach-Object { $_.CloseMainWindow() | Out-Null }
        $ol | Wait-Process -Timeout $CloseWait -ErrorAction SilentlyContinue
        if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
            Write-Warn "Outlook didn't close within $CloseWait seconds. Close it manually; the change applies next launch."
            $wasRunning = $false
        } else {
            Write-Ok "Outlook closed."
        }
    } else {
        Write-Warn "Leaving Outlook open. The change applies next time Outlook starts."
    }
}

# ---- Apply -------------------------------------------------------------------
if ($mode -eq 'set') {
    foreach ($t in $targets) {
        if (-not (Test-Path $t)) { New-Item -Path $t -Force | Out-Null }
        New-ItemProperty -Path $t -Name $ValueName -PropertyType DWord -Value $mb -Force | Out-Null
        Write-Ok "Set $ValueName = $mb ($gb GB) in $t"
    }
    if ($largestPst -gt ($gb * 1GB)) {
        Write-Warn "The PST is already $(Format-GB $largestPst), larger than the new limit."
        Write-Warn "The file won't shrink on its own. Compact it in Outlook to reclaim disk space."
    }
} else {
    foreach ($t in @($RegPath, $RegPathWow)) {
        if ($null -ne (Get-LimitMB $t)) {
            Remove-ItemProperty -Path $t -Name $ValueName -ErrorAction SilentlyContinue
            Write-Ok "Removed $ValueName from $t"
        }
    }
    Write-Info "The GWSMO tray menu's 'Set mailbox size limit' option is available again."
}

# ---- Reopen Outlook ----------------------------------------------------------
if ($wasRunning) {
    $a = Read-Host "Reopen Outlook? [Y/n]"
    if ($a -notmatch '^[Nn]') {
        Start-Process outlook.exe -ErrorAction SilentlyContinue
        Write-Ok "Outlook started."
    }
}

Write-Ok "Done."

}
