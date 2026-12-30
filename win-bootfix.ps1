# ==============================================================
# bootfix.ps1 - McAfee boot driver cleanup
# Edge Integrated - Edge Tools
#
# Usage:
#   irm bootfix.vcc.net | iex
#
# Notes:
#   Removes leftover McAfee boot drivers that cause a Windows boot
#   loop (a stale mfedisk filter in the disk class UpperFilters,
#   plus mfe* services/drivers).
#
#   Run in an admin PowerShell, in Safe Mode with Networking.
#
#   Fully non-interactive and idempotent; safe to run more than
#   once.
#
#   Does NOT reboot. Does NOT touch BitLocker, Memory Integrity or
#   the hypervisor. Does NOT run MCPR (MCPR re-enabled mfe*
#   services and re-broke boot before).
#
#   Backups (.reg) and a log are written to
#   %LOCALAPPDATA%\EdgeTools\bootfix\.
#
# Changelog:
#   1.1 - House style: standard header, title without the extra
#         indent. No change to what it does
#   1.0 - Initial release
# ==============================================================

function Invoke-BootFix {

    # ---- CONFIG --------------------------------------------------
    $ScriptVersion = '1.1'
    $DataDir       = Join-Path $env:LOCALAPPDATA 'EdgeTools\bootfix'
    $DiskClass     = '{4d36e967-e325-11ce-bfc1-08002be10318}'
    $ClassRoot     = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class'
    $SvcRoot       = 'HKLM:\SYSTEM\CurrentControlSet\Services'
    $SvcPatterns   = @('mfe*', 'McAfee*')
    $FilterMatch   = 'mfe*'
    $DriverGlob    = Join-Path $env:SystemRoot 'System32\drivers\mfe*.sys'
    $ProviderRx    = 'McAfee'
    $Folders       = @(
        "$env:ProgramFiles\McAfee",
        "${env:ProgramFiles(x86)}\McAfee",
        "$env:CommonProgramFiles\McAfee",
        "$env:ProgramData\McAfee"
    )
    # --------------------------------------------------------------

    function Write-Ok   ($m) { Write-Host "[+] $m" -ForegroundColor Green }
    function Write-Info ($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
    function Write-Warn ($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
    function Write-Err  ($m) { Write-Host "[x] $m" -ForegroundColor Red }
    function Write-Step ($m) { Write-Host ""; Write-Host "--- $m" -ForegroundColor White }

    $bar = '=' * 60
    Write-Host ""
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host "MCAFEE BOOT DRIVER CLEANUP V$ScriptVersion" -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan

    # ---- Admin check ---------------------------------------------
    $id = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $id.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Err "Not running as Administrator."
        Write-Err "Right-click PowerShell > Run as administrator, then run the command again."
        return
    }

    if ($env:SAFEBOOT_OPTION) { Write-Info "Safe Mode detected ($env:SAFEBOOT_OPTION)." }
    else                      { Write-Warn "Not in Safe Mode. Continuing, but some files may be locked." }

    # ---- Logging / backups ---------------------------------------
    New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
    $stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
    $BackupDir = Join-Path $DataDir "backup_$stamp"
    $LogFile   = Join-Path $DataDir "bootfix_$stamp.log"
    try { Start-Transcript -Path $LogFile -Force | Out-Null } catch {}
    $exported = @{}
    $changes  = 0

    function Backup-Key ($regName, $label) {
        if ($exported.ContainsKey($regName)) { return }
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        reg.exe export $regName (Join-Path $BackupDir "$label.reg") /y *> $null
        $exported[$regName] = $true
    }

    # ---- 1. Device class filters ---------------------------------
    Write-Step "Device class filters"
    $found = $false
    foreach ($key in Get-ChildItem $ClassRoot -ErrorAction SilentlyContinue) {
        $props = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
        foreach ($type in 'UpperFilters', 'LowerFilters') {
            $list = @($props.$type | Where-Object { $_ })
            if (-not $list.Count) { continue }

            $bad = @($list | Where-Object { $_ -like $FilterMatch })
            if ($bad.Count) {
                $found = $true
                Backup-Key $key.Name "class_$($key.PSChildName)"
                $keep = @($list | Where-Object { $_ -notlike $FilterMatch })
                if ($key.PSChildName -eq $DiskClass -and $type -eq 'UpperFilters' -and $keep -notcontains 'partmgr') {
                    $keep = @('partmgr') + $keep
                }
                if ($keep.Count) {
                    Set-ItemProperty $key.PSPath -Name $type -Type MultiString -Value ([string[]]$keep)
                } else {
                    Remove-ItemProperty $key.PSPath -Name $type
                }
                $changes++
                Write-Ok "$($props.Class) $type : removed $($bad -join ',') -> $(if ($keep.Count) { $keep -join ',' } else { '(empty)' })"
            }

            # Report (don't touch) other filters that point at missing services
            foreach ($f in $list | Where-Object { $_ -notlike $FilterMatch }) {
                if (-not (Test-Path (Join-Path $SvcRoot $f))) {
                    Write-Warn "$($props.Class) $type : '$f' has no service. Not McAfee, left alone. Check manually."
                }
            }
        }
    }
    if (-not $found) { Write-Info "No McAfee filters found." }

    # ---- 2. Services ---------------------------------------------
    Write-Step "McAfee services"
    $svcs = @(Get-ChildItem $SvcRoot -ErrorAction SilentlyContinue | Where-Object {
        $n = $_.PSChildName; ($SvcPatterns | Where-Object { $n -like $_ }).Count -gt 0
    })
    if (-not $svcs.Count) { Write-Info "No McAfee services found." }
    foreach ($s in $svcs) {
        $name = $s.PSChildName
        Backup-Key $s.Name "svc_$name"
        Set-ItemProperty $s.PSPath -Name Start -Value 4 -ErrorAction SilentlyContinue
        sc.exe delete $name *> $null
        if (Test-Path $s.PSPath) { Remove-Item $s.PSPath -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path $s.PSPath) { Write-Warn "$name : disabled (Start=4) but could not be deleted." }
        else                     { Write-Ok   "$name : deleted." }
        $changes++
    }

    # ---- 3. Driver files -----------------------------------------
    Write-Step "McAfee driver files"
    $files = @(Get-ChildItem $DriverGlob -ErrorAction SilentlyContinue)
    if (-not $files.Count) { Write-Info "No mfe*.sys files found." }
    foreach ($f in $files) {
        takeown.exe /f $f.FullName /a *> $null
        icacls.exe $f.FullName /grant Administrators:F *> $null
        Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
        if (Test-Path $f.FullName) { Write-Warn "$($f.Name) : could not be deleted." }
        else                       { Write-Ok   "$($f.Name) : deleted."; $changes++ }
    }

    # ---- 4. Driver Store -----------------------------------------
    Write-Step "Driver Store"
    try {
        $pkgs = @(Get-WindowsDriver -Online -ErrorAction Stop | Where-Object { $_.ProviderName -match $ProviderRx })
        if (-not $pkgs.Count) { Write-Info "No McAfee driver packages found." }
        foreach ($p in $pkgs) {
            pnputil.exe /delete-driver $p.Driver /uninstall /force *> $null
            if ($LASTEXITCODE -eq 0) { Write-Ok "$($p.Driver) ($($p.OriginalFileName | Split-Path -Leaf)) : removed."; $changes++ }
            else                     { Write-Warn "$($p.Driver) : pnputil failed (exit $LASTEXITCODE)." }
        }
    } catch {
        Write-Warn "Could not query the Driver Store: $($_.Exception.Message)"
    }

    # ---- 5. Leftover folders -------------------------------------
    Write-Step "Leftover folders"
    $any = $false
    foreach ($d in $Folders | Where-Object { $_ -and (Test-Path $_) }) {
        $any = $true
        Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $d) { Write-Warn "$d : could not be fully deleted." }
        else              { Write-Ok   "$d : deleted."; $changes++ }
    }
    if (-not $any) { Write-Info "No McAfee folders found." }

    # ---- 6. Safe boot flag ---------------------------------------
    Write-Step "Boot configuration"
    $bcd = bcdedit.exe /enum "{current}" 2>$null
    $cleared = $false
    foreach ($v in 'safeboot', 'safebootalternateshell') {
        if ($bcd -match "^\s*$v\s") {
            bcdedit.exe /deletevalue "{current}" $v *> $null
            Write-Ok "Cleared '$v' so the next boot is normal."
            $cleared = $true; $changes++
        }
    }
    if (-not $cleared) { Write-Info "No safe boot flag set. Next boot will be normal." }

    # ---- Verify --------------------------------------------------
    Write-Step "Verification"
    $disk  = @((Get-ItemProperty (Join-Path $ClassRoot $DiskClass) -ErrorAction SilentlyContinue).UpperFilters)
    $left  = @(Get-ChildItem $SvcRoot -ErrorAction SilentlyContinue | Where-Object {
        $n = $_.PSChildName; ($SvcPatterns | Where-Object { $n -like $_ }).Count -gt 0
    })
    $leftF = @(Get-ChildItem $DriverGlob -ErrorAction SilentlyContinue)
    Write-Info "Disk UpperFilters: $($disk -join ',')"

    $ok = @($disk | Where-Object { $_ -like $FilterMatch }).Count -eq 0 -and
          @($left | Where-Object { (Get-ItemProperty $_.PSPath).Start -ne 4 }).Count -eq 0

    if ($left.Count)  { Write-Warn "$($left.Count) McAfee service key(s) remain (disabled)." }
    if ($leftF.Count) { Write-Warn "$($leftF.Count) mfe*.sys file(s) remain." }

    Write-Host ""
    Write-Host $bar -ForegroundColor DarkCyan
    if ($ok) {
        if ($changes) { Write-Ok "DONE. $changes change(s) made." } else { Write-Ok "DONE. Nothing to fix." }
        Write-Host "    Restart the computer normally now." -ForegroundColor White
    } else {
        Write-Err "A McAfee boot driver is still active. Do not reboot yet. Send the log to support."
    }
    Write-Info "Log and backups: $DataDir"
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host ""

    try { Stop-Transcript | Out-Null } catch {}
}

Invoke-BootFix
