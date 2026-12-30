# ==============================================================
# office-key.ps1 - Office product key manager
# Edge Integrated - Edge Tools
#
# Usage:
#   irm office.vcc.net | iex
#
# Notes:
#   Displays the current Office product key status and optionally
#   removes existing keys and installs a new one. Safe to run on a
#   properly activated machine: no changes are made unless
#   explicitly confirmed at each step.
#
#   Requires:
#
#     - Run as Administrator (required for ospp.vbs)
#     - MSI-based Office install (Click-to-Run installs lack
#       ospp.vbs)
#
# Changelog:
#   1.3 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[x] messages, [y/N] prompts. No change to
#         what it does
#   1.2 - Restructured flow to be safe on activated machines.
#         Status display is now always the first step (read-only).
#         Key changes gated behind explicit "Do you want to
#         change?" prompt. Added LICENSE STATUS line to status
#         output. Added .ToUpper() on key input to handle
#         lowercase entries
#   1.1 - Replaced exit with return throughout to prevent closing
#         the caller's PowerShell session when run via irm | iex.
#         Removed unnecessary pause prompts on error paths
#   1.0 - Initial release. Auto-detect Office installation path
#         (Office15/16, x64/x86), display current license status
#         via ospp.vbs /dstatus, remove existing keys via /unpkey,
#         install new key via /inpkey with format validation,
#         optional online activation via /act
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.3'
$OfficePaths = @(
    'C:\Program Files\Microsoft Office\Office16'
    'C:\Program Files (x86)\Microsoft Office\Office16'
    'C:\Program Files\Microsoft Office\Office15'
    'C:\Program Files (x86)\Microsoft Office\Office15'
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

function Write-Rule { Write-Host ('-' * 60) -ForegroundColor DarkCyan }

# ---- Main ----------------------------------------------------
Write-Section "Office Product Key Manager v$ScriptVersion"

$officeDir = $null
foreach ($path in $OfficePaths) {
    if (Test-Path "$path\ospp.vbs") {
        $officeDir = $path
        break
    }
}
if (-not $officeDir) {
    Write-Status 'fail' 'Could not find ospp.vbs. Is Office installed?'
    return
}
Write-Status 'info' "Found Office at: $officeDir"

# Current license and key (read-only)
$statusOutput  = cscript //nologo "$officeDir\ospp.vbs" /dstatus 2>&1
$lastFive      = $statusOutput | Select-String 'Last 5'
$licenseStatus = $statusOutput | Select-String 'LICENSE STATUS'

Write-Status 'info' 'Current license status:'
if ($lastFive) { $lastFive | ForEach-Object { Write-Detail "$_" } }
else           { Write-Detail '(No installed product keys found)' }
if ($licenseStatus) { $licenseStatus | ForEach-Object { Write-Detail "$_" } }

Write-Rule
$change = Read-Host 'Do you want to change the product key? [y/N]'
if ($change -ne 'y') {
    Write-Status 'info' 'No changes made.'
    return
}

# Remove existing keys
$remove = Read-Host 'Remove existing product key(s) first? [y/N]'
if ($remove -eq 'y') {
    if ($lastFive) {
        foreach ($line in $lastFive) {
            if ($line -match ':\s*([A-Z0-9]{5})\s*$') {
                $tail = $matches[1]
                Write-Status 'info' "Removing key ending in: $tail"
                $result = cscript //nologo "$officeDir\ospp.vbs" /unpkey:$tail 2>&1
                if ($result -match 'successful') {
                    Write-Status 'ok' "Key $tail removed successfully."
                } else {
                    Write-Status 'fail' "Failed to remove key $tail."
                    Write-Detail "$result"
                }
            }
        }
    } else {
        Write-Status 'info' 'No keys found to remove.'
    }
}

# Install the new key
Write-Rule
$newKey = Read-Host 'Enter new Office product key (XXXXX-XXXXX-XXXXX-XXXXX-XXXXX)'
$newKey = $newKey.Trim().ToUpper()
if ($newKey -notmatch '^[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}$') {
    Write-Status 'fail' 'Key format invalid. Expected 25-character key with dashes.'
    return
}

Write-Status 'info' 'Installing key...'
$installResult = cscript //nologo "$officeDir\ospp.vbs" /inpkey:$newKey 2>&1
if ($installResult -match 'successful') {
    Write-Status 'ok' 'Key installed successfully.'
} else {
    Write-Status 'fail' 'Key installation failed:'
    Write-Detail "$installResult"
    return
}

# Online activation
Write-Rule
$activate = Read-Host 'Attempt online activation now? [y/N]'
if ($activate -eq 'y') {
    Write-Status 'info' 'Activating...'
    $actResult = cscript //nologo "$officeDir\ospp.vbs" /act 2>&1
    if ($actResult -match 'successful') {
        Write-Status 'ok' 'Activation successful!'
    } else {
        Write-Status 'fail' 'Activation failed. You may need to activate manually.'
        Write-Detail "$actResult"
    }
}

Write-Host ''
Write-Status 'ok' 'Done.'

}
