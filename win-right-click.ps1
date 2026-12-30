# ==============================================================
# right-click.ps1 - Classic right-click menu toggle
# Edge Integrated - Edge Tools
#
# Usage:
#   irm right-click.vcc.net | iex
#
# Notes:
#   Per-user switch between the Windows 11 compact context menu
#   and the previous (classic) Explorer menu. Each run flips it.
#   No admin required. Explorer is restarted so the change takes
#   effect.
#
#   Writes or removes an empty-default InprocServer32 under each
#   of:
#
#     HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}
#     HKCU\Software\Classes\CLSID\{51668040-5e31-4023-bbe3-149163bd80f1}
#
#   The same as:
#
#     reg add "HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" /f /ve
#     reg add "HKCU\Software\Classes\CLSID\{51668040-5e31-4023-bbe3-149163bd80f1}\InprocServer32" /f /ve
#
#   Empty InprocServer32 makes Explorer fail to load the
#   compact-menu COM object and fall back to the classic Win32
#   menu. The first key covers the original Windows 11 menu; the
#   second covers the redesigned menu from the Oct/Nov 2026
#   updates (KB5127936 / KB5132061), where the first key alone
#   stopped working. The second key is a community workaround, not
#   documented by Microsoft, and may stop working with later
#   updates.
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title. No change to what it does
#   1.1 - Also toggles {51668040-5e31-4023-bbe3-149163bd80f1} for
#         the redesigned Win11 context menu (KB5132061+); state is
#         ON if either key is present
#   1.0 - Split out of the Edge Tools installer; single-key toggle
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.2'
$ClsIds = @(
    '{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'   # original Win11 compact menu
    '{51668040-5e31-4023-bbe3-149163bd80f1}'   # redesigned menu (Nov 2026+)
)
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

# ---- Explorer ------------------------------------------------
function Restart-Explorer {
    Write-Status 'warn' 'Restarting Explorer (taskbar / desktop will flicker)...'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath "$env:WINDIR\explorer.exe"
    }
}

# ---- Main ----------------------------------------------------
Write-Section "Classic Right-Click Toggle v$ScriptVersion"

$keys = $ClsIds | ForEach-Object { "HKCU:\Software\Classes\CLSID\$_" }

# ON if either key is present, so a machine left with only the old key
# (from v1.0) toggles cleanly back to the Windows 11 menu.
$isOn = @($keys | Where-Object { Test-Path "$_\InprocServer32" }).Count -gt 0

if ($isOn) {
    Write-Status 'info' 'Classic menu is ON - restoring the Windows 11 menu.'
    foreach ($key in $keys) {
        if (Test-Path $key) { Remove-Item -LiteralPath $key -Recurse -Force }
    }
    Write-Status 'ok' 'Windows 11 menu restored.'
} else {
    Write-Status 'info' 'Classic menu is OFF - enabling the previous layout.'
    foreach ($key in $keys) {
        $inproc = "$key\InprocServer32"
        New-Item -Path $inproc -Force | Out-Null
        Set-Item -Path $inproc -Value ''
    }
    Write-Status 'ok' 'Classic right-click menu enabled (this user only).'
}

Restart-Explorer
Write-Status 'ok' 'Done.'

}
