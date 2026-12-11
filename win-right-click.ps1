# =====================================================================
# Classic Right-Click Toggle
# Per-user switch between the Windows 11 compact context menu and the
# previous (classic) Explorer menu.
#
# Writes or removes an empty-default InprocServer32 under each of:
#   HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}
#   HKCU\Software\Classes\CLSID\{51668040-5e31-4023-bbe3-149163bd80f1}
# the same as:
#   reg add "HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" /f /ve
#   reg add "HKCU\Software\Classes\CLSID\{51668040-5e31-4023-bbe3-149163bd80f1}\InprocServer32" /f /ve
#
# Empty InprocServer32 makes Explorer fail to load the compact-menu COM
# object and fall back to the classic Win32 menu. The first key covers
# the original Windows 11 menu; the second covers the redesigned menu
# from the Oct/Nov 2026 updates (KB5127936 / KB5132061), where the first
# key alone stopped working. The second key is a community workaround,
# not documented by Microsoft, and may stop working with later updates.
# No admin required. Explorer is restarted so the change takes effect.
#
# Run:
#   irm https://right-click.vcc.net | iex
# =====================================================================
#
# CHANGELOG (newest first)
#   1.1  - Also toggles {51668040-5e31-4023-bbe3-149163bd80f1} for the redesigned Win11 context menu (KB5132061+); state is ON if either key is present
#   1.0  - Split out of the Edge Tools installer; single-key toggle
#
$ScriptVersion = "1.1"
$clsids = @(
    '{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'   # original Win11 compact menu
    '{51668040-5e31-4023-bbe3-149163bd80f1}'   # redesigned menu (Nov 2026+)
)
$keys = $clsids | ForEach-Object { "HKCU:\Software\Classes\CLSID\$_" }

function Write-Status {
    param(
        [string]$Message,
        [ValidateSet('+','*','!','x')][string]$Type = '*'
    )
    $color = switch ($Type) { '+' {'Green'} '*' {'Cyan'} '!' {'Yellow'} 'x' {'Red'} }
    Write-Host "[$Type] $Message" -ForegroundColor $color
}

function Restart-Explorer {
    Write-Status "Restarting Explorer (taskbar / desktop will flicker)..." '!'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath "$env:WINDIR\explorer.exe"
    }
}

Write-Status "Classic Right-Click Toggle v$ScriptVersion" '*'

# ON if either key is present, so a machine left with only the old key
# (from v1.0) toggles cleanly back to the Windows 11 menu.
$isOn = @($keys | Where-Object { Test-Path "$_\InprocServer32" }).Count -gt 0

if ($isOn) {
    Write-Status "Classic menu is ON - restoring the Windows 11 menu." '*'
    foreach ($key in $keys) {
        if (Test-Path $key) { Remove-Item -LiteralPath $key -Recurse -Force }
    }
    Write-Status "Windows 11 menu restored." '+'
}
else {
    Write-Status "Classic menu is OFF - enabling the previous layout." '*'
    foreach ($key in $keys) {
        $inproc = "$key\InprocServer32"
        New-Item -Path $inproc -Force | Out-Null
        Set-Item -Path $inproc -Value ''
    }
    Write-Status "Classic right-click menu enabled (this user only)." '+'
}

Restart-Explorer
Write-Status "Done." '+'
