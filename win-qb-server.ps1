# ==============================================================
# qb-server.ps1 - QuickBooks 2024 firewall and service repair
# Edge Integrated - Edge Tools
#
# Usage:
#   irm https://scripts.vcc.net/Repair-QBFirewall.ps1 | iex
#
# Notes:
#   Requires Administrator privileges.
#
#   Developed during a troubleshooting session where QBDSM was
#   persistently reporting "Windows firewall is blocking
#   QuickBooks / Network Diagnostics: Failed" despite QB
#   functioning correctly at the network level.
#
#   Key findings:
#
#     - QB 2024 installs its DB service as 'QuickBooksDB34', not
#       'QBDBMgrN24'. The internal numbering (DB34) differs from
#       the product year (2024)
#     - QBDBMgrN.exe runs from the 8.3 short path
#       (C:\PROGRA~1\Intuit\QUICKB~1\) rather than the long path.
#       Firewall rules pointing to the long path silently don't
#       match the running process. Path must be resolved from the
#       live process, not hardcoded
#     - QB listens on port 50097 (stored in .ND files as
#       ServerPort). The standard QB port list (8019, 56728,
#       55378-55382) is incomplete without it
#     - Stale .ND files from old QB versions (QB_data_engine_20,
#       ServerMode=2, UNC paths) were present alongside current
#       ones and confused the scan
#     - QuickBooksDB34 startup type was Manual, which wouldn't
#       survive a reboot
#     - The QBDSM "Windows firewall blocking" warning is a
#       cosmetic false positive on Windows Server. QBDSM's checker
#       queries the Windows Security Center API which behaves
#       differently on Server vs Workstation. If the Section 8 TCP
#       checks pass and workstations can open company files, QB is
#       working fine
#     - ESET Server Security was present but not the cause;
#       disabling it entirely made no difference to the QBDSM
#       warning
#
# Changelog:
#   1.4 - House style: standard header, title with version,
#         DarkCyan bars, [+]/[*]/[!]/[x] messages, newest-first
#         changelog. Stops with a message when not run as
#         Administrator (the old "Requires" line had no effect)
#   1.3 - Removed ESET section. Added .ND file validation (Sec 7)
#         and live TCP connectivity health checks (Sec 8). Added
#         notes/changelog header.
#   1.2 - Process-first exe path resolution to fix 8.3 vs long
#         path mismatch. Added runtime port listener verification
#         (Sec 5). Added port 50097.
#   1.1 - Fixed service name QBDBMgrN24 -> QuickBooksDB34. Added
#         QBCFMonitorService check via reusable Ensure-QBService.
#   1.0 - Initial release. Windows Firewall exe + port rules for
#         QB 2024. Auto-apply mode. Key settings configurable at
#         top of script.
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.4'

$QB_VERSION    = "2024"
$QB_DB_SERVICE = "QuickBooksDB34"
$QB_CF_SERVICE = "QBCFMonitorService"
$QB_PORTS      = @(8019, 50097, 56728, 55378, 55379, 55380, 55381, 55382)

# QB company file folder to validate .ND files in
$QB_COMPANY_FOLDER = "G:\Root\Storage\Wholesale\2010 QUICKBOOKS"

# Fallback install paths used if the process isn't running
$QB_FALLBACK_PATHS = @(
    "$env:ProgramFiles\Intuit\QuickBooks $QB_VERSION",
    "${env:ProgramFiles(x86)}\Intuit\QuickBooks $QB_VERSION",
    "$env:ProgramFiles\Intuit\QuickBooks Enterprise Solutions $QB_VERSION",
    "${env:ProgramFiles(x86)}\Intuit\QuickBooks Enterprise Solutions $QB_VERSION"
)

$QB_CF_FALLBACK_PATHS = @(
    "$env:ProgramFiles\Common Files\Intuit\QuickBooks",
    "${env:ProgramFiles(x86)}\Common Files\Intuit\QuickBooks"
)

# Main QB executables (in QB install dir)
$QB_EXECUTABLES = @(
    "QBDBMgrN.exe",
    "QBDBMgr.exe",
    "FileManagement.exe",
    "FileMovementExe.exe",
    "AutoBackupExe.exe",
    "QBGDSPlugin.exe"
)

# CF executables (in Common Files\Intuit\QuickBooks)
$QB_CF_EXECUTABLES = @(
    "QBCFMonitorService.exe"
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

# ---- Main ----------------------------------------------------
Write-Section "QuickBooks Server Repair v$ScriptVersion"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Status 'fail' 'Administrator rights are needed. Launch PowerShell as Administrator and try again.'
    return
}

$results = @{ Checked = 0; AlreadyOK = 0; Fixed = 0; Failed = 0; Warnings = 0 }

# ---- Section 1: Executable paths -----------------------------
Write-Section "Resolving QuickBooks $QB_VERSION Executable Paths"

function Resolve-ExePaths {
    param(
        [string[]]$ExeNames,
        [string[]]$FallbackDirs,
        [string]$ProcessHint = ""
    )

    $resolved = @{}
    $runtimeDir = $null

    if ($ProcessHint) {
        $proc = Get-Process -Name $ProcessHint -ErrorAction SilentlyContinue |
                Select-Object -First 1
        if ($proc -and $proc.Path) {
            $runtimeDir = Split-Path $proc.Path -Parent
            Write-Status 'ok' "Runtime path from '$ProcessHint': $runtimeDir"
        }
    }

    foreach ($exe in $ExeNames) {
        if ($runtimeDir) {
            $candidate = Join-Path $runtimeDir $exe
            if (Test-Path -LiteralPath $candidate) {
                $resolved[$exe] = $candidate
                Write-Status 'ok' "[process] $candidate"
                continue
            }
        }

        $found = $false
        foreach ($dir in $FallbackDirs) {
            $candidate = Join-Path $dir $exe
            if (Test-Path -LiteralPath $candidate) {
                $resolved[$exe] = $candidate
                Write-Status 'ok' "[disk]    $candidate"
                $found = $true
                break
            }
        }

        if (-not $found) {
            Write-Status 'info' "$exe not found - firewall rule will be skipped"
        }
    }

    return $resolved
}

$resolvedMain = Resolve-ExePaths `
    -ExeNames $QB_EXECUTABLES `
    -FallbackDirs $QB_FALLBACK_PATHS `
    -ProcessHint "QBDBMgrN"

$resolvedCF = Resolve-ExePaths `
    -ExeNames $QB_CF_EXECUTABLES `
    -FallbackDirs $QB_CF_FALLBACK_PATHS `
    -ProcessHint "QBCFMonitorService"

$resolvedExePaths = @{}
foreach ($kvp in $resolvedMain.GetEnumerator()) { $resolvedExePaths[$kvp.Key] = $kvp.Value }
foreach ($kvp in $resolvedCF.GetEnumerator())   { $resolvedExePaths[$kvp.Key] = $kvp.Value }

$total = $QB_EXECUTABLES.Count + $QB_CF_EXECUTABLES.Count
Write-Host ""
Write-Host "Located $($resolvedExePaths.Count) of $total executables." -ForegroundColor Gray

# ---- Section 2: Firewall rules, executables ------------------
Write-Section "Checking Firewall Rules - Executables"

function Ensure-ExeFirewallRule {
    param(
        [string]$ExeName,
        [string]$ExePath,
        [string]$Direction
    )

    $ruleName = "QuickBooks $QB_VERSION - $ExeName ($Direction)"
    $results.Checked++

    $existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue

    if ($existing) {
        $currentPath = ($existing | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue).Program
        if ($currentPath -eq $ExePath) {
            Write-Status 'ok' "$ruleName"
            $results.AlreadyOK++
        } else {
            # Path mismatch (e.g. 8.3 vs long path) - update it
            try {
                Set-NetFirewallRule -DisplayName $ruleName -Program $ExePath -ErrorAction Stop
                Write-Status 'ok' "Fixed: $ruleName (path updated)"
                Write-Host "    $ExePath" -ForegroundColor Gray
                $results.Fixed++
            } catch {
                Write-Status 'fail' "$ruleName - update failed: $_"
                $results.Failed++
            }
        }
    } else {
        try {
            New-NetFirewallRule `
                -DisplayName $ruleName `
                -Direction   $Direction `
                -Action      Allow `
                -Program     $ExePath `
                -Protocol    TCP `
                -Profile     Any `
                -Enabled     True `
                -ErrorAction Stop | Out-Null
            Write-Status 'ok' "Fixed: $ruleName (created)"
            $results.Fixed++
        } catch {
            Write-Status 'fail' "$ruleName - create failed: $_"
            $results.Failed++
        }
    }
}

foreach ($kvp in $resolvedExePaths.GetEnumerator()) {
    Ensure-ExeFirewallRule -ExeName $kvp.Key -ExePath $kvp.Value -Direction "Inbound"
    Ensure-ExeFirewallRule -ExeName $kvp.Key -ExePath $kvp.Value -Direction "Outbound"
}

# ---- Section 3: Firewall rules, ports ------------------------
Write-Section "Checking Firewall Rules - TCP Ports"

function Ensure-PortFirewallRule {
    param([int]$Port, [string]$Direction)

    $ruleName = "QuickBooks $QB_VERSION - TCP $Port ($Direction)"
    $results.Checked++

    $existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue

    if ($existing) {
        Write-Status 'ok' "$ruleName"
        $results.AlreadyOK++
    } else {
        try {
            New-NetFirewallRule `
                -DisplayName $ruleName `
                -Direction   $Direction `
                -Action      Allow `
                -Protocol    TCP `
                -LocalPort   $Port `
                -Profile     Any `
                -Enabled     True `
                -ErrorAction Stop | Out-Null
            Write-Status 'ok' "Fixed: $ruleName (created)"
            $results.Fixed++
        } catch {
            Write-Status 'fail' "$ruleName - create failed: $_"
            $results.Failed++
        }
    }
}

foreach ($port in $QB_PORTS) {
    Ensure-PortFirewallRule -Port $port -Direction "Inbound"
    Ensure-PortFirewallRule -Port $port -Direction "Outbound"
}

# ---- Section 4: Services -------------------------------------
function Ensure-QBService {
    param(
        [string]$ServiceName,
        [string]$FriendlyName,
        [string]$RequiredStartType = "Automatic"
    )

    Write-Section "$FriendlyName - $ServiceName"

    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Status 'warn' "Service '$ServiceName' not found on this machine."
        $results.Warnings++
        return
    }

    $wmiSvc      = Get-WmiObject Win32_Service -Filter "Name='$ServiceName'" -ErrorAction SilentlyContinue
    $startMode   = $wmiSvc.StartMode
    $expectedWmi = if ($RequiredStartType -eq "Automatic") { "Auto" } else { $RequiredStartType }

    if ($startMode -ne $expectedWmi) {
        try {
            Set-Service -Name $ServiceName -StartupType $RequiredStartType -ErrorAction Stop
            Write-Status 'ok' "Fixed: Startup type set to $RequiredStartType (was: $startMode)"
            $results.Fixed++
        } catch {
            Write-Status 'fail' "Could not set startup type: $_"
            $results.Failed++
        }
    } else {
        Write-Status 'ok' "Startup type: $startMode"
    }

    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc.Status -ne "Running") {
        try {
            Start-Service -Name $ServiceName -ErrorAction Stop
            Write-Status 'ok' "Fixed: Started service '$ServiceName'"
            $results.Fixed++
        } catch {
            Write-Status 'fail' "Could not start '$ServiceName': $_"
            $results.Failed++
        }
    } else {
        Write-Status 'ok' "Service status: Running"
    }
}

Ensure-QBService -ServiceName $QB_DB_SERVICE `
                 -FriendlyName "QuickBooks Database Service" `
                 -RequiredStartType "Automatic"

Ensure-QBService -ServiceName $QB_CF_SERVICE `
                 -FriendlyName "QuickBooks CF Monitor Service" `
                 -RequiredStartType "Automatic"

# ---- Section 5: Port listeners -------------------------------
Write-Section "Verifying QB Runtime Port Listeners"

$expectedListeners = @{
    50097 = "QBDBMgrN"
    8019  = "QBCFMonitorService"
}

foreach ($kvp in $expectedListeners.GetEnumerator()) {
    $port        = $kvp.Key
    $expectedProc = $kvp.Value
    $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
            Select-Object -First 1

    if ($conn) {
        $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
        if ($proc.Name -like "*$expectedProc*") {
            Write-Status 'ok' "Port $port - $($proc.Name) listening"
            Write-Host "    $($proc.Path)" -ForegroundColor DarkGray
        } else {
            Write-Status 'warn' "Port $port - unexpected process: $($proc.Name)"
            $results.Warnings++
        }
    } else {
        Write-Status 'warn' "Port $port - nothing listening (QB engine may not be fully started)"
        $results.Warnings++
    }
}

# ---- Section 6: Firewall profiles ----------------------------
Write-Section "Windows Firewall Profile State"

foreach ($profile in (Get-NetFirewallProfile)) {
    if ($profile.Enabled) {
        Write-Status 'ok' "Profile '$($profile.Name)' is enabled (rules will apply)"
    } else {
        Write-Status 'warn' "Profile '$($profile.Name)' is DISABLED - rules have no effect on this profile"
        $results.Warnings++
    }
}

# ---- Section 7: Company file .ND check -----------------------
Write-Section "Company File .ND Validation"

if (-not (Test-Path $QB_COMPANY_FOLDER)) {
    Write-Status 'warn' "Company folder not found: $QB_COMPANY_FOLDER"
    $results.Warnings++
} else {
    $ndFiles = Get-ChildItem $QB_COMPANY_FOLDER -Filter "*.ND" -ErrorAction SilentlyContinue

    if ($ndFiles.Count -eq 0) {
        Write-Status 'warn' "No .ND files found in company folder - QBDSM scan may not have run yet."
        $results.Warnings++
    } else {
        foreach ($nd in $ndFiles) {
            $content    = Get-Content $nd.FullName -Raw -ErrorAction SilentlyContinue
            $engineName = if ($content -match 'EngineName=(.+)') { $Matches[1].Trim() } else { "unknown" }
            $serverMode = if ($content -match 'ServerMode=(\d)') { $Matches[1].Trim() } else { "unknown" }
            $serverPort = if ($content -match 'ServerPort=(\d+)') { $Matches[1].Trim() } else { "none" }

            # Flag stale legacy entries
            $isStale = ($engineName -match 'data_engine_\d+' -and $serverMode -eq "2") -or
                       ($content -match '\\\\server\\')

            if ($isStale) {
                Write-Status 'warn' "$($nd.Name) - stale legacy config (Engine: $engineName, Mode: $serverMode)"
                $results.Warnings++
            } elseif ($serverMode -ne "1") {
                Write-Status 'warn' "$($nd.Name) - ServerMode=$serverMode (expected 1)"
                $results.Warnings++
            } else {
                Write-Status 'ok' "$($nd.Name) - Engine: $engineName, Port: $serverPort, Mode: $serverMode"
            }
        }
    }
}

# ---- Section 8: TCP connectivity -----------------------------
Write-Section "Live TCP Connectivity Health Check"

$healthPorts = @(50097, 8019)

foreach ($port in $healthPorts) {
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $tcp.Connect("127.0.0.1", $port)
        Write-Status 'ok' "Port $port - connection accepted (QB is reachable)"
    } catch {
        Write-Status 'fail' "Port $port - connection refused or timed out"
        $results.Failed++
    } finally {
        $tcp.Close()
    }
}

# Also verify .QBW files are in ServerMode=1 (multi-user ready)
$qbwFiles = Get-ChildItem $QB_COMPANY_FOLDER -Filter "*.QBW" -ErrorAction SilentlyContinue
if ($qbwFiles) {
    Write-Host ""
    Write-Host "Company file server mode:" -ForegroundColor Gray
    foreach ($qbw in $qbwFiles) {
        $nd = "$($qbw.FullName).ND"
        if (Test-Path $nd) {
            $mode = (Get-Content $nd | Select-String "ServerMode").ToString().Trim()
            $color = if ($mode -match "ServerMode=1") { "Green" } else { "Yellow" }
            Write-Host "    $($qbw.Name) - $mode" -ForegroundColor $color
        }
    }
}

# ---- Summary -------------------------------------------------
Write-Section "Summary"

Write-Host "Rules checked  : $($results.Checked)" -ForegroundColor Gray
Write-Host "Already OK     : $($results.AlreadyOK)" -ForegroundColor Green
Write-Host "Fixed/Created  : $($results.Fixed)" -ForegroundColor Yellow
Write-Host "Failed         : $($results.Failed)" -ForegroundColor $(if ($results.Failed   -gt 0) { "Red"    } else { "Gray" })
Write-Host "Warnings       : $($results.Warnings)" -ForegroundColor $(if ($results.Warnings -gt 0) { "Yellow" } else { "Gray" })
Write-Host ""

if ($results.Fixed -gt 0) {
    Write-Host "Changes were applied. Re-run the QB Database Server Manager" -ForegroundColor Cyan
    Write-Host "scan to confirm network diagnostics pass." -ForegroundColor Cyan
}
if ($results.Failed -gt 0) {
    Write-Host "Some items could not be fixed - review errors above." -ForegroundColor Red
}
if ($results.Fixed -eq 0 -and $results.Failed -eq 0 -and $results.Warnings -eq 0) {
    Write-Host "All checks passed." -ForegroundColor Green
    Write-Host "NOTE: The QBDSM 'Windows firewall blocking' warning can be a cosmetic" -ForegroundColor Gray
    Write-Host "false positive on Windows Server. If Section 8 TCP checks passed and" -ForegroundColor Gray
    Write-Host "workstations can open company files, QB is functioning correctly." -ForegroundColor Gray
}

Write-Host ""

}
