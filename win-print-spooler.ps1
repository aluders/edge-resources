# ==============================================================
# print-spooler.ps1 - Print Spooler reset
# Edge Integrated - Edge Tools
#
# Usage:
#   irm spooler.vcc.net | iex
#
# Notes:
#   Stops the Print Spooler service (and leftover spool
#   processes), clears stuck print jobs from the spool folder, and
#   restarts the service.
#
#   Requires Administrator privileges.
#
# Changelog:
#   1.3 - House style: standard header, DarkCyan bars with a Cyan
#         title, each step and its result on their own lines. No
#         change to what it does
#   1.2 - Wait for a full stop and kill leftover spool processes;
#         delete files individually so one lock does not abort the
#         rest; report counts only (no filenames)
#   1.1 - Report spool file count before delete
#   1.0 - Initial release
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.3'
$StopWaitSec   = 15         # How long to wait for the service to stop
$SpoolDir      = Join-Path $env:SystemRoot 'System32\spool\PRINTERS'
$SpoolProcs    = @('spoolsv', 'splwow64', 'PrintFilterPipelineSvc')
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

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- Main ----------------------------------------------------
Write-Section "Print Spooler Reset v$ScriptVersion"
if (-not (Test-IsAdmin)) {
    Write-Status 'fail' 'Administrator rights are needed. Launch PowerShell as Administrator and try again.'
    return
}

# Stop the Spooler and anything still holding files
Write-Status 'info' 'Stopping Print Spooler service...'
try {
    Stop-Service -Name Spooler -Force -ErrorAction Stop
    $spooler = Get-Service -Name Spooler
    $waited = 0
    while ($spooler.Status -ne 'Stopped' -and $waited -lt $StopWaitSec) {
        Start-Sleep -Seconds 1
        $spooler.Refresh()
        $waited++
    }
    if ($spooler.Status -ne 'Stopped') {
        Write-Status 'fail' "Service did not reach Stopped within $StopWaitSec seconds."
        return
    }
    Write-Status 'ok' 'Service stopped'
} catch {
    Write-Status 'fail' "Could not stop the service: $($_.Exception.Message)"
    return
}

Get-Process -Name $SpoolProcs -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Write-Status 'ok' 'Leftover spool processes cleared'

# Count and delete print jobs (no names)
$deleted = 0
$left    = 0
$jobs    = @()
if (Test-Path $SpoolDir) {
    $jobs = @(Get-ChildItem -Path $SpoolDir -Force -File -ErrorAction SilentlyContinue)
}
$jobCount = $jobs.Count

if ($jobCount -eq 0) {
    Write-Status 'ok' 'No stuck print jobs found'
} else {
    Write-Status 'info' "$jobCount spool file(s) found, deleting..."
    foreach ($f in $jobs) {
        try {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
            $deleted++
        } catch {
            # One locked file must not stop the rest
        }
    }
    $left = @(Get-ChildItem -Path $SpoolDir -Force -File -ErrorAction SilentlyContinue).Count
    Write-Status 'ok' "$deleted deleted"
    if ($left -gt 0) {
        Write-Status 'warn' "$left file(s) still present after delete (retry after a few seconds if jobs persist)."
    }
}

# Start the Spooler
Write-Status 'info' 'Starting Print Spooler service...'
try {
    Start-Service -Name Spooler -ErrorAction Stop
    Write-Status 'ok' 'Service started'
} catch {
    Write-Status 'fail' "Could not start the service: $($_.Exception.Message)"
    return
}

Write-Host ''
if ($jobCount -eq 0)  { Write-Status 'ok' 'Spooler reset. No spool files were present; service was cycled only.' }
elseif ($left -eq 0)  { Write-Status 'ok' "Spooler reset. Cleared $deleted spool file(s)." }
else                  { Write-Status 'warn' "Spooler reset. Cleared $deleted of $jobCount spool file(s); $left remain." }

}
