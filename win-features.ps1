# ============================================================================
# win-features.ps1
# ----------------------------------------------------------------------------
# Interactive menu for common Windows feature toggles and reports. Each item
# shows its current status on the main menu; nothing is changed until you
# pick an action and (where it matters) confirm it.
#
#   REMOTE ACCESS  Remote Desktop, RDP logon report, OpenSSH Server
#   NETWORK        L2TP NAT-T fix, Wi-Fi profiles
#   POWER          Hibernate / Fast Startup
#
# Usage:
#   irm win-features.vcc.net | iex
#
# Requires: Administrator (relaunches itself elevated if started without it)
#
# Changelog:
#   1.4 - Fixed hiberfil.sys always showing as missing (locked file; now found
#         via a directory listing instead of Get-Item).
#   1.3 - Main menu status details changed from DarkYellow to DarkCyan.
#   1.2 - Menu options shown as 1) / R) / Q) / B) like the other tools;
#         R/Q/B in white with a separator line above Select.
#   1.1 - Main menu: status details shown in DarkYellow for easier scanning
#         (submenus unchanged). RDP logon report gets a preview line on the
#         main menu (default days), read at launch and on R Refresh.
#   1.0 - Initial release. Merges rdp-report.vcc.net, ssh.vcc.net and
#         wifipass.vcc.net; adds Remote Desktop, L2TP NAT-T and Hibernate.
#         RDP report now catches NLA failures (RdpCoreTS 140) and sorts by
#         real time; Wi-Fi passwords read from exported XML (no colon or
#         language issues).
# ============================================================================

# Everything runs inside a script block so variables and
# $ErrorActionPreference don't leak into the console session under irm | iex.
& {

$ErrorActionPreference = 'Stop'

# --- CONFIG ------------------------------------------------------------------
$ScriptVersion  = '1.4'
$ScriptUrl      = 'win-features.vcc.net'          # used when relaunching elevated

$RdpDaysDefault = 30                              # RDP report: default days to scan
$RdpMaxEvents   = 5000                            # RDP report: cap per log query
$RdpShowRows    = 100                             # RDP report: rows shown in detail table

$WifiExportDir  = Join-Path $env:LOCALAPPDATA 'EdgeTools\win-features\wifi'

# --- Constants ---------------------------------------------------------------
$RdpKey         = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
$RdpTcpKey      = "$RdpKey\WinStations\RDP-Tcp"
$RdpFwGroup     = '@FirewallAPI.dll,-28752'       # "Remote Desktop" rule group (language-neutral)
$RdpCoreLog     = 'Microsoft-Windows-RemoteDesktopServices-RdpCoreTS/Operational'

$SshCapability  = 'OpenSSH.Server~~~~0.0.1.0'
$SshFwRule      = 'OpenSSH-Server-In-TCP'
$SshKeyPath     = 'HKLM:\SOFTWARE\OpenSSH'
$SshAdminKeys   = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'

$L2tpKey        = 'HKLM:\SYSTEM\CurrentControlSet\Services\PolicyAgent'
$L2tpValue      = 'AssumeUDPEncapsulationContextOnSendRule'

$WlanProfileDir = Join-Path $env:ProgramData 'Microsoft\Wlansvc\Profiles\Interfaces'

$PowerKey       = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
$FastStartupKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'

# Changes made this session that need a reboot (shown on the main menu).
$RebootReasons  = New-Object System.Collections.Generic.List[string]

# Values cached between menu redraws (RDP preview is only re-read on Refresh).
$Cache          = @{ RdpPreview = $null }

# --- Output helpers ----------------------------------------------------------
function Write-Status {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Info', 'Success', 'Warn', 'Error')]
        [string]$Type = 'Info'
    )
    $prefix, $color = switch ($Type) {
        'Success' { '[+]', 'Green' }
        'Warn'    { '[!]', 'Yellow' }
        'Error'   { '[x]', 'Red' }
        default   { '[*]', 'Cyan' }
    }
    Write-Host " $prefix " -ForegroundColor $color -NoNewline
    Write-Host $Message
}

function Write-Separator {
    Write-Host ('-' * 60) -ForegroundColor DarkGray
}

function New-Status {
    param([string]$State, [string]$Detail)
    # State: ON | OFF | NEEDED | ERROR | INFO
    [pscustomobject]@{ State = $State; Detail = $Detail }
}

function Write-ItemStatus {
    param($Status, [int]$Indent = 7, [string]$DetailColor = 'DarkGray')
    $pad = ' ' * $Indent
    if ($Status.State -eq 'INFO') {
        Write-Host "$pad$($Status.Detail)" -ForegroundColor $DetailColor
        return
    }
    $color = switch ($Status.State) {
        'ON'     { 'Green' }
        'NEEDED' { 'Yellow' }
        'ERROR'  { 'Red' }
        default  { 'DarkGray' }
    }
    Write-Host "$pad$($Status.State)" -ForegroundColor $color -NoNewline
    if ($Status.Detail) { Write-Host " - $($Status.Detail)" -ForegroundColor $DetailColor }
    else                { Write-Host '' }
}

function Get-SafeStatus {
    param([scriptblock]$Check)
    try   { & $Check }
    catch { New-Status 'ERROR' "status check failed: $($_.Exception.Message)" }
}

function Write-MenuItem {
    param([string]$Key, [string]$Label, [scriptblock]$Check)
    Write-Host "  $Key) " -NoNewline
    Write-Host $Label -ForegroundColor White
    if ($Check) { Write-ItemStatus (Get-SafeStatus $Check) -DetailColor 'DarkCyan' }
}

function Read-YesNo {
    param([string]$Prompt)
    (Read-Host " $Prompt (y/N)").Trim() -match '^(y|yes)$'
}

function Wait-Enter {
    Write-Host ''
    [void](Read-Host ' Press Enter to continue')
}

function Add-RebootReason {
    param([string]$Reason)
    if (-not $RebootReasons.Contains($Reason)) { $RebootReasons.Add($Reason) }
}

# --- General helpers ---------------------------------------------------------
function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-RegValue {
    param([string]$Path, [string]$Name)
    try   { (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name }
    catch { $null }
}

function Invoke-Native {
    # Runs an exe without PowerShell 5.1 turning stderr into terminating errors.
    param([string]$Exe, [string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $out = & $Exe @Arguments 2>&1
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($out | Out-String).Trim() }
}

function Invoke-Submenu {
    param(
        [Parameter(Mandatory)][string]$Title,
        [scriptblock]$Check,
        [Parameter(Mandatory)][object[]]$Actions    # @{ Label = '...'; Run = { ... } }
    )
    while ($true) {
        Clear-Host
        Write-Separator
        Write-Host " $Title" -ForegroundColor White
        if ($Check) { Write-ItemStatus (Get-SafeStatus $Check) -Indent 1 }
        Write-Separator
        for ($i = 0; $i -lt $Actions.Count; $i++) {
            Write-Host ("  {0}) {1}" -f ($i + 1), $Actions[$i].Label)
        }
        Write-Host ''
        Write-Host '  B) Back' -ForegroundColor White
        Write-Separator
        $sel = (Read-Host ' Select').Trim()
        if ($sel -match '^[bBqQ]$') { return }

        $n = 0
        if ([int]::TryParse($sel, [ref]$n) -and $n -ge 1 -and $n -le $Actions.Count) {
            Write-Host ''
            try   { & $Actions[$n - 1].Run }
            catch { Write-Status "Failed: $($_.Exception.Message)" -Type Error }
            Wait-Enter
        }
    }
}

# ============================================================================
# REMOTE DESKTOP
# ============================================================================
function Get-RdpStatus {
    $edition = Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'EditionID'
    if ($edition -like 'Core*') { return New-Status 'OFF' 'not available on Home edition' }

    $deny = Get-RegValue $RdpKey 'fDenyTSConnections'
    if ($deny -ne 0) { return New-Status 'OFF' 'disabled' }

    $nla    = (Get-RegValue $RdpTcpKey 'UserAuthentication') -eq 1
    $port   = Get-RegValue $RdpTcpKey 'PortNumber'
    $fwOpen = @(Get-NetFirewallRule -Group $RdpFwGroup -ErrorAction SilentlyContinue |
                Where-Object { $_.Direction -eq 'Inbound' -and $_.Enabled -eq 'True' }).Count -gt 0

    $detail = 'NLA {0}, port {1}, firewall {2}' -f `
        $(if ($nla) { 'on' } else { 'off' }), $port, $(if ($fwOpen) { 'open' } else { 'closed' })

    if (-not $fwOpen) { return New-Status 'ERROR' $detail }
    New-Status 'ON' $detail
}

function Enable-Rdp {
    Set-ItemProperty -Path $RdpKey -Name 'fDenyTSConnections' -Value 0 -Type DWord
    Enable-NetFirewallRule -Group $RdpFwGroup
    Write-Status 'Remote Desktop enabled and firewall rules opened.' -Type Success
    Write-Status 'Users must be Administrators or in "Remote Desktop Users" to connect.'
}

function Disable-Rdp {
    if ($env:SESSIONNAME -like 'RDP-Tcp*') {
        Write-Status 'You are connected over Remote Desktop right now.' -Type Warn
        Write-Status 'Disabling it will block reconnecting to this machine over RDP.' -Type Warn
        if (-not (Read-YesNo 'Disable anyway?')) { Write-Status 'Cancelled.'; return }
    }
    Set-ItemProperty -Path $RdpKey -Name 'fDenyTSConnections' -Value 1 -Type DWord
    Disable-NetFirewallRule -Group $RdpFwGroup
    Write-Status 'Remote Desktop disabled and firewall rules closed.' -Type Success
}

function Switch-RdpNla {
    $nla = (Get-RegValue $RdpTcpKey 'UserAuthentication') -eq 1
    $new = if ($nla) { 0 } else { 1 }
    Set-ItemProperty -Path $RdpTcpKey -Name 'UserAuthentication' -Value $new -Type DWord
    if ($new -eq 1) { Write-Status 'NLA turned on (recommended).' -Type Success }
    else            { Write-Status 'NLA turned off. Only do this for clients that cannot use NLA.' -Type Warn }
}

function Invoke-RdpMenu {
    Invoke-Submenu -Title 'Remote Desktop' -Check { Get-RdpStatus } -Actions @(
        @{ Label = 'Enable Remote Desktop';  Run = { Enable-Rdp } }
        @{ Label = 'Disable Remote Desktop'; Run = { Disable-Rdp } }
        @{ Label = 'Toggle NLA (Network Level Authentication)'; Run = { Switch-RdpNla } }
    )
}

# ============================================================================
# RDP LOGON REPORT
# ============================================================================
function Get-EventDataMap {
    param([xml]$Xml)
    $map = @{}
    foreach ($d in $Xml.Event.EventData.Data) { $map[$d.GetAttribute('Name')] = $d.InnerText }
    $map
}

function Get-RdpLogons {
    # Collects RDP logon events for the last N days. Shared by the full report
    # and the main-menu preview so both always agree.
    param([int]$Days)

    $start = (Get-Date).AddDays(-$Days)
    $ms    = [int64]$Days * 86400000
    $rows  = New-Object System.Collections.Generic.List[object]

    # Security log: 4624 success / 4625 failure, LogonType 10 (RDP) or 7 (reconnect).
    # Filtering on LogonType inside the query keeps MaxEvents from filling with
    # unrelated network logons on busy servers.
    $xp = "*[System[(EventID=4624 or EventID=4625) and TimeCreated[timediff(@SystemTime) <= $ms]]]" +
          " and *[EventData[Data[@Name='LogonType']='10' or Data[@Name='LogonType']='7']]"
    $secEvents = @(Get-WinEvent -LogName Security -FilterXPath $xp -MaxEvents $RdpMaxEvents -ErrorAction SilentlyContinue)

    foreach ($e in $secEvents) {
        $d  = Get-EventDataMap ([xml]$e.ToXml())
        $ip = $d['IpAddress']
        # Type 7 also covers local screen unlocks; keep only remote reconnects.
        if ($d['LogonType'] -eq '7' -and (-not $ip -or $ip -in @('-', '127.0.0.1', '::1'))) { continue }
        $rows.Add([pscustomobject]@{
            Time   = $e.TimeCreated
            User   = if ($d['TargetUserName']) { $d['TargetUserName'] } else { '(unknown)' }
            IP     = if ($ip -and $ip -ne '-') { $ip } else { '-' }
            Status = if ($e.Id -eq 4624) { 'Success' } else { 'Failed' }
        })
    }

    # With NLA on, failed RDP logons land here (event 140, IP only) rather
    # than as LogonType 10 in the Security log.
    $nlaEvents = @(Get-WinEvent -FilterHashtable @{ LogName = $RdpCoreLog; Id = 140; StartTime = $start } `
                    -MaxEvents $RdpMaxEvents -ErrorAction SilentlyContinue)
    foreach ($e in $nlaEvents) {
        $rows.Add([pscustomobject]@{
            Time   = $e.TimeCreated
            User   = '(NLA - not logged)'
            IP     = "$($e.Properties[0].Value)"
            Status = 'Failed'
        })
    }

    [pscustomobject]@{
        Rows   = $rows
        Start  = $start
        Capped = ($secEvents.Count -ge $RdpMaxEvents -or $nlaEvents.Count -ge $RdpMaxEvents)
    }
}

function Update-RdpPreview {
    try {
        $rows = (Get-RdpLogons -Days $RdpDaysDefault).Rows
        $Cache.RdpPreview = [pscustomobject]@{
            Days    = $RdpDaysDefault
            Success = @($rows | Where-Object { $_.Status -eq 'Success' }).Count
            Failed  = @($rows | Where-Object { $_.Status -eq 'Failed' }).Count
            IPs     = @($rows | Where-Object { $_.IP -ne '-' } | Select-Object -ExpandProperty IP -Unique).Count
        }
    }
    catch {
        $Cache.RdpPreview = $null
    }
}

function Write-RdpPreview {
    $pad = ' ' * 7
    $p   = $Cache.RdpPreview
    if (-not $p) {
        Write-Host "${pad}preview unavailable" -ForegroundColor DarkGray
        return
    }
    if (($p.Success + $p.Failed) -eq 0) {
        Write-Host "$pad$($p.Days) days - no RDP logons" -ForegroundColor DarkCyan
        return
    }
    $ipText = if ($p.IPs -eq 1) { '1 IP' } else { "$($p.IPs) IPs" }
    Write-Host "$pad$($p.Days) days - $($p.Success) successful, " -ForegroundColor DarkCyan -NoNewline
    Write-Host "$($p.Failed) failed" -ForegroundColor $(if ($p.Failed) { 'Yellow' } else { 'DarkCyan' }) -NoNewline
    Write-Host " from $ipText" -ForegroundColor DarkCyan
}

function Invoke-RdpReport {
    Clear-Host
    Write-Separator
    Write-Host ' RDP Logon Report' -ForegroundColor White
    Write-Separator

    $in   = (Read-Host " Days to scan [$RdpDaysDefault]").Trim()
    $days = $RdpDaysDefault
    if ($in -and (-not [int]::TryParse($in, [ref]$days) -or $days -lt 1)) {
        Write-Status 'Enter a whole number of days.' -Type Error
        return
    }

    Write-Status "Scanning logs for the last $days day(s)..."
    $result = Get-RdpLogons -Days $days
    $rows   = $result.Rows

    # Coverage warnings
    $oldest = Get-WinEvent -LogName Security -MaxEvents 1 -Oldest -ErrorAction SilentlyContinue
    if ($oldest -and $oldest.TimeCreated -gt $result.Start) {
        Write-Status ("Security log only goes back to {0:yyyy-MM-dd HH:mm}; older events have rolled off." -f $oldest.TimeCreated) -Type Warn
    }
    if ($result.Capped) {
        Write-Status "Hit the $RdpMaxEvents event cap; results may not cover all $days days." -Type Warn
    }

    Write-Separator
    if ($rows.Count -eq 0) {
        Write-Status "No RDP logons found in the last $days day(s)." -Type Warn
        return
    }

    # Detail table (newest first)
    $shown = @($rows | Sort-Object Time -Descending | Select-Object -First $RdpShowRows)
    $uw    = [Math]::Max(4, ($shown | ForEach-Object { $_.User.Length } | Measure-Object -Maximum).Maximum)
    $iw    = [Math]::Max(2, ($shown | ForEach-Object { $_.IP.Length }   | Measure-Object -Maximum).Maximum)
    $fmt   = "  {0,-16}  {1,-$uw}  {2,-$iw}  "

    Write-Host ($fmt -f 'Time', 'User', 'IP') -ForegroundColor DarkGray -NoNewline
    Write-Host 'Status' -ForegroundColor DarkGray
    foreach ($r in $shown) {
        Write-Host ($fmt -f $r.Time.ToString('yyyy-MM-dd HH:mm'), $r.User, $r.IP) -NoNewline
        Write-Host $r.Status -ForegroundColor $(if ($r.Status -eq 'Success') { 'Green' } else { 'Red' })
    }
    if ($rows.Count -gt $shown.Count) {
        Write-Status "Showing latest $($shown.Count) of $($rows.Count) events."
    }

    # Per-IP summary (most failures first)
    $byIp = @($rows | Where-Object { $_.IP -ne '-' } | Group-Object IP | ForEach-Object {
        [pscustomobject]@{
            IP      = $_.Name
            Success = @($_.Group | Where-Object { $_.Status -eq 'Success' }).Count
            Failed  = @($_.Group | Where-Object { $_.Status -eq 'Failed' }).Count
            Last    = ($_.Group | Sort-Object Time -Descending | Select-Object -First 1).Time
        }
    } | Sort-Object Failed, Success -Descending)

    if ($byIp.Count) {
        Write-Separator
        Write-Host ' Client IPs' -ForegroundColor Cyan
        $iw  = [Math]::Max(2, ($byIp | ForEach-Object { $_.IP.Length } | Measure-Object -Maximum).Maximum)
        $fmt = "  {0,-$iw}  {1,7}  "
        Write-Host ($fmt -f 'IP', 'Success') -ForegroundColor DarkGray -NoNewline
        Write-Host ('{0,6}  {1}' -f 'Failed', 'Last seen') -ForegroundColor DarkGray
        foreach ($r in $byIp) {
            Write-Host ($fmt -f $r.IP, $r.Success) -NoNewline
            Write-Host ('{0,6}' -f $r.Failed) -ForegroundColor $(if ($r.Failed) { 'Red' } else { 'Gray' }) -NoNewline
            Write-Host ('  {0:yyyy-MM-dd HH:mm}' -f $r.Last)
        }
    }
    Write-Separator
}

# ============================================================================
# OPENSSH SERVER
# ============================================================================
function Get-SshShellLabel {
    $sh = Get-RegValue $SshKeyPath 'DefaultShell'
    if (-not $sh)                    { 'cmd' }
    elseif ($sh -match 'pwsh')       { 'PowerShell 7' }
    elseif ($sh -match 'powershell') { 'PowerShell 5.1' }
    else                             { Split-Path $sh -Leaf }
}

function Get-SshStatus {
    $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if (-not $svc) { return New-Status 'OFF' 'not installed' }

    $fw = Get-NetFirewallRule -Name $SshFwRule -ErrorAction SilentlyContinue
    $fwOpen = $fw -and $fw.Enabled -eq 'True'
    $fwText = if (-not $fw) { 'no firewall rule' } elseif ($fwOpen) { 'firewall open' } else { 'firewall rule disabled' }

    if ($svc.Status -eq 'Running') {
        $detail = "running, shell: $(Get-SshShellLabel), $fwText"
        if ($fwOpen) { return New-Status 'ON' $detail }
        return New-Status 'ERROR' $detail
    }
    New-Status 'OFF' "installed, service $($svc.Status.ToString().ToLower()) ($($svc.StartType))"
}

function Set-SshFirewall {
    $fw = Get-NetFirewallRule -Name $SshFwRule -ErrorAction SilentlyContinue
    if (-not $fw) {
        New-NetFirewallRule -Name $SshFwRule -DisplayName 'OpenSSH Server (sshd)' `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
        Write-Status 'Firewall rule created for TCP/22.' -Type Success
    }
    elseif ($fw.Enabled -ne 'True') {
        Enable-NetFirewallRule -Name $SshFwRule
        Write-Status 'Firewall rule was disabled; enabled it.' -Type Success
    }
    else {
        Write-Status 'Firewall rule already enabled.' -Type Success
    }
}

function Set-SshShell {
    param([string]$Path)
    if (-not (Test-Path $SshKeyPath)) { New-Item -Path $SshKeyPath -Force | Out-Null }
    New-ItemProperty -Path $SshKeyPath -Name 'DefaultShell' -Value $Path -PropertyType String -Force | Out-Null
}

function Enable-Ssh {
    $cap = Get-WindowsCapability -Online -Name $SshCapability
    if ($cap.State -eq 'Installed') {
        Write-Status 'OpenSSH Server already installed.' -Type Success
    }
    else {
        Write-Status 'Installing OpenSSH Server (can take a few minutes)...'
        try {
            $r = Add-WindowsCapability -Online -Name $SshCapability
            if ($r.RestartNeeded) { Add-RebootReason 'OpenSSH install' }
            Write-Status 'OpenSSH Server installed.' -Type Success
        }
        catch {
            Write-Status "Install failed: $($_.Exception.Message)" -Type Error
            Write-Status 'On WSUS-managed or offline machines this usually fails (0x800f0954):' -Type Warn
            Write-Status 'Windows cannot download Features on Demand from WSUS.' -Type Warn
            return
        }
    }

    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd
    Write-Status 'sshd running (startup: Automatic).' -Type Success

    Set-SshFirewall

    if (-not (Get-RegValue $SshKeyPath 'DefaultShell')) {
        Set-SshShell "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        Write-Status 'Default shell set to PowerShell 5.1 (change it with option 2).' -Type Success
    }
    else {
        Write-Status "Default shell left as $(Get-SshShellLabel)." -Type Success
    }

    $cs = Get-CimInstance Win32_ComputerSystem
    $target = if ($cs.PartOfDomain) { "$env:USERNAME@$env:USERDOMAIN@$env:COMPUTERNAME" }
              else                  { "$env:USERNAME@$env:COMPUTERNAME" }
    Write-Status "Connect with: ssh $target"
}

function Select-SshShell {
    $ps51 = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $pwsh = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
    if (-not $pwsh -and (Test-Path "$env:ProgramFiles\PowerShell\7\pwsh.exe")) {
        $pwsh = "$env:ProgramFiles\PowerShell\7\pwsh.exe"
    }

    Write-Status "Current shell: $(Get-SshShellLabel)"
    Write-Host '  1) PowerShell 5.1'
    if ($pwsh) { Write-Host '  2) PowerShell 7' }
    else       { Write-Host '  2) PowerShell 7 (not installed)' -ForegroundColor DarkGray }
    Write-Host '  3) cmd (Windows default)'
    $sel = (Read-Host ' Select').Trim()

    switch ($sel) {
        '1' { Set-SshShell $ps51; Write-Status 'Default shell set to PowerShell 5.1.' -Type Success }
        '2' {
            if (-not $pwsh) { Write-Status 'PowerShell 7 is not installed.' -Type Error; return }
            Set-SshShell $pwsh; Write-Status "Default shell set to PowerShell 7 ($pwsh)." -Type Success
        }
        '3' {
            Remove-ItemProperty -Path $SshKeyPath -Name 'DefaultShell' -ErrorAction SilentlyContinue
            Write-Status 'Default shell reset to cmd.' -Type Success
        }
        default { Write-Status 'No change.'; return }
    }
    Write-Status 'Applies to new SSH sessions.'
}

function Add-SshAdminKey {
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        Write-Status 'Install OpenSSH Server first (option 1).' -Type Error
        return
    }
    Write-Status 'Keys added here work for accounts in the local Administrators group.'
    Write-Status 'Non-admin accounts use %USERPROFILE%\.ssh\authorized_keys instead.'
    $key = (Read-Host ' Paste public key').Trim()
    if ($key -notmatch '^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-\S+|sk-\S+)\s+\S+') {
        Write-Status 'That does not look like an OpenSSH public key.' -Type Error
        return
    }

    $dir = Split-Path $SshAdminKeys
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $existing = if (Test-Path $SshAdminKeys) { [IO.File]::ReadAllText($SshAdminKeys) } else { '' }
    $body = ($key -split '\s+')[1]
    if ($existing -match [regex]::Escape($body)) {
        Write-Status 'Key already present.' -Type Success
    }
    else {
        $lead = if ($existing -and -not $existing.EndsWith("`n")) { "`r`n" } else { '' }
        # UTF-8 without BOM; a BOM breaks the first key in the file.
        [IO.File]::AppendAllText($SshAdminKeys, "$lead$key`r`n", (New-Object Text.UTF8Encoding $false))
        Write-Status 'Key added.' -Type Success
    }

    # sshd ignores this file unless only Administrators and SYSTEM have access.
    $acl = New-Object System.Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
            (New-Object System.Security.Principal.SecurityIdentifier $sid), 'FullControl', 'Allow')))
    }
    Set-Acl -Path $SshAdminKeys -AclObject $acl
    Write-Status 'Permissions set (Administrators + SYSTEM only).' -Type Success
}

function Confirm-NotOverSsh {
    if ($env:SSH_CONNECTION) {
        Write-Status 'You are connected over SSH right now; this will drop your session.' -Type Warn
        return (Read-YesNo 'Continue anyway?')
    }
    $true
}

function Disable-Ssh {
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        Write-Status 'OpenSSH Server is not installed.' -Type Success
        return
    }
    if (-not (Confirm-NotOverSsh)) { Write-Status 'Cancelled.'; return }
    Stop-Service -Name sshd -Force -ErrorAction SilentlyContinue
    Set-Service -Name sshd -StartupType Disabled
    if (Get-NetFirewallRule -Name $SshFwRule -ErrorAction SilentlyContinue) {
        Disable-NetFirewallRule -Name $SshFwRule
    }
    Write-Status 'sshd stopped and disabled; firewall rule disabled.' -Type Success
}

function Uninstall-Ssh {
    $cap = Get-WindowsCapability -Online -Name $SshCapability
    if ($cap.State -ne 'Installed') {
        Write-Status 'OpenSSH Server is not installed.' -Type Success
        return
    }
    if (-not (Read-YesNo 'Uninstall OpenSSH Server?')) { Write-Status 'Cancelled.'; return }
    if (-not (Confirm-NotOverSsh)) { Write-Status 'Cancelled.'; return }

    Stop-Service -Name sshd -Force -ErrorAction SilentlyContinue
    $r = Remove-WindowsCapability -Online -Name $SshCapability
    if ($r.RestartNeeded) { Add-RebootReason 'OpenSSH uninstall' }
    Write-Status 'OpenSSH Server uninstalled.' -Type Success
    Write-Status "Config and keys in $(Split-Path $SshAdminKeys) were left in place."
}

function Invoke-SshMenu {
    Invoke-Submenu -Title 'OpenSSH Server' -Check { Get-SshStatus } -Actions @(
        @{ Label = 'Install / Enable';                Run = { Enable-Ssh } }
        @{ Label = 'Set default shell';               Run = { Select-SshShell } }
        @{ Label = 'Add admin public key';            Run = { Add-SshAdminKey } }
        @{ Label = 'Disable (stop service, close firewall)'; Run = { Disable-Ssh } }
        @{ Label = 'Uninstall';                       Run = { Uninstall-Ssh } }
    )
}

# ============================================================================
# L2TP NAT-T FIX
# ============================================================================
function Get-VpnList {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($v in @(Get-VpnConnection -ErrorAction SilentlyContinue)) {
        if ($v) { $list.Add([pscustomobject]@{ Name = $v.Name; Server = $v.ServerAddress; Type = "$($v.TunnelType)"; Scope = 'User' }) }
    }
    foreach ($v in @(Get-VpnConnection -AllUserConnection -ErrorAction SilentlyContinue)) {
        if ($v) { $list.Add([pscustomobject]@{ Name = $v.Name; Server = $v.ServerAddress; Type = "$($v.TunnelType)"; Scope = 'All users' }) }
    }
    $list
}

function Get-L2tpMeaning {
    param($Value)
    switch ($Value) {
        2       { 'server and client behind NAT' }
        1       { 'server behind NAT' }
        default { 'default, no NAT' }
    }
}

function Get-L2tpStatus {
    $val   = Get-RegValue $L2tpKey $L2tpValue
    $vText = if ($null -eq $val) { 'not set' } else { "value $val" }
    if ($val -eq 2) { return New-Status 'ON' "$vText ($(Get-L2tpMeaning $val))" }

    $l2tp = @(Get-VpnList | Where-Object { $_.Type -eq 'L2tp' })
    if ($l2tp.Count) { return New-Status 'NEEDED' "$($l2tp.Count) L2TP VPN(s) found, $vText" }
    New-Status 'OFF' "$vText ($(Get-L2tpMeaning $val))"
}

function Set-L2tpFix {
    if ((Get-RegValue $L2tpKey $L2tpValue) -eq 2) {
        Write-Status 'Already set to 2. No change.' -Type Success
        return
    }
    New-ItemProperty -Path $L2tpKey -Name $L2tpValue -Value 2 -PropertyType DWord -Force | Out-Null
    Add-RebootReason 'L2TP NAT-T fix'
    Write-Status 'Set to 2 (server and client behind NAT).' -Type Success
    Write-Status 'Reboot required before L2TP connections pick this up.' -Type Warn
}

function Reset-L2tpFix {
    if ($null -eq (Get-RegValue $L2tpKey $L2tpValue)) {
        Write-Status 'Not set. Already at Windows default.' -Type Success
        return
    }
    Remove-ItemProperty -Path $L2tpKey -Name $L2tpValue
    Add-RebootReason 'L2TP NAT-T reset'
    Write-Status 'Value removed (Windows default).' -Type Success
    Write-Status 'Reboot required for this to take effect.' -Type Warn
}

function Show-VpnList {
    $vpns = @(Get-VpnList)
    if (-not $vpns.Count) { Write-Status 'No VPN connections found.'; return }
    $vpns | Format-Table Name, Server, Type, Scope -AutoSize | Out-Host
}

function Invoke-L2tpMenu {
    Invoke-Submenu -Title 'L2TP NAT-T Fix' -Check { Get-L2tpStatus } -Actions @(
        @{ Label = 'Apply fix (set to 2, reboot required)'; Run = { Set-L2tpFix } }
        @{ Label = 'Reset to Windows default';              Run = { Reset-L2tpFix } }
        @{ Label = 'List VPN connections';                  Run = { Show-VpnList } }
    )
}

# ============================================================================
# WI-FI PROFILES
# ============================================================================
function Test-Wlan {
    [bool](Get-Service -Name WlanSvc -ErrorAction SilentlyContinue)
}

function Get-WifiStatus {
    if (-not (Test-Wlan)) { return New-Status 'INFO' 'WLAN service not installed' }
    $names = @(Get-ChildItem -Path $WlanProfileDir -Filter *.xml -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        try { ([xml](Get-Content -LiteralPath $_.FullName -Raw)).WLANProfile['name'].InnerText } catch { }
    } | Sort-Object -Unique)
    New-Status 'INFO' "$($names.Count) saved"
}

function Export-WifiProfiles {
    param([string]$Folder)
    # Exported XML is language-neutral and holds the key as plain text.
    Invoke-Native 'netsh.exe' @('wlan', 'export', 'profile', 'key=clear', "folder=$Folder") | Out-Null
    @(Get-ChildItem -LiteralPath $Folder -Filter *.xml -ErrorAction SilentlyContinue)
}

function Show-WifiPasswords {
    if (-not (Test-Wlan)) { Write-Status 'WLAN service not installed.' -Type Warn; return }

    $tmp = Join-Path $env:TEMP ('win-features-wifi-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $files = Export-WifiProfiles $tmp
        if (-not $files.Count) { Write-Status 'No Wi-Fi profiles found.' -Type Warn; return }

        $rows = foreach ($f in $files) {
            $p    = ([xml](Get-Content -LiteralPath $f.FullName -Raw)).WLANProfile
            $auth = $p.MSM.security.authEncryption.authentication
            $key  = $p.MSM.security.sharedKey.keyMaterial
            [pscustomobject]@{
                SSID     = $p['name'].InnerText
                Auth     = $auth
                Password = if ($key) { $key } elseif ($auth -eq 'open') { '(open network)' } else { '(802.1X / enterprise login)' }
                HasKey   = [bool]$key
            }
        }
        $rows = @($rows | Sort-Object SSID)

        $sw  = [Math]::Max(4, ($rows | ForEach-Object { $_.SSID.Length } | Measure-Object -Maximum).Maximum)
        $aw  = [Math]::Max(4, ($rows | ForEach-Object { "$($_.Auth)".Length } | Measure-Object -Maximum).Maximum)
        $fmt = "  {0,-$sw}  {1,-$aw}  "
        Write-Host ($fmt -f 'SSID', 'Auth') -ForegroundColor DarkGray -NoNewline
        Write-Host 'Password' -ForegroundColor DarkGray
        foreach ($r in $rows) {
            Write-Host ($fmt -f $r.SSID, $r.Auth) -NoNewline
            Write-Host $r.Password -ForegroundColor $(if ($r.HasKey) { 'Green' } else { 'DarkGray' })
        }
    }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Save-WifiExport {
    if (-not (Test-Wlan)) { Write-Status 'WLAN service not installed.' -Type Warn; return }

    $dir = Join-Path $WifiExportDir (Get-Date -Format 'yyyy-MM-dd_HHmmss')
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $files = Export-WifiProfiles $dir
    if (-not $files.Count) {
        Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        Write-Status 'No Wi-Fi profiles found.' -Type Warn
        return
    }
    Write-Status "Exported $($files.Count) profile(s) to:" -Type Success
    Write-Host "     $dir"
    Write-Status 'These files contain Wi-Fi passwords in plain text.' -Type Warn
    if (Read-YesNo 'Open folder?') { Start-Process explorer.exe $dir }
}

function Import-WifiProfiles {
    if (-not (Test-Wlan)) { Write-Status 'WLAN service not installed.' -Type Warn; return }

    $latest = Get-ChildItem -LiteralPath $WifiExportDir -Directory -ErrorAction SilentlyContinue |
              Sort-Object Name -Descending | Select-Object -First 1
    $prompt = if ($latest) { " Folder to import from [$($latest.FullName)]" } else { ' Folder to import from' }
    $path   = (Read-Host $prompt).Trim().Trim('"')
    if (-not $path -and $latest) { $path = $latest.FullName }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) {
        Write-Status 'Folder not found.' -Type Error
        return
    }

    $files = @(Get-ChildItem -LiteralPath $path -Filter *.xml)
    if (-not $files.Count) { Write-Status 'No .xml profiles in that folder.' -Type Warn; return }

    foreach ($f in $files) {
        $r = Invoke-Native 'netsh.exe' @('wlan', 'add', 'profile', "filename=$($f.FullName)", 'user=all')
        if ($r.ExitCode -eq 0) { Write-Status "Imported $($f.BaseName)" -Type Success }
        else                   { Write-Status "Failed $($f.BaseName): $($r.Output)" -Type Error }
    }
}

function Invoke-WifiMenu {
    Invoke-Submenu -Title 'Wi-Fi Profiles' -Check { Get-WifiStatus } -Actions @(
        @{ Label = 'Show saved passwords';          Run = { Show-WifiPasswords } }
        @{ Label = 'Export all profiles (with keys)'; Run = { Save-WifiExport } }
        @{ Label = 'Import profiles from folder';   Run = { Import-WifiProfiles } }
    )
}

# ============================================================================
# HIBERNATE / FAST STARTUP
# ============================================================================
function Get-HiberFile {
    # Get-Item/Test-Path report locked system files (hiberfil.sys, pagefile.sys)
    # as missing; listing the drive root finds them.
    Get-ChildItem -LiteralPath "$env:SystemDrive\" -Filter 'hiberfil.sys' -Force -ErrorAction SilentlyContinue |
        Select-Object -First 1
}

function Get-HibernateStatus {
    $enabled = (Get-RegValue $PowerKey 'HibernateEnabled') -eq 1
    $file    = Get-HiberFile
    if (-not $enabled -and -not $file) { return New-Status 'OFF' 'no hiberfil.sys, Fast Startup off' }

    $type = if ((Get-RegValue $PowerKey 'HiberFileType') -eq 1) { 'reduced (Fast Startup only)' } else { 'full' }
    $size = if ($file) { 'hiberfil.sys {0:N1} GB' -f ($file.Length / 1GB) } else { 'no hiberfil.sys' }
    $fast = if ((Get-RegValue $FastStartupKey 'HiberbootEnabled') -eq 1) { 'Fast Startup on' } else { 'Fast Startup off' }
    New-Status 'ON' "$type, $size, $fast"
}

function Disable-Hibernate {
    if (@(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count) {
        Write-Status 'This is a laptop. With hibernate off, a dead battery loses open work' -Type Warn
        Write-Status 'instead of hibernating.' -Type Warn
        if (-not (Read-YesNo 'Disable hibernate anyway?')) { Write-Status 'Cancelled.'; return }
    }
    $before = Get-HiberFile
    $r = Invoke-Native 'powercfg.exe' @('/hibernate', 'off')
    if ($r.ExitCode -ne 0) { Write-Status "powercfg failed: $($r.Output)" -Type Error; return }

    Write-Status 'Hibernate and Fast Startup turned off.' -Type Success
    if ($before -and -not (Get-HiberFile)) {
        Write-Status ('hiberfil.sys removed, {0:N1} GB freed.' -f ($before.Length / 1GB)) -Type Success
    }
}

function Enable-Hibernate {
    param([ValidateSet('full', 'reduced')][string]$Type)
    foreach ($a in @(@('/hibernate', 'on'), @('/hibernate', '/type', $Type))) {
        $r = Invoke-Native 'powercfg.exe' $a
        if ($r.ExitCode -ne 0) { Write-Status "powercfg failed: $($r.Output)" -Type Error; return }
    }
    if ($Type -eq 'full') { Write-Status 'Hibernate enabled (full file).' -Type Success }
    else                  { Write-Status 'Hibernate enabled (reduced file: Fast Startup only, no hibernate).' -Type Success }
}

function Show-SleepStates {
    (Invoke-Native 'powercfg.exe' @('/a')).Output | Out-Host
}

function Invoke-HibernateMenu {
    Invoke-Submenu -Title 'Hibernate / Fast Startup' -Check { Get-HibernateStatus } -Actions @(
        @{ Label = 'Disable (removes hiberfil.sys, turns off Fast Startup)'; Run = { Disable-Hibernate } }
        @{ Label = 'Enable (full)';                                         Run = { Enable-Hibernate -Type full } }
        @{ Label = 'Enable reduced (Fast Startup only, smaller file)';      Run = { Enable-Hibernate -Type reduced } }
        @{ Label = 'Show available sleep states (powercfg /a)';             Run = { Show-SleepStates } }
    )
}

# ============================================================================
# MAIN
# ============================================================================
if (-not (Test-IsAdmin)) {
    Write-Status 'Administrator rights required. Relaunching elevated...' -Type Warn
    $exe  = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    $launchArgs = if ($PSCommandPath) { "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" }
                  else                { "-NoProfile -ExecutionPolicy Bypass -Command `"irm $ScriptUrl | iex`"" }
    try   { Start-Process -FilePath $exe -Verb RunAs -ArgumentList $launchArgs }
    catch { Write-Status 'Elevation was cancelled.' -Type Error }
    return
}

$os = Get-CimInstance Win32_OperatingSystem
$displayVersion = Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'DisplayVersion'
$OsLabel = ($os.Caption -replace '^Microsoft\s+', '') + $(if ($displayVersion) { " $displayVersion" })

function Show-MainMenu {
    Clear-Host
    Write-Separator
    Write-Host " Win Features v$ScriptVersion" -ForegroundColor White -NoNewline
    Write-Host "   $env:COMPUTERNAME | $OsLabel" -ForegroundColor DarkGray
    Write-Separator

    Write-Host ' REMOTE ACCESS' -ForegroundColor Cyan
    Write-MenuItem '1' 'Remote Desktop'   { Get-RdpStatus }
    Write-MenuItem '2' 'RDP logon report'
    Write-RdpPreview
    Write-MenuItem '3' 'OpenSSH Server'   { Get-SshStatus }
    Write-Host ''
    Write-Host ' NETWORK' -ForegroundColor Cyan
    Write-MenuItem '4' 'L2TP NAT-T fix'   { Get-L2tpStatus }
    Write-MenuItem '5' 'Wi-Fi profiles'   { Get-WifiStatus }
    Write-Host ''
    Write-Host ' POWER' -ForegroundColor Cyan
    Write-MenuItem '6' 'Hibernate / Fast Startup' { Get-HibernateStatus }

    if ($RebootReasons.Count) {
        Write-Host ''
        Write-Status "Reboot required - you applied: $($RebootReasons -join ', ')" -Type Warn
    }
    Write-Separator
    Write-Host '  R) Refresh' -ForegroundColor White
    Write-Host '  Q) Quit' -ForegroundColor White
    Write-Separator
}

Write-Status 'Reading RDP logon history...'
Update-RdpPreview

while ($true) {
    Show-MainMenu
    $sel = (Read-Host ' Select').Trim()
    switch ($sel) {
        '1' { Invoke-RdpMenu }
        '2' { Invoke-RdpReport; Wait-Enter }
        '3' { Invoke-SshMenu }
        '4' { Invoke-L2tpMenu }
        '5' { Invoke-WifiMenu }
        '6' { Invoke-HibernateMenu }
        'q' {
            if ($RebootReasons.Count) {
                Write-Status "Reboot required - you applied: $($RebootReasons -join ', ')" -Type Warn
                if (Read-YesNo 'Reboot now?') { Restart-Computer -Force }
            }
            return
        }
        'r' { Update-RdpPreview }
        default { }   # anything else just redraws (live statuses re-read every time)
    }
}

}
