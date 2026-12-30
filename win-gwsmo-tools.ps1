# ==============================================================
# gwsmo-tools.ps1 - GWSMO maintenance tools
# Edge Integrated - Edge Tools
#
# Usage:
#   irm gwsmo.vcc.net | iex
#
# Notes:
#   Menu of maintenance tools for Google Workspace Sync for
#   Microsoft Outlook (GWSMO).
#
#   1) Set local mailbox size limit
#
#     Writes MaxStorePstSizeMegaBytes (DWORD, MB) to
#     HKCU:\Software\Google\Google Apps Sync\EmailSync. Applies to
#     the primary mailbox and any delegated mailboxes the user
#     opens. While the value is set, GWSMO hides "Set mailbox size
#     limit" in its tray menu; R removes the value and hands
#     control back to the tray. Mail beyond the limit stays in
#     Gmail; it just isn't kept in the local PST. For 32-bit
#     Outlook on 64-bit Windows, the value is also written to the
#     Wow6432Node path, as Google's documentation describes.
#
#   2) Disable Outlook roaming signatures
#
#     Outlook's roaming signatures store signatures in the Exchange
#     mailbox. GWSMO doesn't implement this, so signatures fail to
#     save or get overwritten. Writes both value names (current and
#     legacy, same setting) as DWORD 1 to
#     HKCU:\Software\Microsoft\Office\<ver>\Outlook\Setup:
#       DisableRoamingSignatures
#       DisableRoamingSignaturesTemporaryToggle
#     Warns if a GPO/Intune policy value under
#     HKCU:\SOFTWARE\Policies\... sets roaming signatures on, since
#     policy takes precedence. Policy keys are never modified.
#
#   Run as the logged-in user, non-elevated. Both tools write to
#   HKCU, so running as SYSTEM or another admin account would
#   change the wrong user.
#
#   GWSMO only works with classic Outlook, so that's all this
#   targets.
#
#   Outlook is closed gracefully (never force-killed) to protect
#   the PST.
#
# Changelog:
#   1.4 - House style: standard header, DarkCyan bars, each tool
#         opens with a title bar, separator line above Select. No
#         change to what it does
#   1.3 - Added Outlook install check at startup (App Paths
#         registry entry). GWSMO check now reports "installed" /
#         "not found" to match.
#   1.2 - Removed Outlook bitness output. Detection still runs
#         silently so 32-bit Outlook gets the Wow6432Node mailbox
#         size value.
#   1.1 - Header and menu styled to match WU Toolkit: blue rule
#         bars, cyan title, bright white menu items, blank line
#         above the Select prompt.
#   1.0 - Combined Set-GwsmoMailboxSize.ps1 (1.0) and the roaming
#         signatures script (1.3) behind a menu. Signatures:
#         graceful Outlook restart instead of Stop-Process -Force,
#         skips values already set, policy warning only when a
#         policy value actually enables roaming, no 'exit' that
#         would close an irm|iex session.
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.4'
$MinGB         = 1
$MaxGB         = 49    # Outlook's default PST cap is 50 GB; stay under it
$RegPath       = 'HKCU:\Software\Google\Google Apps Sync\EmailSync'
$RegPathWow    = 'HKCU:\Software\Wow6432Node\Google\Google Apps Sync\EmailSync'
$ValueName     = 'MaxStorePstSizeMegaBytes'
$PstRoot       = Join-Path $env:LOCALAPPDATA 'Google\Google Apps Sync'
$SigValueNames = @('DisableRoamingSignatures', 'DisableRoamingSignaturesTemporaryToggle')
$CloseWait     = 30    # seconds to wait for Outlook to close
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
function Write-Ok   ($m) { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Info ($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn ($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[x] $m" -ForegroundColor Red }

function Write-Section {
    param([string]$Label)
    $bar = '=' * 60
    Write-Host ''
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

# ---- Helpers -------------------------------------------------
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

function Get-RegValue ($path, $name) {
    (Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue).$name
}

function Format-GB ($bytes) { '{0:N1} GB' -f ($bytes / 1GB) }

function Close-Outlook {
    # Returns $true if Outlook is no longer running
    $ol = Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue
    if (-not $ol) { return $true }
    $ol | ForEach-Object { $_.CloseMainWindow() | Out-Null }
    $ol | Wait-Process -Timeout $CloseWait -ErrorAction SilentlyContinue
    if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
        Write-Warn "Outlook didn't close within $CloseWait seconds. Close it manually; changes apply next launch."
        return $false
    }
    Write-Ok "Outlook closed."
    return $true
}

function Start-Outlook {
    Start-Process outlook.exe -ErrorAction SilentlyContinue
    Write-Ok "Outlook started."
}

# ---- Tool 1: Mailbox size limit ------------------------------
function Invoke-MailboxSize {
    Write-Section "Local Mailbox Size Limit"

    $targets = @($RegPath)
    if ($UseWow) { $targets += $RegPathWow }

    $current = Get-RegValue $RegPath $ValueName
    if ($null -eq $current -and $UseWow) { $current = Get-RegValue $RegPathWow $ValueName }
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

    $mode = $null
    $gb   = 0
    while (-not $mode) {
        $in = Read-Host "Limit in GB ($MinGB-$MaxGB), R to remove, or Enter to go back"
        if ([string]::IsNullOrWhiteSpace($in)) { Write-Info "No changes made."; return }
        $in = $in.Trim()
        if ($in -match '^[Rr]$') {
            $mode = 'remove'
        } elseif ([int]::TryParse($in, [ref]$gb) -and $gb -ge $MinGB -and $gb -le $MaxGB) {
            $mode = 'set'
        } else {
            Write-Warn "Enter a whole number from $MinGB to $MaxGB."
        }
    }

    $mb = $gb * 1024
    if ($mode -eq 'set' -and $current -eq $mb) { Write-Ok "Limit is already $gb GB. Nothing to change."; return }
    if ($mode -eq 'remove' -and $null -eq $current) { Write-Ok "No registry limit is set. Nothing to remove."; return }

    $reopen = $false
    if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
        Write-Warn "Outlook is running and should be closed while the limit changes."
        $a = Read-Host "Close Outlook now? [Y/n]"
        if ($a -notmatch '^[Nn]') {
            $reopen = Close-Outlook
        } else {
            Write-Warn "Leaving Outlook open. The change applies next time Outlook starts."
        }
    }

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
            if ($null -ne (Get-RegValue $t $ValueName)) {
                Remove-ItemProperty -Path $t -Name $ValueName -ErrorAction SilentlyContinue
                Write-Ok "Removed $ValueName from $t"
            }
        }
        Write-Info "The GWSMO tray menu's 'Set mailbox size limit' option is available again."
    }

    if ($reopen) {
        $a = Read-Host "Reopen Outlook? [Y/n]"
        if ($a -notmatch '^[Nn]') { Start-Outlook }
    }
}

# ---- Tool 2: Roaming signatures ------------------------------
function Invoke-RoamingSignatures {
    Write-Section "Disable Roaming Signatures"

    $versions = Get-ChildItem 'HKCU:\Software\Microsoft\Office' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^\d+\.\d+$' } |
        Select-Object -ExpandProperty PSChildName
    if (-not $versions) { Write-Err "No Office versions found in this user's registry."; return }
    Write-Info "Office version(s): $($versions -join ', ')"

    $changed = $false
    foreach ($v in $versions) {
        # Policy values take precedence; warn only if one actually enables roaming
        $policyPath  = "HKCU:\SOFTWARE\Policies\Microsoft\Office\$v\Outlook\Setup"
        $policyValue = Get-RegValue $policyPath 'DisableRoamingSignatures'
        if ($null -ne $policyValue) {
            if ($policyValue -eq 1) {
                Write-Info "Office ${v}: policy already disables roaming signatures."
            } else {
                Write-Warn "Office ${v}: a GPO/Intune policy enables roaming signatures ($policyPath)."
                Write-Warn "Policy overrides this fix. Change it in GPO/Intune."
            }
        }

        $path = "HKCU:\Software\Microsoft\Office\$v\Outlook\Setup"
        foreach ($name in $SigValueNames) {
            if ((Get-RegValue $path $name) -eq 1) {
                Write-Ok "Office ${v}: $name already set."
                continue
            }
            try {
                if (-not (Test-Path $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }
                New-ItemProperty -Path $path -Name $name -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
                Write-Ok "Office ${v}: set $name = 1"
                $changed = $true
            } catch {
                Write-Err "Office ${v}: failed to set $name in $path"
            }
        }
    }

    if (-not $changed) { Write-Ok "Nothing to change."; return }

    if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
        $a = Read-Host "Restart Outlook now to apply? [Y/n]"
        if ($a -notmatch '^[Nn]') {
            if (Close-Outlook) { Start-Outlook }
        } else {
            Write-Warn "Changes apply next time Outlook starts."
        }
    } else {
        Write-Info "Outlook isn't running. Changes apply next launch."
    }
}

# ---- Preflight -----------------------------------------------
Write-Section "GWSMO Tools v$ScriptVersion"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($id.IsSystem) {
    Write-Err "Running as SYSTEM. Run this as the user whose Outlook you're changing."
    return
}
Write-Info "User: $($id.Name)"

$olExe = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\OUTLOOK.EXE' -ErrorAction SilentlyContinue).'(default)'
if ($olExe -and (Test-Path ($olExe.Trim('"')))) { Write-Info "Outlook: installed" } else { Write-Warn "Outlook: not found" }

$gwsmoInstalled = (Test-Path 'HKCU:\Software\Google\Google Apps Sync') -or
                  (Test-Path "${env:ProgramFiles(x86)}\Google\Google Apps Sync") -or
                  (Test-Path "$env:ProgramFiles\Google\Google Apps Sync")
if ($gwsmoInstalled) { Write-Info "GWSMO: installed" } else { Write-Warn "GWSMO: not found" }

$bitness = Get-OutlookBitness
$UseWow = ($bitness -eq 'x86') -and [Environment]::Is64BitOperatingSystem

# ---- Menu ----------------------------------------------------
while ($true) {
    Write-Host ""
    Write-Host "1) Set local mailbox size limit" -ForegroundColor White
    Write-Host "2) Disable Outlook roaming signatures" -ForegroundColor White
    Write-Host "Q) Quit" -ForegroundColor White
    Write-Host ('-' * 60) -ForegroundColor DarkCyan
    $choice = Read-Host "Select"
    switch -Regex ($choice) {
        '^1$'     { Invoke-MailboxSize }
        '^2$'     { Invoke-RoamingSignatures }
        '^[Qq]?$' { Write-Ok "Done."; return }
        default   { Write-Warn "Choose 1, 2 or Q." }
    }
}

}
