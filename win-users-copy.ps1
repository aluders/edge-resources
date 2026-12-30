# ==============================================================
# users-copy.ps1 - Copy user folders between drives with VSS
# Edge Integrated - Edge Tools
#
# Usage:
#   irm users.vcc.net | iex
#
# Notes:
#   Copies the user folders you pick (Desktop, Documents,
#   Downloads, Pictures, Videos, Music) for every user under
#   <Source>:\Users to <Destination>:\Users using VSSCopy.exe
#   (VSS-aware, handles open/locked files). Or copies the entire
#   Users folder in one pass.
#
#   Requires Administrator privileges (VSS shadow copies need
#   elevation). .NET Framework 3.5 and VSSCopy are installed if
#   missing.
#
#   Logs go to <Destination>:\VSSCopyLogs\<timestamp>\ on the
#   destination drive.
#
# Changelog:
#   2.7 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages, white menu options. No
#         change to what it copies
#   2.6 - Added "Complete (entire Users folder)" menu option:
#         copies all of <Source>:\Users to <Destination>:\Users in
#         a single pass.
#   2.5 - Banner renamed to "COPY USER FOLDERS" to match the
#         script name.
#   2.4 - Logs now written to
#         <Destination>:\VSSCopyLogs\<timestamp>\ instead of C:\
#         (keeps them with the copied data).
#   2.3 - Interactive folder picker: numbered menu, accepts a list
#         like "1,2,4" or the "All" option. Replaces the hardcoded
#         folder list.
#   2.2 - Dependency check now prints Installed/Not installed
#         status for .NET 3.5 and VSSCopy up front, not just when
#         installing.
#   2.1 - Fixed scheduled task running at throttled priority vs
#         console (WU/FOD downloads were bandwidth-throttled); set
#         Priority 4.
#   2.0 - Fixed a too-short (120s) poll timeout that could kill a
#         slow but still-working NetFx3 install; extended to
#         10min, task is left alone (not unregistered) if still
#         running when hit.
#   1.9 - Found the real root cause of the NetFx3 stall:
#         -WindowStyle Hidden. CBS's UI handler needs an actual
#         window/message pump to complete; hidden windows stalled,
#         visible ones worked.
#   1.8 - (Partial/incorrect fix, superseded by v1.9) Pointed the
#         scheduled task at the console user instead of SYSTEM.
#   1.7 - (Superseded by v1.9) First scheduled-task workaround
#         attempt for NetFx3, run as SYSTEM.
#   1.6 - (Dead end) Tried a standalone .NET 3.5 installer;
#         confirmed to be a thin WU wrapper with no bundled
#         payload.
#   1.4 - NetFx3 enable resilience: checks/starts
#         TrustedInstaller, falls back from the cmdlet to dism.exe
#         directly.
#   1.3 - Corrected the .NET prerequisite: VSSCopy needs .NET 3.5
#         (a Windows Optional Feature), not 4.8 as v1.2 assumed.
#   1.2 - (Superseded by v1.3) First prerequisite auto-install
#         attempt.
#   1.1 - Live rolling progress + per-folder logs to
#         C:\VSSCopyLogs\<timestamp>\, instead of dumping full
#         output only on failure.
#   1.0 - Initial release: prompts for source/destination drives,
#         copies Documents/Desktop/Pictures per user via VSSCopy
#         -s -v, admin + VSSCopy.exe checks, confirm-before-run,
#         success/skip/fail summary.
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion       = "2.7"
$VssCopyExe          = "C:\Program Files\VSSCopy\VSSCopy.exe"
$VssCopySetupUrl     = "https://files.edgeintegrated.net/SetupVSSCopy.exe"
$FolderMenu          = @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music')   # menu order; "All" is added as the last number
$LogFolderName       = "VSSCopyLogs"   # created at the root of the destination drive
# --------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'   # speeds up Invoke-WebRequest significantly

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

function Write-Rule { Write-Host ('-' * 60) -ForegroundColor DarkCyan }

function Exit-WithPause($code = 0) {
    Write-Rule
    Read-Host "Press Enter to exit"
    return
}

# ---- .NET Framework 3.5 --------------------------------------
function Test-NetFx3 {
    try {
        $feature = Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -ErrorAction Stop
        return ($feature.State -eq 'Enabled')
    } catch {
        # If the cmdlet itself fails (e.g. not a client SKU), fall back to registry check
        try {
            $key = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5' -Name Install -ErrorAction Stop
            return ($key.Install -eq 1)
        } catch {
            return $false
        }
    }
}

function Get-ConsoleLoggedInUser {
    # Whoever owns explorer.exe is a reliable signal for who's actually
    # logged into the interactive console/RDP session, as opposed to
    # whoever is connected via SSH.
    try {
        return (Get-Process -IncludeUserName -Name explorer -ErrorAction Stop |
            Select-Object -First 1 -ExpandProperty UserName)
    } catch {
        return $null
    }
}

function Install-NetFx3 {
    Write-Status 'info' ".NET Framework 3.5 not enabled. Attempting via console-user scheduled task..."

    $consoleUser = Get-ConsoleLoggedInUser
    if (-not $consoleUser) {
        Write-Status 'fail' "Could not determine the logged-in console user (no explorer.exe process found)."
        Write-Host "    Someone needs to be logged into the console/RDP session for this to work." -ForegroundColor Gray
        return $false
    }
    Write-Status 'info' "Running as console user: $consoleUser"

    $taskLogPath = Join-Path $env:TEMP "netfx3-task.log"
    $taskScriptPath = Join-Path $env:TEMP "enable-netfx3-task.ps1"
    $taskName = "CopyUserFolders_EnableNetFx3_$([guid]::NewGuid().ToString('N').Substring(0,8))"

    if (Test-Path $taskLogPath) { Remove-Item $taskLogPath -Force -ErrorAction SilentlyContinue }

    # Task script writes clear bookends so we can tell "never ran" apart
    # from "ran but produced no output".
    @"
'=== Task started: ' + (Get-Date) | Out-File -FilePath '$taskLogPath' -Encoding utf8
try {
    `$result = Enable-WindowsOptionalFeature -Online -FeatureName NetFx3 -All -NoRestart -ErrorAction Stop
    "RestartNeeded=`$(`$result.RestartNeeded)" | Out-File -FilePath '$taskLogPath' -Append -Encoding utf8
    "SUCCESS" | Out-File -FilePath '$taskLogPath' -Append -Encoding utf8
} catch {
    "ERROR: `$(`$_.Exception.Message)" | Out-File -FilePath '$taskLogPath' -Append -Encoding utf8
    "FAILED" | Out-File -FilePath '$taskLogPath' -Append -Encoding utf8
}
'=== Task finished: ' + (Get-Date) | Out-File -FilePath '$taskLogPath' -Append -Encoding utf8
"@ | Set-Content -Path $taskScriptPath -Encoding ASCII

    try {
        $action = New-ScheduledTaskAction -Execute "powershell.exe" `
            -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$taskScriptPath`""
        # Key fix: no -WindowStyle Hidden. CBS's UI handler appears to
        # need an actual window/message pump to complete the FOD install
        # -- confirmed via side-by-side test where Hidden stalled silently
        # and a visible window succeeded immediately. A window will
        # briefly flash on the console screen; that's expected.
        $principal = New-ScheduledTaskPrincipal -UserId $consoleUser -LogonType Interactive -RunLevel Highest
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(5)

        # Task Scheduler defaults to Priority 7 (Below Normal), which can
        # cause WU/FOD downloads specifically to run bandwidth-throttled
        # compared to the same command typed interactively. Priority 4
        # matches Normal/interactive priority. Idle/battery restrictions
        # disabled so nothing unrelated pauses a long-running install.
        $settings = New-ScheduledTaskSettingsSet `
            -Priority 4 `
            -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Hours 1)

        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Trigger $trigger -Settings $settings -Force -ErrorAction Stop | Out-Null
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
    } catch {
        Write-Status 'fail' "Failed to create/start scheduled task: $($_.Exception.Message)"
        return $false
    }

    # Poll instead of a fixed sleep. NetFx3's FOD download/install can
    # genuinely take several minutes depending on payload size and
    # connection speed -- give it real room, and show progress so it's
    # clear this is still working rather than hung.
    $maxWaitSeconds = 600
    $elapsed = 0
    $taskState = $null
    while ($elapsed -lt $maxWaitSeconds) {
        Start-Sleep -Seconds 3
        $elapsed += 3
        try {
            $taskState = (Get-ScheduledTask -TaskName $taskName -ErrorAction Stop).State
        } catch {
            break
        }
        if ($taskState -ne 'Running') { break }
        if ($elapsed % 15 -eq 0) {
            Write-Status 'info' "Still installing... (${elapsed}s elapsed)"
        }
    }
    Start-Sleep -Seconds 2   # let any final file writes flush

    if ($taskState -eq 'Running') {
        # Do NOT unregister a task that's still genuinely running --
        # doing so can forcibly kill a slow-but-working install partway
        # through, turning it into a real failure instead of just a slow
        # success. Leave it alone and let the person check back.
        Write-Status 'warn' "Still running after ${maxWaitSeconds}s. Leaving the task in place rather than killing it."
        Write-Host "    Task name: $taskName" -ForegroundColor Gray
        Write-Host "    Check status with: Get-ScheduledTask -TaskName '$taskName' | Select State" -ForegroundColor Gray
        Write-Host "    Then check: Get-WindowsOptionalFeature -Online -FeatureName NetFx3" -ForegroundColor Gray
        Write-Host "    Once it finishes, re-run this script -- it'll skip straight past this step if enabled." -ForegroundColor Gray
        return $false
    }

    $logContent = Get-Content $taskLogPath -ErrorAction SilentlyContinue

    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item $taskScriptPath -Force -ErrorAction SilentlyContinue

    if ($logContent) {
        Write-Status 'info' "Task log:"
        $logContent | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }
    } else {
        Write-Status 'fail' "Task produced no log output (last task state: $taskState) -- it may not have run."
    }

    # Trust the actual feature state over task output, since task logging
    # has been unreliable in testing on this hardware.
    try {
        $feature = Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -ErrorAction Stop
    } catch {
        Write-Status 'fail' "Could not verify feature state: $($_.Exception.Message)"
        return $false
    }

    if ($feature.State -eq 'Enabled') {
        Write-Status 'ok' ".NET Framework 3.5 confirmed enabled."
        $rebootPending = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        if ($rebootPending) {
            Write-Status 'fail' "Windows reports a reboot is pending -- VSSCopy may still fail until you reboot."
        }
        return $true
    } else {
        Write-Status 'fail' ".NET Framework 3.5 still not enabled (state: $($feature.State))."
        return $false
    }
}

# ---- VSSCopy -------------------------------------------------
function Install-VSSCopy {
    Write-Status 'info' "VSSCopy.exe not found. Downloading installer..."
    $installerPath = Join-Path $env:TEMP "SetupVSSCopy.exe"
    try {
        Invoke-WebRequest -Uri $VssCopySetupUrl -OutFile $installerPath -UseBasicParsing
    } catch {
        Write-Status 'fail' "Failed to download VSSCopy installer: $($_.Exception.Message)"
        return $false
    }

    Write-Status 'info' "Installing VSSCopy (silent)..."
    $proc = Start-Process -FilePath $installerPath -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait -PassThru
    Remove-Item $installerPath -Force -ErrorAction SilentlyContinue

    if ($proc.ExitCode -eq 0) {
        Write-Status 'ok' "VSSCopy installed successfully."
        return $true
    } else {
        Write-Status 'fail' "VSSCopy install failed (exit code $($proc.ExitCode))."
        return $false
    }
}

# ---- Main ----------------------------------------------------
$Host.UI.RawUI.WindowTitle = "Copy User Folders v$ScriptVersion"

Write-Section "Copy User Folders v$ScriptVersion"

# Admin check (VSS shadow copies require elevation)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Status 'fail' "This script must be run as Administrator (VSS requires elevation)."
    Exit-WithPause 1
    return
}

# Dependency check
Write-Status 'info' "Checking dependencies..."
if (Test-NetFx3) {
    Write-Status 'ok' ".NET Framework 3.5: Installed"
} else {
    Write-Status 'warn' ".NET Framework 3.5: Not installed -- installing now"
    if (-not (Install-NetFx3)) {
        Exit-WithPause 1
        return
    }
    Write-Status 'ok' ".NET Framework 3.5: Installed"
}

if (Test-Path $VssCopyExe) {
    Write-Status 'ok' "VSSCopy: Installed"
} else {
    Write-Status 'warn' "VSSCopy: Not installed -- installing now"
    if (-not (Install-VSSCopy)) {
        Exit-WithPause 1
        return
    }
    if (-not (Test-Path $VssCopyExe)) {
        Write-Status 'fail' "VSSCopy install reported success but $VssCopyExe still not found."
        Exit-WithPause 1
        return
    }
    Write-Status 'ok' "VSSCopy: Installed"
}

Write-Rule

# Prompt for source/destination drive letters
$srcDrive = Read-Host "Enter source drive letter (e.g. D)"
$srcDrive = $srcDrive.Trim().TrimEnd(':').ToUpper()

$dstDrive = Read-Host "Enter destination drive letter (e.g. E)"
$dstDrive = $dstDrive.Trim().TrimEnd(':').ToUpper()

if ($srcDrive -notmatch '^[A-Z]$' -or $dstDrive -notmatch '^[A-Z]$') {
    Write-Status 'fail' "Invalid drive letter entered."
    Exit-WithPause 1
    return
}

if ($srcDrive -eq $dstDrive) {
    Write-Status 'fail' "Source and destination drives cannot be the same."
    Exit-WithPause 1
    return
}

$SourceUsersPath = "${srcDrive}:\Users"
$DestUsersPath   = "${dstDrive}:\Users"

if (-not (Test-Path $SourceUsersPath)) {
    Write-Status 'fail' "Source path not found: $SourceUsersPath"
    Exit-WithPause 1
    return
}

if (-not (Test-Path "${dstDrive}:\")) {
    Write-Status 'fail' "Destination drive not found: ${dstDrive}:\"
    Exit-WithPause 1
    return
}

# Enumerate users
$users = Get-ChildItem -Path $SourceUsersPath -Directory -ErrorAction SilentlyContinue
if (-not $users) {
    Write-Status 'fail' "No user directories found under $SourceUsersPath"
    Exit-WithPause 1
    return
}

# Folder picker
$allNumber      = $FolderMenu.Count + 1
$completeNumber = $FolderMenu.Count + 2
$CompleteMode   = $false
$FoldersToCopy  = @()
while ($FoldersToCopy.Count -eq 0) {
    Write-Host ""
    Write-Status 'info' "Folders to copy:"
    for ($i = 0; $i -lt $FolderMenu.Count; $i++) {
        Write-Host ("{0}) {1}" -f ($i + 1), $FolderMenu[$i]) -ForegroundColor White
    }
    Write-Host ("{0}) All of the above" -f $allNumber) -ForegroundColor White
    Write-Host ("{0}) Complete (entire Users folder)" -f $completeNumber) -ForegroundColor White
    Write-Rule
    $pick = Read-Host "Enter numbers (e.g. 1,2,4)"
    $nums = @($pick -split '[,\s]+' | Where-Object { $_ -ne '' })
    $valid = ($nums.Count -gt 0) -and -not ($nums | Where-Object { $_ -notmatch '^\d+$' -or [int]$_ -lt 1 -or [int]$_ -gt $completeNumber })
    if (-not $valid) {
        Write-Status 'fail' "Invalid selection. Use numbers 1-$completeNumber separated by commas."
        continue
    }
    if ($nums -contains "$completeNumber") {
        # Complete covers everything, so it overrides any other numbers entered
        $CompleteMode  = $true
        $FoldersToCopy = @('Complete')
    } elseif ($nums -contains "$allNumber") {
        $FoldersToCopy = @($FolderMenu)
    } else {
        $idx = $nums | ForEach-Object { [int]$_ } | Sort-Object -Unique
        $FoldersToCopy = @($idx | ForEach-Object { $FolderMenu[$_ - 1] })
    }
}

Write-Rule
Write-Status 'info' "Source:      $SourceUsersPath"
Write-Status 'info' "Destination: $DestUsersPath"
if ($CompleteMode) {
    Write-Status 'info' "Folders:     Complete (entire Users folder)"
} else {
    Write-Status 'info' "Folders:     $($FoldersToCopy -join ', ')"
}
Write-Status 'info' "Users found: $($users.Count)"
Write-Rule

$confirm = Read-Host "Proceed with copy? [y/N]"
if ($confirm -ne 'y') {
    Write-Status 'info' "Cancelled."
    return
}

# Prep log directory (on the destination drive)
$LogDir = "${dstDrive}:\$LogFolderName\$(Get-Date -Format 'yyyy-MM-dd_HHmmss')"
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
Write-Status 'info' "Full logs will be written to: $LogDir"

# Copy loop
$successCount = 0
$skipCount    = 0
$failCount    = 0

# Complete mode is a single pass over the whole Users folder, not one pass per user
$workItems = $users
if ($CompleteMode) {
    $workItems = @([pscustomobject]@{ Name = 'Users'; FullName = $SourceUsersPath })
}

foreach ($user in $workItems) {
    $userName = $user.Name
    Write-Rule
    if ($CompleteMode) {
        Write-Status 'info' "Entire Users folder"
    } else {
        Write-Status 'info' "User: $userName"
    }

    foreach ($folder in $FoldersToCopy) {
        if ($CompleteMode) {
            # Whole Users folder: <Source>:\Users -> <Destination>:\Users
            $srcPath = $SourceUsersPath
            $dstPath = $DestUsersPath
        } else {
            $srcPath = Join-Path $user.FullName $folder
            $dstPath = Join-Path (Join-Path $DestUsersPath $userName) $folder
        }

        if (-not (Test-Path $srcPath)) {
            Write-Status 'info' "Skipping $folder (not found on source)."
            $skipCount++
            continue
        }

        $dstParent = Split-Path $dstPath -Parent
        if (-not (Test-Path $dstParent)) {
            New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
        }

        Write-Status 'info' "Copying $folder..."

        $logFile = Join-Path $LogDir "$userName-$folder.log"
        $vssArgs = @('-s', '-v', $srcPath, $dstPath)
        $lineCount = 0
        $errorCount = 0

        & $VssCopyExe @vssArgs 2>&1 | ForEach-Object {
            $line = $_.ToString()
            Add-Content -Path $logFile -Value $line
            $lineCount++

            if ($line -match 'error|fatal|cannot find|access is denied') {
                $errorCount++
                Write-Host ""
                Write-Status 'fail' "$line"
            }
            elseif ($line -match '^Copying:\s+(.+?)\s+->') {
                $fileName = Split-Path $matches[1] -Leaf
                if ($fileName.Length -gt 55) { $fileName = $fileName.Substring(0, 52) + "..." }
                $status = "    ($lineCount) $fileName"
                Write-Host "`r$($status.PadRight(90))" -ForegroundColor DarkGray -NoNewline
            }
        }
        $exitCode = $LASTEXITCODE
        Write-Host ""

        if ($exitCode -eq 0) {
            Write-Status 'ok' "$folder copied successfully. ($lineCount lines)"
            $successCount++
        } else {
            Write-Status 'fail' "$folder failed (exit code $exitCode, $errorCount error line(s))."
            Write-Host "    Full log: $logFile" -ForegroundColor Gray
            $failCount++
        }
    }
}

Write-Rule
if ($failCount) { Write-Status 'warn' "Done. Success: $successCount  Skipped: $skipCount  Failed: $failCount" }
else            { Write-Status 'ok' "Done. Success: $successCount  Skipped: $skipCount  Failed: $failCount" }
Exit-WithPause

}
