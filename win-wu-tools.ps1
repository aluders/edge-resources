# ============================================================
# wu-tools.ps1
# ============================================================
# Windows Update toolkit. Run with no arguments for a menu:
#
#   1) Reset Windows Update - then asks whether to run the
#      disk cleanup stage, and whether to include DISM
#   2) Hide an update by KB
#   3) Unhide an update by KB
#
# RESET
#   Phase 1 stops the services that hold the update cache
#   files, empties those caches, then restarts only the
#   services that were stopped:
#     usosvc, wuauserv -> SoftwareDistribution
#     bits             -> BITS queue (Downloader folder)
#     cryptsvc         -> catroot2
#     dosvc            -> Delivery Optimization (cleared in
#                         phase 2, needs dosvc running)
#   Phase 2 (asked y/n from the menu) reclaims disk space
#   with services back up:
#   Delivery Optimization cache, Windows + per-user temp
#   folders, crash dumps, WER report queues, and optionally a
#   DISM component store cleanup.
#
#   Refuses to run while an update is waiting on a reboot -
#   clearing SoftwareDistribution then can break or roll back
#   the pending install. Temp files modified in the last 24
#   hours are left alone; junctions/symlinks are never
#   followed. Clearing SoftwareDistribution also empties the
#   update history list in Settings - normal for any reset.
#
# HIDE / UNHIDE
#   Searches the Windows Update Agent for a KB and sets
#   IsHidden on matching updates. Uses the machine's
#   configured update source (WU or WSUS). Hide only finds
#   updates that are offered and not installed; if a KB isn't
#   found, check for updates once and rerun.
#
#   The hide is written to the WUA catalog - that is what
#   suppresses the update. Settings keeps its own failed-
#   update cards; Retry / Retry all on that page is what
#   redraws them. Nothing in this script replaces that click.
#
# USAGE:
#   irm wu.vcc.net | iex                  menu
#   .\wu-tools.ps1                        menu
#   .\wu-tools.ps1 -Action Reset          reset + cleanup, no prompts
#   .\wu-tools.ps1 -Action Reset -ComponentCleanup
#   .\wu-tools.ps1 -Action Reset -TempAgeHours 0
#   .\wu-tools.ps1 -Action Hide -KB 5129195
#   .\wu-tools.ps1 -Action Unhide -KB KB5129195
#
#   Must be run elevated.
#
#   Switches through remote exec use the scriptblock form:
#     & ([scriptblock]::Create((irm wu.vcc.net))) -Action Hide -KB 5129195
#
# CHANGELOG (newest first):
#   v1.6 - Renamed wu-toolkit.ps1 -> wu-tools.ps1; banner reads
#          "WU Tools".
#   v1.5 - Section headers match netscan: DarkCyan bars, Cyan title
#          (magenta was hard to read).
#   v1.4 - Section titles magenta instead of green, so they don't
#          share a color with [+] success lines.
#   v1.3 - Section titles are green instead of white.
#   v1.2 - Menu simplified to Reset / Hide / Unhide. Disk cleanup is
#          now a stage of Reset: after the services restart it asks
#          [Y/n] to clean, then [y/N] for DISM. -Action Reset still
#          runs cleanup without prompting (DISM with
#          -ComponentCleanup). Cleanup moved to Invoke-DiskCleanup.
#   v1.1 - Fixed "attribute cannot be added because variable Action
#          ... would no longer be valid" under irm | iex. Dropped
#          [ValidateSet] on -Action; the value is checked in MAIN.
#   v1.0 - Merged Reset-WindowsUpdate.ps1 v2.1 and
#          Hide-WindowsUpdateKB.ps1 v2.0 into one toolkit with
#          a start menu and -Action for non-interactive runs.
#          Hide/unhide changes from Hide-WindowsUpdateKB v2.0:
#          searches with explicit criteria (not-installed +
#          visible for hide, hidden for unhide) instead of all
#          software updates, so unhide reliably finds hidden
#          ones and the search skips installed updates. KB match
#          is on KBArticleIDs or an exact "KBnnnnnnn" in the
#          title, not a bare digit match. Dropped -ResetCache
#          (menu option 1 is the reset now), the pre-hide
#          service stop / Settings kill, and the post-hide
#          usoclient nudges - none of them affect IsHidden, and
#          the script already said they don't redraw Settings.
#          House-style status output throughout.
# ============================================================
[CmdletBinding()]
param(
    # No [ValidateSet] - under irm | iex the param block runs as plain
    # variable declarations, and the empty default fails the set.
    # Checked in MAIN instead.
    [string]$Action,              # Reset | Hide | Unhide - skips the menu
    [string]$KB,                  # for Hide/Unhide; prompted if omitted
    [switch]$ComponentCleanup,    # Reset: also run DISM StartComponentCleanup
    [int]$TempAgeHours = 24       # Reset: leave temp files newer than this (0 = all)
)

# ============================================================
# CONFIG
# ============================================================
$ScriptVersion   = "1.6"
$ClearCrashDumps = $true          # MEMORY.DMP, Minidump, LiveKernelReports, WER queues

# Stop order. usosvc first - it can trigger wuauserv back up.
# Restart runs in reverse, so cryptsvc comes back first.
$Services = @("usosvc", "wuauserv", "bits", "dosvc", "cryptsvc")

$CacheFolders = @(
    "$env:SystemRoot\SoftwareDistribution",
    "$env:SystemRoot\System32\catroot2",
    "$env:ALLUSERSPROFILE\Microsoft\Network\Downloader"
)

$ErrorActionPreference = "Stop"

# Under irm | iex there's no script file, and exit would close
# the caller's console. Return instead so the message stays up.
$RunFromFile = [bool]$MyInvocation.MyCommand.Path

# ============================================================
# HELPERS
# ============================================================
function Write-Status {
    param([string]$Message, [string]$Type = "Info")
    switch ($Type) {
        "Success" { Write-Host "[+] $Message" -ForegroundColor Green }
        "Info"    { Write-Host "[*] $Message" -ForegroundColor Cyan }
        "Warn"    { Write-Host "[!] $Message" -ForegroundColor Yellow }
        "Error"   { Write-Host "[x] $Message" -ForegroundColor Red }
    }
}

function Write-Section {
    param([string]$Label)
    $bar = "=" * 60
    Write-Host ""
    # Same pairing as netscan: DarkCyan rules, Cyan title.
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-RebootPending {
    $keys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending"
    )
    foreach ($key in $keys) {
        if (Test-Path -LiteralPath $key) { return $true }
    }
    return $false
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N1} MB" -f ($Bytes / 1MB) }
    return "{0:N0} KB" -f ($Bytes / 1KB)
}

function Get-FreeBytes {
    return (New-Object System.IO.DriveInfo($env:SystemDrive)).AvailableFreeSpace
}

# "KB5129195", "kb 5129195", "5129195" -> "5129195". $null if invalid.
function ConvertTo-KBNumber {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $n = $Raw.Trim() -replace '(?i)^kb', '' -replace '[^\d]', ''
    if ($n -notmatch '^\d{5,}$') { return $null }
    return $n
}

# Reset phase 1: empty a WU cache folder. Its service is
# stopped, so a plain recursive delete is safe and fast.
# Retries because usosvc/scheduled tasks can briefly re-grab
# a handle.
function Clear-CacheFolder {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Status "Not present: $Path (nothing to clear)" "Success"
        return
    }

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if ($attempt -gt 1) {
            Write-Status "Retry $attempt/3 after short wait..." "Info"
            Start-Sleep -Seconds 2
        }

        Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }

        $left = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) {
            Write-Status "Cleared $Path" "Success"
            return
        }
    }

    Write-Status "Could not fully clear $Path - $($left.Count) item(s) still locked." "Error"
    $script:cacheOk = $false
}

# Reset phase 2: walks a folder and deletes files last written
# before $Cutoff, then emptied subfolders created before
# $Cutoff. Reparse points are skipped, never followed - user
# temp folders can contain junctions. Tallies $script:freed /
# $script:skipped.
function Remove-ItemsUnder {
    param([string]$Dir, [datetime]$Cutoff)

    foreach ($item in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            continue
        }

        if ($item.PSIsContainer) {
            Remove-ItemsUnder -Dir $item.FullName -Cutoff $Cutoff
            $hasChildren = Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if (-not $hasChildren -and $item.CreationTime -lt $Cutoff) {
                Remove-Item -LiteralPath $item.FullName -Force -ErrorAction SilentlyContinue
            }
        }
        elseif ($item.LastWriteTime -lt $Cutoff) {
            try {
                Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                $script:freed += $item.Length
            }
            catch {
                $script:skipped++
            }
        }
    }
}

# Reset phase 2: best-effort clear of a folder; in-use files
# are left alone.
function Clear-Folder {
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$AgeHours = 0,
        [switch]$RemoveFolder
    )

    if (-not (Test-Path -LiteralPath $Path)) { return }

    $cutoff = if ($AgeHours -gt 0) { (Get-Date).AddHours(-$AgeHours) } else { [datetime]::MaxValue }
    $script:freed   = 0
    $script:skipped = 0

    Remove-ItemsUnder -Dir $Path -Cutoff $cutoff

    if ($RemoveFolder) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }

    $note = if ($script:skipped -gt 0) { " ($($script:skipped) in use, left alone)" } else { "" }
    Write-Status "Cleared $Path - $(Format-Size $script:freed)$note" "Success"
}

# ============================================================
# ACTION: DISK CLEANUP (stage of reset, runs with services up)
# ============================================================
function Invoke-DiskCleanup {
    param([switch]$ComponentCleanup)

    Write-Section "Disk Cleanup"

    # Delivery Optimization cache - the cmdlet talks to dosvc, so
    # this runs after restart rather than against a fixed path.
    if (Get-Command -Name Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
        try {
            Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null
            Write-Status "Cleared Delivery Optimization cache" "Success"
        }
        catch {
            Write-Status "Could not clear Delivery Optimization cache: $($_.Exception.Message)" "Warn"
        }
    }

    # Leftover .bak copies from Reset-WindowsUpdate v1.0/v1.1 runs.
    Clear-Folder -Path "$env:SystemRoot\SoftwareDistribution.bak" -RemoveFolder
    Clear-Folder -Path "$env:SystemRoot\System32\catroot2.bak" -RemoveFolder

    # Temp folders
    if ($TempAgeHours -gt 0) {
        Write-Status "Temp: leaving files modified in the last $TempAgeHours hour(s)" "Info"
    }

    $tempPaths = @("$env:SystemRoot\Temp")
    $tempPaths += @(Get-CimInstance -ClassName Win32_UserProfile -ErrorAction SilentlyContinue |
        Where-Object { -not $_.Special -and $_.LocalPath } |
        ForEach-Object { Join-Path $_.LocalPath "AppData\Local\Temp" })

    foreach ($path in $tempPaths) {
        Clear-Folder -Path $path -AgeHours $TempAgeHours
    }

    # Crash dumps + error reports
    if ($ClearCrashDumps) {
        $dumpFile = "$env:SystemRoot\MEMORY.DMP"
        if (Test-Path -LiteralPath $dumpFile) {
            $len = (Get-Item -LiteralPath $dumpFile -Force).Length
            Remove-Item -LiteralPath $dumpFile -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $dumpFile) {
                Write-Status "Could not delete $dumpFile" "Warn"
            }
            else {
                Write-Status "Deleted $dumpFile - $(Format-Size $len)" "Success"
            }
        }

        $dumpFolders = @(
            "$env:SystemRoot\Minidump",
            "$env:SystemRoot\LiveKernelReports",
            "$env:ProgramData\Microsoft\Windows\WER\ReportArchive",
            "$env:ProgramData\Microsoft\Windows\WER\ReportQueue",
            "$env:ProgramData\Microsoft\Windows\WER\Temp"
        )
        foreach ($path in $dumpFolders) {
            Clear-Folder -Path $path
        }
    }

    # Component store (optional)
    if ($ComponentCleanup) {
        # Removes superseded WinSxS components. Installed updates stay
        # uninstallable (no /ResetBase).
        Write-Status "Running DISM StartComponentCleanup - can take 5-20 minutes..." "Info"
        & dism.exe /Online /Cleanup-Image /StartComponentCleanup | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Status "Component store cleanup complete" "Success"
        }
        else {
            Write-Status "DISM exited with code $LASTEXITCODE" "Warn"
        }
    }
}

# ============================================================
# ACTION: RESET
# ============================================================
function Invoke-Reset {
    param(
        [switch]$Prompt,              # menu run: ask before disk cleanup
        [switch]$ComponentCleanup     # -Action run: include DISM
    )

    Write-Section "Reset: Pre-flight"

    if (Test-RebootPending) {
        Write-Status "An update is waiting on a reboot." "Error"
        Write-Status "Clearing the cache now can break that install. Reboot, then rerun." "Warn"
        return
    }
    Write-Status "No reboot pending." "Success"

    $freeBefore     = Get-FreeBytes
    $script:cacheOk = $true
    Write-Status "$env:SystemDrive free space: $(Format-Size $freeBefore)" "Info"

    # ---------- Phase 1: stop services ----------
    Write-Section "Stopping Services"

    $stopped = @()
    foreach ($name in $Services) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) {
            Write-Status "Not present: $name (skipping)" "Warn"
            continue
        }

        if ($svc.Status -ne "Running") {
            Write-Status "$name not running" "Success"
            continue
        }

        Write-Status "Stopping $name..." "Info"
        try {
            Stop-Service -Name $name -Force -WarningAction SilentlyContinue -ErrorAction Stop
            $stopped += $name
            Write-Status "$name stopped" "Success"
        }
        catch {
            Write-Status "Failed to stop $name : $($_.Exception.Message)" "Warn"
        }
    }

    # ---------- Phase 1: clear caches ----------
    Write-Section "Clearing Update Caches"

    foreach ($path in $CacheFolders) {
        Clear-CacheFolder -Path $path
    }

    # ---------- Phase 1: restart services ----------
    Write-Section "Restarting Services"

    $startFailed = 0
    if ($stopped.Count -eq 0) {
        Write-Status "Nothing was stopped - nothing to restart" "Success"
    }

    for ($i = $stopped.Count - 1; $i -ge 0; $i--) {
        $name = $stopped[$i]
        $svc  = Get-Service -Name $name

        # Trigger-start services can come back on their own.
        if ($svc.Status -eq "Running") {
            Write-Status "$name already running" "Success"
            continue
        }

        Write-Status "Starting $name..." "Info"
        try {
            # BITS in particular is slow to report Running. Start-Service
            # writes a "Waiting for service ... to start..." warning for
            # that delay - it's not a failure. Swallow the warning and
            # judge by whether the cmdlet actually threw.
            Start-Service -Name $name -WarningAction SilentlyContinue -ErrorAction Stop
            Write-Status "$name started" "Success"
        }
        catch {
            Write-Status "Could not start $name : $($_.Exception.Message)" "Error"
            $startFailed++
        }
    }

    # ---------- Phase 2: disk cleanup ----------
    # Menu run asks; -Action Reset always cleans (DISM only with
    # -ComponentCleanup) so unattended runs never wait on input.
    $doCleanup = $true
    $doDism    = [bool]$ComponentCleanup
    if ($Prompt) {
        Write-Host ""
        $answer    = Read-Host "Clear temp folders, crash dumps and the Delivery Optimization cache? [Y/n]"
        $doCleanup = (-not $answer) -or ($answer -match '^(y|yes)$')
        if ($doCleanup) {
            $answer = Read-Host "Also run DISM component store cleanup (5-20 min)? [y/N]"
            $doDism = $answer -match '^(y|yes)$'
        }
    }

    if ($doCleanup) {
        Invoke-DiskCleanup -ComponentCleanup:$doDism
    }

    # ---------- Summary ----------
    Write-Section "Reset: Summary"

    if ($script:cacheOk -and $startFailed -eq 0) {
        Write-Status "Windows Update reset complete." "Success"
    }
    elseif ($script:cacheOk) {
        Write-Status "Caches cleared, but $startFailed service(s) failed to start." "Warn"
    }
    else {
        Write-Status "One or more update caches could not be cleared. Reboot and rerun." "Error"
    }

    $freeAfter = Get-FreeBytes
    $gained    = $freeAfter - $freeBefore
    $gainText  = if ($gained -gt 0) { " (+$(Format-Size $gained))" } else { "" }
    Write-Status "$env:SystemDrive free space: $(Format-Size $freeBefore) -> $(Format-Size $freeAfter)$gainText" "Info"
    Write-Status "Next: Settings > Windows Update > Check for updates" "Info"
}

# ============================================================
# ACTION: HIDE / UNHIDE
# ============================================================
function Invoke-KBVisibility {
    param(
        [string]$KB,
        [switch]$Unhide
    )

    $verb = if ($Unhide) { "Unhide" } else { "Hide" }
    Write-Section "$verb Update"

    if (-not $KB) {
        $KB = Read-Host "KB number to $($verb.ToLower()) (e.g. 5129195 or KB5129195)"
    }

    $kbId = ConvertTo-KBNumber $KB
    if (-not $kbId) {
        Write-Status "Invalid KB. Use digits, optionally prefixed with KB. Example: 5129195" "Error"
        return
    }

    # Hide: offered, not-installed, visible updates.
    # Unhide: anything currently hidden.
    $criteria = if ($Unhide) {
        "Type='Software' and IsHidden=1"
    }
    else {
        "Type='Software' and IsInstalled=0 and IsHidden=0"
    }

    Write-Status "Searching Windows Update for KB$kbId (can take a minute)..." "Info"
    try {
        $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $result   = $searcher.Search($criteria)
    }
    catch {
        Write-Status "Windows Update search failed: $($_.Exception.Message)" "Error"
        return
    }

    $matched = @(foreach ($u in $result.Updates) {
        if (@($u.KBArticleIDs) -contains $kbId -or $u.Title -match "KB$kbId\b") { $u }
    })

    if ($matched.Count -eq 0) {
        if ($Unhide) {
            Write-Status "No hidden update matching KB$kbId." "Warn"
        }
        else {
            Write-Status "No offered update matching KB$kbId." "Warn"
            Write-Status "It may already be hidden or installed, or WU hasn't seen it yet." "Info"
            Write-Status "Check for updates once, then rerun." "Info"
        }
        return
    }

    Write-Status "Found $($matched.Count) matching update(s):" "Success"
    foreach ($u in $matched) {
        Write-Host "    - $($u.Title)" -ForegroundColor Gray
    }

    $confirm = Read-Host "$verb these update(s)? [Y/n]"
    if ($confirm -and $confirm -notmatch '^(y|yes)$') {
        Write-Status "Cancelled." "Warn"
        return
    }

    foreach ($u in $matched) {
        try {
            $u.IsHidden = -not $Unhide
            $state = if ($u.IsHidden) { "Hidden" } else { "Visible" }
            Write-Status "${state}: $($u.Title)" "Success"
        }
        catch {
            Write-Status "Could not change $($u.Title): $($_.Exception.Message)" "Error"
        }
    }

    if (-not $Unhide) {
        Write-Status "If Settings still shows a failed-update card, click Retry / Retry all there." "Info"
    }
}

# ============================================================
# MAIN
# ============================================================
Write-Section "WU Tools v$ScriptVersion"

if (-not (Test-Admin)) {
    Write-Status "This script must be run as Administrator." "Error"
    Write-Status "Right-click PowerShell -> Run as administrator, then retry." "Warn"
    Write-Status "Remote: start an elevated session before irm wu.vcc.net | iex" "Warn"
    if ($RunFromFile) { exit 1 } else { return }
}

if ($Action) {
    if ($Action -notin @("Reset", "Hide", "Unhide")) {
        Write-Status "Unknown -Action '$Action'. Use Reset, Hide or Unhide." "Error"
        if ($RunFromFile) { exit 1 } else { return }
    }

    switch ($Action) {
        "Reset"  { Invoke-Reset -ComponentCleanup:$ComponentCleanup }
        "Hide"   { Invoke-KBVisibility -KB $KB }
        "Unhide" { Invoke-KBVisibility -KB $KB -Unhide }
    }
    Write-Status "Done." "Success"
    if ($RunFromFile) { exit 0 } else { return }
}

$quit = $false
while (-not $quit) {
    Write-Host ""
    Write-Host "  1) Reset Windows Update" -ForegroundColor White
    Write-Host "  2) Hide an update (KB)" -ForegroundColor White
    Write-Host "  3) Unhide an update (KB)" -ForegroundColor White
    Write-Host "  Q) Quit" -ForegroundColor White
    Write-Host ""

    $choice = "$(Read-Host 'Select')".Trim().ToUpper()
    switch ($choice) {
        "1"     { Invoke-Reset -Prompt }
        "2"     { Invoke-KBVisibility }
        "3"     { Invoke-KBVisibility -Unhide }
        "Q"     { $quit = $true }
        default { Write-Status "Pick 1-3 or Q." "Warn" }
    }
}

Write-Status "Done." "Success"
