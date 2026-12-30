# ==============================================================
# qb-reset.ps1 - QuickBooks entitlement data reset
# Edge Integrated - Edge Tools
#
# Usage:
#   irm qb-reset.vcc.net | iex
#
# Notes:
#   Deletes EntitlementDataStore.ecml, which forces QuickBooks to
#   re-register on next launch. Use this when QB prompts for
#   activation unexpectedly, throws entitlement errors, or gets
#   stuck in a licensing loop after a repair/reinstall.
#
#   The file is searched across V5, V6, and V8 of the Intuit
#   Entitlement Client folder. QB recreates it automatically on
#   next launch.
#
#   Requires Administrator privileges.
#
# Changelog:
#   1.1 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages. No change to what it
#         does
#   1.0 - Initial release
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.1'
$BasePath      = 'C:\ProgramData\Intuit\Entitlement Client'
$Folders       = @('V8', 'V6', 'V5')      # Checked in this order; the first match is used
$FileName      = 'EntitlementDataStore.ecml'
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
function Write-Status {
    param([string]$Type, [string]$Message)
    switch ($Type) {
        'ok'   { Write-Host "[+] $Message" -ForegroundColor Green }
        'info' { Write-Host "[*] $Message" -ForegroundColor Cyan }
        'warn' { Write-Host "[!] $Message" -ForegroundColor Yellow }
        'fail' { Write-Host "[x] $Message" -ForegroundColor Red }
    }
}

function Write-Section {
    param([string]$Label)
    $bar = '=' * 60
    Write-Host ''
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

function Write-Detail {
    param([string]$Message)
    Write-Host "    $Message" -ForegroundColor Gray
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- Main ----------------------------------------------------
Write-Section "QuickBooks Entitlement Reset v$ScriptVersion"
if (-not (Test-IsAdmin)) {
    Write-Status 'fail' 'Administrator rights are needed. Launch PowerShell as Administrator and try again.'
    return
}

Write-Status 'info' "Searching for $FileName..."
$targetFile = $null
foreach ($ver in $Folders) {
    $candidate = Join-Path $BasePath "$ver\$FileName"
    if (Test-Path $candidate) {
        $targetFile = $candidate
        break
    }
}
if (-not $targetFile) {
    Write-Status 'warn' "$FileName was not found in V5, V6, or V8. No action taken."
    Write-Detail 'QuickBooks may not be installed, or the file was already removed.'
    return
}
Write-Status 'ok' "Found $targetFile"

try {
    Remove-Item -Path $targetFile -Force -ErrorAction Stop
} catch {
    Write-Status 'fail' "Could not delete it: $($_.Exception.Message)"
    return
}
Write-Status 'ok' 'Entitlement data cleared. Relaunch QuickBooks to re-register.'

}
