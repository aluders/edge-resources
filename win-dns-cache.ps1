# ==============================================================
# dns-cache.ps1 - Windows, Chrome and Edge DNS cache cleaner
# Edge Integrated - Edge Tools
#
# Usage:
#   irm dns.vcc.net | iex
#
# Notes:
#   Clears the Windows system DNS cache and the internal DNS
#   caches for Chrome and Edge, across all browser profiles.
#   Browsers are closed automatically if running before cache
#   files are removed.
#
#   Clearing each profile's Network folder also removes cookies, so
#   users are signed out of websites.
#
#   Run as Administrator (required for Clear-DnsClientCache).
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[x] messages. No change to what it clears
#   1.1 - Added multi-profile support for Chrome and Edge.
#         Introduced Clear-BrowserDnsCache helper function.
#         Profiles matched by "Default" or "Profile N" naming.
#         Per-profile success/failure reporting
#   1.0 - Initial release. Clear Windows DNS cache via
#         Clear-DnsClientCache, detect and close Chrome and Edge
#         if running, clear DNS Network cache for Default profile
#         only
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.2'
$Browsers = @(
    @{ Name = 'Chrome'; Process = 'chrome'; Data = "$env:LOCALAPPDATA\Google\Chrome\User Data" }
    @{ Name = 'Edge';   Process = 'msedge'; Data = "$env:LOCALAPPDATA\Microsoft\Edge\User Data" }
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

function Write-Detail {
    param([string]$Message)
    Write-Host "    $Message" -ForegroundColor Gray
}

# ---- Browser cache -------------------------------------------
# Clears the Network folder in every profile of one browser
function Clear-BrowserDnsCache {
    param([string]$BrowserName, [string]$UserDataPath)
    if (-not (Test-Path $UserDataPath)) {
        Write-Status 'info' "$BrowserName user data path not found, skipping."
        return
    }

    # Profile folders are named "Default" or "Profile 1", "Profile 2", etc.
    $profiles = Get-ChildItem -Path $UserDataPath -Directory | Where-Object {
        $_.Name -eq 'Default' -or $_.Name -match '^Profile \d+$'
    }
    if (-not $profiles) {
        Write-Status 'info' "No $BrowserName profiles found, skipping."
        return
    }

    foreach ($p in $profiles) {
        $networkPath = Join-Path $p.FullName 'Network'
        if (Test-Path $networkPath) {
            try {
                Remove-Item "$networkPath\*" -Recurse -Force -ErrorAction Stop
                Write-Status 'ok' "$BrowserName ($($p.Name)): DNS cache cleared."
            } catch {
                Write-Status 'fail' "$BrowserName ($($p.Name)): Failed to clear DNS cache."
                Write-Detail "$_"
            }
        } else {
            Write-Status 'info' "$BrowserName ($($p.Name)): No Network cache folder found, skipping."
        }
    }
}

# ---- Main ----------------------------------------------------
Write-Section "DNS Cache Cleaner v$ScriptVersion"

Write-Status 'info' 'Clearing Windows DNS cache...'
try {
    Clear-DnsClientCache
    Write-Status 'ok' 'Windows DNS cache cleared.'
} catch {
    Write-Status 'fail' 'Failed to clear Windows DNS cache.'
    Write-Detail "$_"
}

foreach ($b in $Browsers) {
    Write-Host ''
    if (Get-Process $b.Process -ErrorAction SilentlyContinue) {
        Write-Status 'info' "Closing $($b.Name)..."
        Stop-Process -Name $b.Process -Force
        Start-Sleep -Seconds 1
        Write-Status 'ok' "$($b.Name) closed."
    } else {
        Write-Status 'info' "$($b.Name) is not running."
    }
    Clear-BrowserDnsCache $b.Name $b.Data
}

Write-Host ''
Write-Status 'ok' 'Done.'

}
