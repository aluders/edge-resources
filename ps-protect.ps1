# ==============================================================
# protect.ps1 - UniFi Protect camera firmware
# Edge Integrated - Edge Tools
#
# Usage:
#   irm protect.vcc.net | iex
#   & ([scriptblock]::Create((irm protect.vcc.net))) -Links
#   & ([scriptblock]::Create((irm protect.vcc.net))) -Platform sav530q -Count 5
#
# Parameters (all optional, no parameters shows the menu):
#   -List        List the camera platforms and their latest version
#   -Links       Show links and checksums: the latest for every
#                platform, or every version with -Platform
#   -Platform    Camera platform, e.g. sav530q. Downloads its firmware
#                unless -Links is given too
#   -Count       How many recent versions to download (default 30)
#   -Output      Folder to save under (default: current folder)
#
# Notes:
#   Runs on Windows, macOS and Linux (Windows PowerShell 5.1 or
#   PowerShell 7+). No admin, jq or python needed.
#
#   Files are saved as <output>/protect/<platform>/<version>/<file>.
#   Every file is checked against Ubiquiti's SHA-256. Ones that are
#   already there and match are skipped, so it's safe to re-run.
#
#   Link output is plain text, so it can be redirected or piped.
#   Run as a file, the exit code is 0 on success and 1 on failure.
#
# Changelog:
#   1.1 - Bars and menus keep their colors on Mac and Linux terminals
#         whose theme remaps DarkCyan or White
#   1.0 - Initial version. Merges protectdownloads.py, protectlinks.py
#         and protectlinks.sh. Downloads go to a .part file until they
#         verify, so an interrupted one never looks finished. Results
#         are checked against the platform asked for, since the API can
#         return other cameras' firmware for the old scripts' query
# ==============================================================
param(
    [switch]$List,
    [switch]$Links,
    [string]$Platform,
    [int]$Count = 30,
    [string]$Output
)

# Under irm | iex there's no script file, and exit would close the window
$RunFromFile = [bool]$MyInvocation.MyCommand.Path
$Outcome     = @{ Ok = $true }

& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion   = '1.1'
$DefaultPlatform = 'sav530q'
$TimeoutSec      = 15
$ApiUrl          = 'https://fw-update.ui.com/api'
$ApiFilter       = 'filter=eq~~product~~uvc&filter=eq~~channel~~release'
# Ubiquiti can answer 403 to anything that doesn't look like a browser
$UserAgent       = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'

# The API doesn't name the cameras, so these are kept by hand
$KnownPlatforms = @{
    sav530q = 'G5 Series (All), G4 Instant'
    s5l     = 'G4 Series (Bullet/Dome/Pro/PTZ/Doorbell)'
    s2l     = 'G3 Series (Flex/Bullet/Dome/Pro/Micro)'
    s3l     = 'G3 Instant Only'
    cv22    = 'AI Series (Bullet, Pro, DSLR)'
    cv2     = 'AI 360 Only'
    mav     = 'AI Theta, AI Theta Pro'
    a5s     = 'Legacy G2 (Stick, Dome)'
    m2m     = 'Legacy G2 (Micro)'
    p6l     = 'G4 Instant (Alternative Platform)'
}
# --------------------------------------------------------------

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'     # The progress bar makes PS 5.1 downloads crawl
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---- Output --------------------------------------------------
# Terminal themes on Mac and Linux can remap DarkCyan and White, so
# those get fixed 256-color codes there. Windows uses them as is.
function Write-Color {
    param([string]$Text, [string]$Color)
    $code = @{ DarkCyan = 32; White = 255 }[$Color]
    if ($code -and $env:OS -ne 'Windows_NT') {
        $esc = [char]27
        Write-Host "$esc[38;5;${code}m$Text$esc[0m"
    } else {
        Write-Host $Text -ForegroundColor $Color
    }
}

function Write-Status {
    param([string]$Type, [string]$Message)
    switch ($Type) {
        'ok'   { Write-Host "[+] $Message" -ForegroundColor Green }
        'info' { Write-Host "[*] $Message" -ForegroundColor Cyan }
        'warn' { Write-Host "[!] $Message" -ForegroundColor Yellow }
        'fail' { Write-Host "[x] $Message" -ForegroundColor Red; $Outcome.Ok = $false }
    }
}

function Write-Section {
    param([string]$Label)
    $bar = '=' * 60
    Write-Host ''
    Write-Color $bar DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Color $bar DarkCyan
}

function Read-Default {
    param([string]$Prompt, [string]$Default)
    $v = "$(Read-Host "$Prompt [$Default]")".Trim()
    if ($v) { return $v }
    return $Default
}

function Format-Size {
    param($Bytes)
    if (-not $Bytes) { return 'size unknown' }
    return '{0:N1} MB' -f ($Bytes / 1MB)
}

# ---- API -----------------------------------------------------
# Latest version for every platform, or every version (oldest first)
# for one. Returns nothing, after saying why, if there are none.
function Get-Firmware {
    param([string]$Name)
    if ($Name -and $Name -notmatch '^[\w-]+$') { Write-Status 'fail' "Not a valid platform name: $Name"; return }
    $Name = $Name.ToLower()
    # Platform goes first: the API has been seen to apply only the first
    # filter. Newest first, so the limit can't cut off current versions.
    $uri = if ($Name) { "$ApiUrl/firmware?filter=eq~~platform~~$Name&$ApiFilter&sort=-version&limit=999" }
           else       { "$ApiUrl/firmware-latest?$ApiFilter&sort=platform" }
    try {
        $r = Invoke-RestMethod -Uri $uri -UserAgent $UserAgent -TimeoutSec $TimeoutSec
    } catch {
        Write-Status 'fail' "Could not reach the Ubiquiti firmware API: $($_.Exception.Message)"
        return
    }
    # Check the results here too, so another camera's firmware can't slip in
    $items = @($r._embedded.firmware | Where-Object {
        $_ -and $_.product -eq 'uvc' -and $_.channel -eq 'release' -and (-not $Name -or $_.platform -eq $Name)
    })
    if ($items.Count -eq 0) {
        if ($Name) { Write-Status 'fail' "No firmware found for '$Name'. Check the spelling against the platform list." }
        else       { Write-Status 'fail' 'The API returned no firmware.' }
        return
    }
    # Ubiquiti lists some builds twice; same version and checksum is one build
    $seen  = @{}
    $items = @($items | Where-Object {
        $key = "$($_.platform)|$($_.version)|$($_.sha256_checksum)"
        if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $true }
    })
    if ($Name) { $items | Sort-Object { [int]$_.version_major }, { [int]$_.version_minor }, { [int]$_.version_patch } }
    else       { $items | Sort-Object platform }
}

# ---- List platforms ------------------------------------------
function Show-Platforms {
    $items = @(Get-Firmware)
    if ($items.Count -eq 0) { return }
    Write-Section "Platforms ($($items.Count))"
    Write-Host ('{0,-12} {1,-12} {2}' -f 'PLATFORM', 'LATEST', 'CAMERAS') -ForegroundColor Gray
    foreach ($fw in $items) {
        $desc = if ($KnownPlatforms.ContainsKey($fw.platform)) { $KnownPlatforms[$fw.platform] } else { '-' }
        Write-Color ('{0,-12} {1,-12} {2}' -f $fw.platform, $fw.version, $desc) White
    }
}

# ---- Links ---------------------------------------------------
function Show-Links {
    param([string]$Name)
    $items = @(Get-Firmware $Name)
    if ($items.Count -eq 0) { return }
    Write-Host ''
    foreach ($fw in $items) {
        # PS 7 turns this into a date, PS 5.1 leaves it as text
        $updated = if ($fw.updated -is [datetime]) { $fw.updated.ToString('yyyy-MM-dd') } else { "$($fw.updated)" -replace 'T.*$', '' }
        "platform: $($fw.platform)"
        "version:  $($fw.version)"
        "updated:  $updated"
        "link:     $($fw._links.data.href)"
        "sha256:   $($fw.sha256_checksum)"
        '-' * 60
    }
    Write-Status 'ok' "$($items.Count) version(s) listed"
}

# ---- Download ------------------------------------------------
# Returns 'done', 'skipped' or 'failed'
function Save-Firmware {
    param($Firmware, [string]$Folder)
    $url  = $Firmware._links.data.href
    $want = "$($Firmware.sha256_checksum)"
    if (-not $url) { Write-Status 'fail' "$($Firmware.version): no download link"; return 'failed' }

    $file = Join-Path $Folder (([Uri]$url).Segments[-1] -replace '[\\/:*?"<>|]', '_')
    $part = "$file.part"

    if (Test-Path -LiteralPath $file) {
        if (-not $want) { Write-Status 'info' "$($Firmware.version): already there (no checksum to compare)"; return 'skipped' }
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -eq $want) {
            Write-Status 'ok' "$($Firmware.version): already there and verified"
            return 'skipped'
        }
        Write-Status 'warn' "$($Firmware.version): existing file fails its checksum, downloading again"
    }

    try {
        Write-Status 'info' "$($Firmware.version): downloading ($(Format-Size $Firmware.file_size))..."
        New-Item -ItemType Directory -Path $Folder -Force | Out-Null
        Invoke-WebRequest -Uri $url -OutFile $part -UserAgent $UserAgent -UseBasicParsing
        if ($want) {
            $got = (Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash
            if ($got -ne $want) { throw "checksum mismatch, file discarded (expected $want, got $($got.ToLower()))" }
        }
        Move-Item -LiteralPath $part -Destination $file -Force
        if ($want) { Write-Status 'ok'   "$($Firmware.version): downloaded and verified" }
        else       { Write-Status 'warn' "$($Firmware.version): downloaded, no checksum to verify" }
        return 'done'
    } catch {
        Write-Status 'fail' "$($Firmware.version): $($_.Exception.Message)"
        return 'failed'
    } finally {
        # Also runs on Ctrl+C
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-Download {
    param([string]$Name, [int]$Versions, [string]$Base)
    if ($Versions -lt 1) { Write-Status 'fail' 'The number of versions must be 1 or more.'; return }
    if (-not $Base) { $Base = '.' }
    # Full path, because .NET doesn't follow PowerShell's current folder. Handles ~ too.
    $Base = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Base)

    $all = @(Get-Firmware $Name)
    if ($all.Count -eq 0) { return }
    $picked = @($all | Select-Object -Last $Versions)
    $root   = Join-Path (Join-Path $Base 'protect') $picked[0].platform
    $total  = ($picked | Measure-Object -Property file_size -Sum).Sum

    Write-Section "Download $($picked[0].platform)"
    Write-Status 'info' "Latest $($picked.Count) of $($all.Count) version(s), $(Format-Size $total) in all"
    Write-Status 'info' "Saving to $root"
    Write-Host ''

    $tally = @{ done = 0; skipped = 0; failed = 0 }
    foreach ($fw in $picked) {
        $folder = Join-Path $root ("$($fw.version)" -replace '[\\/:*?"<>|]', '_')
        $tally[(Save-Firmware $fw $folder)]++
    }

    Write-Host ''
    $line = "Downloaded $($tally.done), already had $($tally.skipped), failed $($tally.failed)"
    if ($tally.failed) { Write-Status 'fail' $line } else { Write-Status 'ok' $line }
}

# ---- Main ----------------------------------------------------
Write-Section "UniFi Protect Firmware v$ScriptVersion"

# Parameters given: do that one job and finish
if ($List)     { Show-Platforms; return }
if ($Links)    { Show-Links $Platform; return }
if ($Platform) { Invoke-Download $Platform $Count $Output; return }

while ($true) {
    Write-Host ''
    Write-Color '1) List camera platforms' White
    Write-Color '2) Show links: latest for every platform' White
    Write-Color '3) Show links: every version for one platform' White
    Write-Color '4) Download firmware for one platform' White
    Write-Color 'Q) Quit' White
    Write-Color ('-' * 60) DarkCyan
    switch ("$(Read-Host 'Select')".Trim().ToUpper()) {
        '1' { Show-Platforms }
        '2' { Show-Links }
        '3' { Show-Links (Read-Default 'Platform' $DefaultPlatform) }
        '4' {
            Show-Platforms
            Write-Host ''
            $name = Read-Default 'Platform' $DefaultPlatform
            do { $n = Read-Default 'Number of versions' "$Count" } until ($n -match '^[1-9]\d{0,3}$')
            $here = if ($Output) { $Output } else { (Get-Location).ProviderPath }
            Invoke-Download $name ([int]$n) (Read-Default 'Save under' $here).Trim('"').Trim("'")
        }
        'Q'     { return }
        default { Write-Status 'warn' 'Choose 1, 2, 3, 4 or Q.' }
    }
}

}

if ($RunFromFile) { exit $(if ($Outcome.Ok) { 0 } else { 1 }) }
