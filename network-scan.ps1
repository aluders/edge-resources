# ==============================================================
# netscan.ps1 - Network scanner (Windows)
# Edge Integrated - Edge Tools
#
# Usage:
#   irm netscan.vcc.net | iex
#   & ([scriptblock]::Create((irm netscan.vcc.net))) -Network 10.1.0.0/24
#   & ([scriptblock]::Create((irm netscan.vcc.net))) -Timeout 500 -Verbose
#   & ([scriptblock]::Create((irm netscan.vcc.net))) -Ports '+3389'
#   & ([scriptblock]::Create((irm netscan.vcc.net))) -Limited
#   & ([scriptblock]::Create((irm netscan.vcc.net))) -Help
#
# Parameters (all optional):
#   -Interface  Use this adapter instead of auto-detect (must
#               match Get-NetAdapter InterfaceAlias)
#   -Network    Scan this subnet instead of the local interface's,
#               e.g. 10.1.0.0/24 (/16 max). Works without admin
#   -Timeout    ICMP ping timeout per host in milliseconds
#               (default 1000)
#   -Ports      Ports to scan, e.g. '3389 5900', or '+3389' to add
#               to the defaults. Keep the quotes
#   -Verbose    Extra progress for vendor lookups and a method
#               summary in the footer
#   -Limited    Skip the SendARP pass. MACs come only from the
#               neighbor cache, arp -a, and a light ping prime.
#               Quieter and slightly faster; more blank MACs for
#               silent hosts. Not required for standard-user runs,
#               those already work without this flag
#   -Help       Print usage and stop
#
# Notes:
#   Discovers every device on the local subnet using a layered
#   approach: ICMP ping sweep, ARP/neighbor cache, reverse DNS,
#   OUI vendor lookup, TCP port scan, mDNS, SSDP, and HTTP title
#   scraping, all running in parallel via PowerShell runspace
#   pools.
#
#   netscan.vcc.net serves this Windows script or the Mac one
#   automatically depending on how it's invoked (PowerShell irm
#   vs. curl/bash). Mac source:
#   https://github.com/aluders/edge-resources/blob/main/network-scan.sh
#
#   The version, default ports and ignored page titles are in
#   network-scan.shared; netscan.vcc.net fills them in. This file
#   does not run on its own.
#
#   Every MAC is looked up. If nothing is found and the address is
#   locally administered (randomized phone/tablet MACs), it is
#   labeled Private MAC.
#
#   Admin elevation is OPTIONAL. Ping, TCP scan, mDNS, SSDP, HTTP
#   titles, arp -a, SendARP, and LOCALAPPDATA caches all work as a
#   standard user. Elevation can improve MAC coverage when the
#   neighbor cache is empty. This script never flushes the ARP
#   cache (that *does* need admin).
#
#   Vendor cache lives at %LOCALAPPDATA%\EdgeTools\netscan\oui\ -
#   delete it to force a fresh lookup. Only successful API results
#   are cached, so transient failures are retried automatically on
#   the next run. Only the 3-byte OUI prefix is sent.
#
#   Device identity (mDNS/SSDP/HTTP title) is cached by MAC
#   address at %LOCALAPPDATA%\EdgeTools\netscan\devices\ and
#   survives IP changes between runs.
#
#   macvendors.com API is rate-limited; the script waits 1.5s
#   between uncached lookups. A /24 with 20 unique OUIs takes ~30s
#   on first run, then instant from cache on every subsequent run.
#
# Changelog:
# {{CHANGELOG}}
#
#   Before 3.0 this version had its own numbers:
#   2.2 - Only the first half of each MAC (the manufacturer prefix) is
#         sent to macvendors.com, same as the Mac version
#   2.1 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[!]/[x] messages, settings in one CONFIG
#         block. Errors and -Help no longer close the PowerShell
#         window under irm | iex (exit replaced with return; still
#         exits 1 on failure when run as a file). DEVICE heading
#         lines up with its column. Fixed the link to the Mac
#         script. Plain ASCII source
#   2.0 - Unicode symbols are now strings, not [char] ("[char] *
#         72" threw in Windows PowerShell 5.1 when run under
#         Windows Terminal). HTTP title scrape works on 5.1:
#         -SkipCertificateCheck only on PS 6+, temporary trust-all
#         cert callback on 5.1 (restored after).
#   1.9 - NIC auto-detect: prefer default route, keep vEthernet
#         when it is the only LAN, fall back to .NET
#         NetworkInterface if Get-NetIPAddress is empty (fixes "No
#         active network interface found" on Hyper-V/WSL).
#   1.8 - IEX-safe entry: no file-scope param() so `irm | iex` and
#         Invoke-EdgeTool work; flags parsed from $args into a
#         function.
#   1.7 - Unelevated header explanation restored (no Y/n prompt);
#         DEVICE column truncated to 24 characters; version shown
#         in run title.
#   1.6 - Standard-user mode: no admin required. Detects
#         elevation, UDP ARP prime to populate the neighbor cache
#         without privileges, SendARP / Get-NetNeighbor treated as
#         best-effort. New -Limited flag.
#   1.5 - Cache paths moved to %LOCALAPPDATA%\EdgeTools\netscan\
#   1.4 - Unicode symbol safety: auto-detects terminal capability
#         and falls back to ASCII in classic conhost; tightened
#         column widths to prevent line wrapping; IP column
#         changed from Blue to Cyan
#   1.3 - OUI vendor lookup via macvendors.com API with persistent
#         disk cache; removed hardcoded OUI table (was causing
#         wrong vendor assignments)
#   1.2 - 3-pass MAC resolution: Get-NetNeighbor + arp -a +
#         SendARP p/invoke
#   1.1 - RunspacePool ping sweep (parallel, much faster than
#         Start-Job)
#   1.0 - Initial PowerShell port from the Mac bash version
# ==============================================================

# Under irm | iex there's no script file, and exit would close the window
$RunFromFile = [bool]$MyInvocation.MyCommand.Path
$Outcome     = @{ Ok = $true }

# ---- CONFIG --------------------------------------------------
$ScriptVersion  = '{{VERSION}}'       # these three come from network-scan.shared
$DefaultPorts   = '{{PORTS}}'
$SkipTitles     = '{{SKIP_TITLES}}'
$DefaultTimeout = 1000        # Ping timeout per host (ms)
$ApiDelayMs     = 1500        # Wait between uncached vendor API calls
$CacheDir       = "$env:LOCALAPPDATA\EdgeTools\netscan\oui"
$DevCacheDir    = "$env:LOCALAPPDATA\EdgeTools\netscan\devices"
# --------------------------------------------------------------

if ($ScriptVersion -like '{{*') {
    Write-Host '[x] Run this from netscan.vcc.net, which fills in its settings:' -ForegroundColor Red
    Write-Host '    irm netscan.vcc.net | iex' -ForegroundColor Cyan
    if ($RunFromFile) { exit 1 }
    return
}

# File-scope param() is illegal under Invoke-Expression (irm | iex /
# Invoke-EdgeTool). Keep all parameters on the function below and bind
# flags from $args so both local files and remote iex work.
function Invoke-NetScan {
param(
    [string]$Interface = "",
    [string]$Network   = "",
    [int]   $Timeout   = $DefaultTimeout,
    [string]$Ports     = "",
    [switch]$Verbose,
    [switch]$Limited,
    [switch]$Help
)

# ---- Console encoding and symbols ----------------------------
# Force UTF-8 output so Unicode symbols render correctly in modern terminals.
# Old conhost.exe (classic PowerShell window) often can't render them even with
# UTF-8 set, so we detect capability and fall back to ASCII-safe alternatives.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$cp = [Console]::OutputEncoding.CodePage
# Unicode symbols work in Windows Terminal or VS Code; fall back to ASCII in classic conhost
$canUnicode = [bool]($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:ConEmuPID)
$SYM_OK  = if ($canUnicode) { [string][char]0x2713 } else { "OK" }     # check mark
$SYM_ARR = if ($canUnicode) { [string][char]0x25B6 } else { ">" }      # right-pointing triangle
$SYM_MID = if ($canUnicode) { " $([char]0x00B7) " } else { " | " }     # middle dot

# ---- Output --------------------------------------------------
function wh { param([string]$t,[string]$c="White",[switch]$n)
    if ($n) { Write-Host $t -ForegroundColor $c -NoNewline } else { Write-Host $t -ForegroundColor $c } }

function divider { Write-Host ('-' * 60) -ForegroundColor DarkCyan }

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
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

# ANSI dim prefix/suffix (works in Windows Terminal & modern conhost)
$DIM = [char]0x1b + "[2m"; $RST = [char]0x1b + "[0m"

# Helpers for inline ANSI-colored progress lines (no per-segment Write-Host overhead)
function phase { param([string]$label,[string]$rest)
    Write-Host -NoNewline ("${DIM}${label}${RST}${rest}") }

function phaseln { param([string]$label,[string]$rest)
    Write-Host ("${DIM}${label}${RST}${rest}") }

# ---- Elevation / standard-user mode --------------------------
function Test-IsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = [Security.Principal.WindowsPrincipal]$id
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}
$Elevated = Test-IsElevated
# -Limited forces the non-admin code path even in an elevated window
$UseSendARP = (-not $Limited)   # SendARP itself is user-mode; Limited skips the extra pass

# ---- Usage ---------------------------------------------------
if ($Help) {
    Write-Section "Network Scanner v$ScriptVersion"
    wh "Usage:  " White -n; wh ".\netscan.ps1 " Cyan -n
    wh "[-Interface NIC] [-Network CIDR] " Yellow -n; wh "[-Timeout MS] [-Ports LIST] [-Verbose] [-Limited] [-Help]" DarkGray
    Write-Host ""
    wh "  -Interface  " Cyan    -n; wh "Adapter name  " White -n; wh "(default: auto-detect)" DarkGray
    wh "  -Network    " Yellow  -n; wh "Subnet CIDR   " White -n; wh "(e.g. 10.1.0.0/24, /16 max)" DarkGray
    wh "  -Timeout    " Magenta -n; wh "Ping timeout  " White -n; wh "(ms, default: 1000)" DarkGray
    wh "  -Ports      " Green   -n; wh "Ports to scan " White -n; wh "('3389 5900', or '+3389' to add to the defaults)" DarkGray
    wh "  -Verbose    " DarkGray -n; wh "Show verbose lookup progress" DarkGray
    wh "  -Limited    " DarkGray -n; wh "Skip SendARP; MACs from cache + ping only" DarkGray
    wh "  -Help       " DarkGray -n; wh "Show this help message" DarkGray
    Write-Host ""
    wh "Admin rights are optional. Remote run:" DarkGray
    wh "    irm netscan.vcc.net | iex" Cyan
    divider; Write-Host ""; return
}

# ---- CIDR validation -----------------------------------------
function Test-CIDR ([string]$c) { $c -match '^\d{1,3}(\.\d{1,3}){3}/([0-9]|[12]\d|3[0-2])$' }
if ($Network -ne "" -and -not (Test-CIDR $Network)) {
    Write-Status 'fail' "Invalid CIDR '$Network'. Use e.g. 10.1.0.0/24"; return
}

# ---- Ports ---------------------------------------------------
$portText = if ($Ports -eq "") { $DefaultPorts }
            elseif ($Ports.StartsWith('+')) { "$DefaultPorts $Ports" }
            else { $Ports }
$ScanPorts = @()
foreach ($p in ($portText -split '[\s,+]+' | Where-Object { $_ })) {
    if ($p -notmatch '^\d{1,5}$' -or [int]$p -lt 1 -or [int]$p -gt 65535) {
        Write-Status 'fail' "Invalid port '$p'. Use numbers from 1 to 65535."; return
    }
    if ($ScanPorts -notcontains [int]$p) { $ScanPorts += [int]$p }
}
if ($ScanPorts.Count -eq 0) { Write-Status 'fail' 'No valid ports given.'; return }

# ---- IP math -------------------------------------------------
function ip2int ([string]$ip) {
    $p = $ip.Split('.')
    ([long]$p[0] -shl 24) -bor ([long]$p[1] -shl 16) -bor ([long]$p[2] -shl 8) -bor [long]$p[3]
}
function int2ip ([long]$n) {
    "{0}.{1}.{2}.{3}" -f (($n -shr 24)-band 255),(($n -shr 16)-band 255),(($n -shr 8)-band 255),($n -band 255)
}
function prefix2mask ([int]$p) {
    if ($p -eq 0) { return [long]0 }
    $m = [long]0; for ($b=0;$b -lt $p;$b++) { $m = ($m -shr 1) -bor [long]0x80000000 }; $m
}

# ---- OUI cache + vendor lookup -------------------------------
if (-not (Test-Path $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null }
function Get-Vendor ([string]$MAC) {
    $oui = ($MAC.ToUpper() -replace '[:\-]','').Substring(0,6)
    $cf = Join-Path $CacheDir "oui_$oui"
    # 1. Persistent disk cache - only trust non-empty results.
    #    Empty or missing = try the API again. No point keeping failures forever.
    if (Test-Path $cf) {
        $cached = (Get-Content $cf -Raw).Trim()
        if ($cached -ne "") { return $cached }
    }
    # Only the prefix is sent; the device-specific half stays here.
    $ouiQuery = $oui -replace '(..)(..)(..)', '$1:$2:$3'
    # 2. macvendors.com API - sole source of truth.
    #    Only write to cache on a real result so transient failures get retried next run.
    try {
        $r = Invoke-RestMethod -Uri "https://api.macvendors.com/$ouiQuery" -TimeoutSec 5 -ErrorAction Stop -Verbose:$false -InformationAction Ignore 4>$null 6>$null
        if ($r -and $r -notmatch "Not Found|errors|Too Many") {
            $v = $r.Substring(0,[Math]::Min(30,$r.Length)).Trim()
            Set-Content $cf $v -Encoding UTF8
            return $v
        }
    } catch {}
    # Nothing found and locally administered (bit 1 of the first octet):
    # a randomized phone/tablet address. Not cached.
    if ([Convert]::ToInt32($oui.Substring(0,2), 16) -band 0x02) { return "Private MAC" }
    return ""
}

# ---- SSDP ----------------------------------------------------
function Get-SSDPDevices {
    $results = @{}
    try {
        $msg   = "M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 3`r`nST: ssdp:all`r`n`r`n"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($msg)
        $udp   = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = 400
        $ep    = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse("239.255.255.250"), 1900)
        $udp.Send($bytes,$bytes.Length,$ep) | Out-Null
        $deadline = (Get-Date).AddSeconds(4); $seen = @{}; $locMap = @{}
        while ((Get-Date) -lt $deadline) {
            try {
                $rem  = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any,0)
                $data = $udp.Receive([ref]$rem); $ip = $rem.Address.ToString()
                if ($seen.ContainsKey($ip)) { continue }; $seen[$ip]=$true
                $txt  = [System.Text.Encoding]::UTF8.GetString($data)
                if ($txt -match "LOCATION:\s*(http[^\r\n]+)") { $locMap[$ip]=$Matches[1].Trim() }
            } catch {}
        }
        $udp.Close()
        foreach ($kv in $locMap.GetEnumerator()) {
            try {
                $xml = (Invoke-WebRequest -Uri $kv.Value -TimeoutSec 3 -UseBasicParsing).Content
                $label = ""
                if ($xml -match '<friendlyName>([^<]{2,60})</friendlyName>') { $label = $Matches[1].Trim() }
                elseif ($xml -match '<modelName>([^<]{2,60})</modelName>')   { $label = $Matches[1].Trim() }
                if ($label) {
                    $label = ($label -replace '\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}','').Trim()
                    $label = ($label -replace '\s*-?\s*RINCON[A-F0-9]+','').Trim()
                    $label = ($label -replace '^WPS\s+|\s+WPS\s*$','').Trim()
                    $label = $label.Substring(0,[Math]::Min(50,$label.Length))
                    if ($label) { $results[$kv.Key] = $label }
                }
            } catch {}
        }
    } catch {}
    return $results
}

# ---- mDNS multicast listener ---------------------------------
function Get-MDNSDevices ([string[]]$AliveIPs) {
    $results = @{}
    $services = @("_googlecast._tcp.local","_airplay._tcp.local","_raop._tcp.local",
        "_homekit._tcp.local","_ipp._tcp.local","_printer._tcp.local",
        "_device-info._tcp.local","_sonos._tcp.local","_http._tcp.local",
        "_ssh._tcp.local","_companion-link._tcp.local","_mediaremotetv._tcp.local",
        "_amzn-wplay._tcp.local","_hap._tcp.local")
    function Build-MDNSQuery ([string]$name) {
        $buf = New-Object System.Collections.Generic.List[byte]
        $buf.AddRange([byte[]](0,0,0,0,0,1,0,0,0,0,0,0))
        foreach ($lbl in ($name.TrimEnd('.') -split '\.')) {
            $enc = [System.Text.Encoding]::UTF8.GetBytes($lbl)
            $buf.Add([byte]$enc.Length); $buf.AddRange($enc)
        }
        $buf.Add(0); $buf.AddRange([byte[]](0,12,0,1)); return $buf.ToArray()
    }
    try {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = 300
        $udp.Client.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::Socket,
            [System.Net.Sockets.SocketOptionName]::ReuseAddress,$true)
        $udp.Client.Bind([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any,0))
        $mcast = [System.Net.IPAddress]::Parse("224.0.0.251")
        $udp.JoinMulticastGroup($mcast)
        foreach ($svc in $services) {
            try { $pkt=Build-MDNSQuery $svc; $udp.Send($pkt,$pkt.Length,[System.Net.IPEndPoint]::new($mcast,5353)) | Out-Null } catch {}
        }
        $deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline) {
            try {
                $rem=$([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any,0))
                $data=$udp.Receive([ref]$rem); $ip=$rem.Address.ToString()
                if ($AliveIPs -notcontains $ip -or $results.ContainsKey($ip)) { continue }
                $txt=[System.Text.Encoding]::UTF8.GetString($data)
                foreach ($m in [regex]::Matches($txt,'[A-Za-z][A-Za-z0-9 \-]{3,40}')) {
                    $v=$m.Value.Trim()
                    if ($v -notmatch '(?i)(local|tcp|udp|http|ipp|airplay|raop|cast|arpa)') { $results[$ip]=$v; break }
                }
            } catch {}
        }
        $udp.DropMulticastGroup($mcast); $udp.Close()
    } catch {}
    return $results
}

# ---- Network detection ---------------------------------------
$LocalIP=""; $LocalIface=""; $Prefix=24; $NetAddr=""; $MaskInt=[long]0; $Gateway="unknown"

function Get-IPv4Candidates {
    $list = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($nic in (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop)) {
            if (-not $nic.IPAddress) { continue }
            $list.Add([pscustomobject]@{
                IP        = $nic.IPAddress
                Prefix    = [int]$nic.PrefixLength
                Alias     = $nic.InterfaceAlias
                IfIndex   = $nic.InterfaceIndex
            })
        }
    } catch {}
    if ($list.Count -eq 0) {
        # NetTCPIP missing / empty - .NET works without admin or that module
        try {
            foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                if ($ni.OperationalStatus -ne 'Up') { continue }
                if ($ni.NetworkInterfaceType -eq 'Loopback') { continue }
                $ipprops = $ni.GetIPProperties()
                foreach ($uni in $ipprops.UnicastAddresses) {
                    if ($uni.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
                    $maskBytes = $uni.IPv4Mask.GetAddressBytes()
                    $maskInt = ([long]$maskBytes[0] -shl 24) -bor ([long]$maskBytes[1] -shl 16) -bor
                               ([long]$maskBytes[2] -shl 8) -bor [long]$maskBytes[3]
                    $pfx = 0; $bit = [long]0x80000000
                    while ($pfx -lt 32 -and ($maskInt -band $bit) -ne 0) { $pfx++; $bit = $bit -shr 1 }
                    $list.Add([pscustomobject]@{
                        IP      = $uni.Address.ToString()
                        Prefix  = $pfx
                        Alias   = $ni.Name
                        IfIndex = $ni.GetIPProperties().GetIPv4Properties().Index
                    })
                }
            }
        } catch {}
    }
    return $list
}

function Test-VirtualAlias ([string]$alias) {
    return [bool]($alias -match '(?i)(Loopback|isatap|Teredo|6to4|Bluetooth)')
}

if ($Network -ne "") {
    $parts=$Network -split '/'; $NetAddr=$parts[0]; $Prefix=[int]$parts[1]
    $MaskInt=prefix2mask $Prefix
    $NetInt=(ip2int $NetAddr) -band $MaskInt; $NetAddr=int2ip $NetInt   # 10.1.0.5/24 -> 10.1.0.0
    foreach ($nic in (Get-IPv4Candidates)) {
        $ni=ip2int $nic.IP; $nm=prefix2mask $nic.Prefix
        # This PC is on that network if either range contains the other. Only
        # the adapter is taken from it; the range stays as it was asked for.
        if (($NetInt -band $nm) -eq ($ni -band $nm) -or ($ni -band $MaskInt) -eq $NetInt) {
            $LocalIP=$nic.IP; $LocalIface=$nic.Alias; break
        }
    }
    if ($LocalIP -eq "") { $LocalIP="unknown"; $LocalIface="unknown" }
} else {
    $all = @(Get-IPv4Candidates)
    if ($Interface) {
        $all = @($all | Where-Object { $_.Alias -eq $Interface })
    }
    $real = @($all | Where-Object {
        $_.IP -notmatch '^(127\.|169\.254\.)' -and -not (Test-VirtualAlias $_.Alias)
    })
    # Prefer a physical-looking NIC; keep vEthernet if that is all Windows has
    # (Hyper-V Default Switch / external vSwitch / WSL often IS the LAN).
    $preferred = @($real | Where-Object { $_.Alias -notmatch '(?i)vEthernet' })
    if ($preferred.Count -eq 0) { $preferred = $real }

    $best = $null
    $gwMatch = $null
    try {
        $routes = @(Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction Stop |
            Sort-Object RouteMetric)
        foreach ($r in $routes) {
            $hit = $preferred | Where-Object { $_.Alias -eq $r.InterfaceAlias } | Select-Object -First 1
            if ($hit) { $best = $hit; $gwMatch = $r.NextHop; break }
        }
    } catch {}
    if (-not $best) { $best = $preferred | Select-Object -First 1 }

    if (-not $best) {
        Write-Status 'fail' 'No active network interface found.'
        if ($all.Count -gt 0) {
            wh "    Seen:" DarkGray
            foreach ($n in $all) { wh ("      {0,-16}  {1}" -f $n.IP, $n.Alias) DarkGray }
            wh "    Workaround: pass the subnet explicitly:" DarkGray
            wh "        -Network 192.168.1.0/24" Cyan
        } else {
            wh "    Get-NetIPAddress returned nothing. Check that the NIC has an IPv4 address." DarkGray
        }
        return
    }
    $LocalIP=$best.IP; $LocalIface=$best.Alias
    $Prefix=$best.Prefix
    if ($Prefix -eq 32) { $Prefix=24 }   # point-to-point adapter: assume /24
    $MaskInt=prefix2mask $Prefix
    $NetInt=(ip2int $LocalIP) -band $MaskInt; $NetAddr=int2ip $NetInt
    if ($gwMatch) {
        $Gateway = $gwMatch
    } else {
        $gw=Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceAlias -eq $LocalIface } | Sort-Object RouteMetric | Select-Object -First 1
        if ($gw) { $Gateway=$gw.NextHop }
    }
}
$NetInt   = ip2int $NetAddr
$BcastInt = $NetInt -bor ((-bnot $MaskInt) -band 0xFFFFFFFFL)
$Subnet   = "$NetAddr/$Prefix"
if ($Prefix -lt 16) {
    Write-Status 'fail' "$Subnet is too large to sweep (/16 maximum). Use -Network with a smaller range."; return
}
if ($Prefix -ge 31) { Write-Status 'fail' "$Subnet has no host addresses to scan."; return }
$AllIPs   = @(); for ($h=$NetInt+1; $h -lt $BcastInt; $h++) { $AllIPs += int2ip $h }
$Total    = $AllIPs.Count

# ---- Header --------------------------------------------------
Write-Section "Network Scanner v$ScriptVersion"
wh "Interface:  " White -n; wh $LocalIface Cyan
wh "Local IP:   " White -n; wh $LocalIP    Cyan
wh "Gateway:    " White -n; wh $Gateway    Cyan
wh "Scanning:   " White -n; wh $Subnet     Cyan
wh "Ports:      " White -n; wh ($ScanPorts -join " ") Cyan
wh "Engine:     " White -n; wh "ping + ARP + TCP connect" Cyan
wh "Timeout:    " White -n; wh "${Timeout}ms per host" Cyan
wh "Privileges: " White -n
if ($Elevated -and -not $Limited) {
    wh "elevated" Green
} elseif ($Limited) {
    wh "limited (SendARP skipped)" Yellow
} else {
    wh "standard user" Yellow
}
if (-not $Elevated) {
    wh "Admin is not required, however MAC addresses may be missing for hosts" DarkGray
    wh "that never ARP'd this PC. UDP prime + SendARP will still run." DarkGray
}
divider

# ---- Temp dir + cleanup trap ---------------------------------
$TmpDir = Join-Path $env:TEMP "netscan_$PID"
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

# ---- Phase 1: Ping sweep -------------------------------------
# RunspacePool, all hosts in parallel
phase "Phase 1/7 - Ping sweep:" ("   ${DIM}0${RST}/$Total probed  " + "${DIM}0${RST} alive`r")
$PingScript = {
    param([string]$ip,[int]$timeout)
    $p = New-Object System.Net.NetworkInformation.Ping
    try { if ($p.Send($ip,$timeout).Status -eq 'Success') { return $ip } } catch {}
    return $null
}
# Cap concurrency at 256 to avoid socket exhaustion; /24 = 254 hosts fits perfectly
$concurrency = [Math]::Min($Total, 256)
$Pool = [RunspaceFactory]::CreateRunspacePool(1, $concurrency)
$Pool.Open()
$Handles = [System.Collections.Generic.List[hashtable]]::new()
foreach ($ip in $AllIPs) {
    $ps = [PowerShell]::Create(); $ps.RunspacePool = $Pool
    $ps.AddScript($PingScript).AddArgument($ip).AddArgument($Timeout) | Out-Null
    $Handles.Add(@{ PS=$ps; AR=$ps.BeginInvoke(); Collected=$false })
}
$AliveIPs = [System.Collections.Generic.List[string]]::new()
while ($true) {
    $done = 0
    foreach ($h in $Handles) {
        if ($h.AR.IsCompleted) {
            $done++
            if (-not $h.Collected) {
                $h.Collected = $true
                $r = $h.PS.EndInvoke($h.AR)
                if ($r) { $AliveIPs.Add([string]$r) }
                $h.PS.Dispose()
            }
        }
    }
    $alive = $AliveIPs.Count
    Write-Host -NoNewline ("${DIM}Phase 1/7 - Ping sweep:${RST}   " +
        [char]0x1b+"[36m${done}"+[char]0x1b+"[0m/$Total probed  " +
        [char]0x1b+"[32m${alive}"+[char]0x1b+"[0m alive`r")
    if ($done -ge $Total) { break }
    Start-Sleep -Milliseconds 80
}
$Pool.Close(); $Pool.Dispose()
$pingAlive = $AliveIPs.Count
phaseln "Phase 1/7 - Ping sweep:" ("   " +
    [char]0x1b+"[36m${Total}"+[char]0x1b+"[0m/$Total probed  " +
    [char]0x1b+"[32m${pingAlive}"+[char]0x1b+"[0m alive $SYM_OK                    ")

# ---- UDP ARP prime -------------------------------------------
# User-mode; forces Windows to ARP before we read the cache.
# Sending a 1-byte UDP datagram to port 1 does not need admin. The stack still
# issues ARP to deliver it, which fills Get-NetNeighbor / arp -a.
try {
    $udpPrime = New-Object System.Net.Sockets.UdpClient
    $udpPrime.Client.SendTimeout = 1
    $primeBytes = [byte[]](0)
    $primeTargets = if ($AliveIPs.Count -gt 0) { $AliveIPs } else { $AllIPs }
    foreach ($ip in $primeTargets) {
        try { [void]$udpPrime.Send($primeBytes, 1, $ip, 1) } catch {}
    }
    $udpPrime.Close()
    Start-Sleep -Milliseconds 200
} catch {}

# ---- Phase 2: ARP cache --------------------------------------
# Picks up devices that silently block ICMP
phase "Phase 2/7 - ARP cache:" "    checking...`r"
$arpNew = 0
foreach ($line in (arp -a 2>$null)) {
    if ($line -match '^\s+(\d+\.\d+\.\d+\.\d+)\s+([0-9a-f]{2}(-[0-9a-f]{2}){5})\s+dynamic') {
        $aip = $Matches[1]
        if ($aip -match '\.255$') { continue }
        $ai = ip2int $aip
        if (($ai -band $MaskInt) -ne $NetInt -or $ai -le $NetInt -or $ai -ge $BcastInt) { continue }
        if (-not $AliveIPs.Contains($aip)) { $AliveIPs.Add($aip); $arpNew++ }
    }
}
$AliveIPs = [System.Collections.Generic.List[string]]($AliveIPs | Sort-Object { [System.Version]$_ })
$TotalFound = $AliveIPs.Count
phaseln "Phase 2/7 - ARP cache:" ("    " + [char]0x1b+"[32m+${arpNew}"+[char]0x1b+"[0m additional device(s) found $SYM_OK          ")
if ($TotalFound -eq 0) {
    Write-Host ""; Write-Status 'warn' "No devices found on $Subnet."
    divider; Write-Host ""; Remove-Item $TmpDir -Recurse -Force -ErrorAction SilentlyContinue; return
}

# ---- Phase 3: Reverse DNS ------------------------------------
# Parallel runspaces
phase "Phase 3/7 - Hostnames:" "    resolving ${TotalFound} host(s)...`r"
$DnsScript  = { param([string]$ip); try { [System.Net.Dns]::GetHostEntry($ip).HostName } catch { "" } }
$Pool2 = [RunspaceFactory]::CreateRunspacePool(1,[Math]::Min($TotalFound,64)); $Pool2.Open()
$DnsH  = [System.Collections.Generic.List[hashtable]]::new()
foreach ($ip in $AliveIPs) {
    $ps=[PowerShell]::Create(); $ps.RunspacePool=$Pool2
    $ps.AddScript($DnsScript).AddArgument($ip) | Out-Null
    $DnsH.Add(@{PS=$ps;AR=$ps.BeginInvoke();IP=$ip})
}
$hostMap = @{}
# Seed local machine hostname directly - DNS lookup of own IP can fail or return FQDN noise
if ($LocalIP -ne "unknown") { $hostMap[$LocalIP] = $env:COMPUTERNAME }
foreach ($h in $DnsH) { $r=$h.PS.EndInvoke($h.AR); if ($r) { $hostMap[$h.IP]=[string]$r }; $h.PS.Dispose() }
$Pool2.Close(); $Pool2.Dispose()
phaseln "Phase 3/7 - Hostnames:" "    done $SYM_OK                                    "

# ---- Phase 4: MAC addresses + OUI vendor lookup --------------
phase "Phase 4/7 - Vendors:" "      resolving MACs...`r"
$macMap = @{}; $vendorMap = @{}; $seenOUIs = @{}
# Inject local machine's own MAC directly from the adapter.
# The local IP never appears in the ARP table (ARP only resolves other machines).
$localAdapter = Get-NetAdapter -ErrorAction SilentlyContinue |
    Where-Object { $_.Status -eq 'Up' -and $_.InterfaceAlias -eq $LocalIface } |
    Select-Object -First 1
if (-not $localAdapter) {
    $localAdapter = Get-NetAdapter -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -eq 'Up' -and $_.InterfaceAlias -notmatch '(?i)(vEthernet|Loopback|isatap|Teredo|6to4)' } |
        Select-Object -First 1
}
if ($localAdapter -and $LocalIP -ne "unknown") {
    $localMac = $localAdapter.MacAddress.ToUpper() -replace '-',':'
    $macMap[$LocalIP] = $localMac
    $localOui = ($localMac -replace ':','').Substring(0,6)
    if (-not $seenOUIs.ContainsKey($localOui)) { $seenOUIs[$localOui] = $localMac }
}

# ---- ARP resolution ------------------------------------------
# Three passes for maximum coverage:
#
# Pass 1: Read the existing ARP cache (instant, catches most devices)
# Pass 2: For any IP still missing a MAC, SendARP() via iphlpapi.dll
#          (user-mode; no admin). Skipped when -Limited is set.
# Pass 3: For any IP still missing, directed ping + re-read ARP
# Build a MAC lookup from all available sources into a single hashtable
function Get-NeighborMACs {
    $found = @{}
    # Source 1: Get-NetNeighbor - native PS cmdlet, queries the Windows neighbor cache directly
    try {
        Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.State -ne 'Unreachable' -and $_.State -ne 'Incomplete' -and $_.LinkLayerAddress -match '^[0-9A-F]{2}(-[0-9A-F]{2}){5}$' } |
            ForEach-Object { $found[$_.IPAddress] = $_.LinkLayerAddress.ToUpper() -replace '-',':' }
    } catch {}
    # Source 2: arp -a - covers any entries not in the PS neighbor cache
    try {
        foreach ($line in (arp -a 2>$null)) {
            if ($line -match '^\s+(\d+\.\d+\.\d+\.\d+)\s+([0-9a-f]{2}(-[0-9a-f]{2}){5})') {
                $ip = $Matches[1]
                if (-not $found.ContainsKey($ip)) { $found[$ip] = $Matches[2].ToUpper() -replace '-',':' }
            }
        }
    } catch {}
    return $found
}
# SendARP p/invoke - direct wire-level ARP, bypasses cache entirely (user-mode)
Add-Type -ErrorAction SilentlyContinue -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Net {
    public class IpHlpApi {
        [DllImport("iphlpapi.dll", ExactSpelling=true)]
        public static extern int SendARP(int destIP, int srcIP, byte[] macAddr, ref int macAddrLen);
    }
}
'@
function Invoke-SendARP ([string]$IP) {
    try {
        $bytes  = [System.Net.IPAddress]::Parse($IP).GetAddressBytes()
        $destIP = [BitConverter]::ToInt32($bytes, 0)
        $mac    = New-Object byte[] 6
        $len    = 6
        if ([Net.IpHlpApi]::SendARP($destIP, 0, $mac, [ref]$len) -eq 0 -and
            ($mac | Measure-Object -Sum).Sum -gt 0) {
            return ($mac | ForEach-Object { $_.ToString('X2') }) -join ':'
        }
    } catch {}
    return $null
}
# Pass 1 - neighbor cache + arp -a (catches ~95% instantly)
$neighbors = Get-NeighborMACs
$need = [System.Collections.Generic.List[string]]::new()
foreach ($ip in $AliveIPs) {
    if ($ip -eq $LocalIP) { continue }
    if ($neighbors.ContainsKey($ip)) { $macMap[$ip] = $neighbors[$ip] } else { $need.Add($ip) }
}
# Pass 2 - SendARP directly on anything still missing (parallel, no cache involved)
# User-mode API; skipped only when -Limited is set.
if ($UseSendARP -and $need.Count -gt 0) {
    $SendARPScript = {
        param([string]$ip)
        Add-Type -ErrorAction SilentlyContinue -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Net {
    public class IpHlpApi {
        [DllImport("iphlpapi.dll", ExactSpelling=true)]
        public static extern int SendARP(int destIP, int srcIP, byte[] macAddr, ref int macAddrLen);
    }
}
'@
        try {
            $bytes  = [System.Net.IPAddress]::Parse($ip).GetAddressBytes()
            $destIP = [BitConverter]::ToInt32($bytes, 0)
            $mac    = New-Object byte[] 6; $len = 6
            if ([Net.IpHlpApi]::SendARP($destIP, 0, $mac, [ref]$len) -eq 0 -and
                ($mac | Measure-Object -Sum).Sum -gt 0) {
                return ($mac | ForEach-Object { $_.ToString('X2') }) -join ':'
            }
        } catch {}
        return $null
    }
    $Pool0 = [RunspaceFactory]::CreateRunspacePool(1, [Math]::Min($need.Count, 32)); $Pool0.Open()
    $ArpH  = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($ip in $need) {
        $ps = [PowerShell]::Create(); $ps.RunspacePool = $Pool0
        $ps.AddScript($SendARPScript).AddArgument($ip) | Out-Null
        $ArpH.Add(@{PS=$ps; AR=$ps.BeginInvoke(); IP=$ip})
    }
    foreach ($h in $ArpH) {
        $r = $h.PS.EndInvoke($h.AR)
        if ($r) { $macMap[$h.IP] = [string]$r }
        $h.PS.Dispose()
    }
    $Pool0.Close(); $Pool0.Dispose()
    # Pass 3 - ping any that SendARP still missed, then re-read neighbor cache
    $still = [System.Collections.Generic.List[string]]::new()
    foreach ($ip in $need) { if (-not $macMap.ContainsKey($ip)) { $still.Add($ip) } }
    if ($still.Count -gt 0) {
        foreach ($ip in $still) { ping $ip -n 2 -w 300 2>$null | Out-Null }
        $neighbors2 = Get-NeighborMACs
        foreach ($ip in $still) {
            if ($neighbors2.ContainsKey($ip)) { $macMap[$ip] = $neighbors2[$ip] }
        }
    }
} elseif ($need.Count -gt 0) {
    # Limited mode: ping-prime + re-read cache only
    foreach ($ip in $need) { ping $ip -n 1 -w 300 2>$null | Out-Null }
    $neighbors2 = Get-NeighborMACs
    foreach ($ip in $need) {
        if ($neighbors2.ContainsKey($ip)) { $macMap[$ip] = $neighbors2[$ip] }
    }
}
# Build seenOUIs from everything we found
foreach ($ip in $AliveIPs) {
    if (-not $macMap.ContainsKey($ip)) { continue }
    $raw = $macMap[$ip]
    $oui = ($raw -replace ':','').Substring(0,6)
    if (-not $seenOUIs.ContainsKey($oui)) { $seenOUIs[$oui] = $raw }
}
$ouiIdx=0; $ouiTotal=$seenOUIs.Count
foreach ($kv in $seenOUIs.GetEnumerator()) {
    $ouiIdx++
    $cacheFile = Join-Path $CacheDir "oui_$($kv.Key)"
    $isCached  = Test-Path $cacheFile
    if ($Verbose) {
        $tag = if ($isCached) { "${DIM}$($kv.Key) cached${RST}" }
               else           { [char]0x1b+"[33m$($kv.Key) looking up..."+[char]0x1b+"[0m" }
        phaseln "Phase 4/7 - Vendors:" ("      " + [char]0x1b+"[36m${ouiIdx}"+[char]0x1b+"[0m/${ouiTotal} ${tag}")
    } else {
        phase "Phase 4/7 - Vendors:" ("      " + [char]0x1b+"[36m${ouiIdx}"+[char]0x1b+"[0m/${ouiTotal} vendors...                 `r")
    }
    $v = Get-Vendor $kv.Value; $vendorMap[$kv.Key]=$v
    # No sleep for cached results - only rate-limit real API calls
    if (-not $isCached) { Start-Sleep -Milliseconds $ApiDelayMs }
}
phaseln "Phase 4/7 - Vendors:" "      ${ouiTotal} unique OUI(s) resolved $SYM_OK              "

# ---- Phase 5: Port scan + mDNS + SSDP ------------------------
# All in parallel
phase "Phase 5/7 - Port scan + mDNS + SSDP:" "  running...`r"
$PortScript = {
    param([string]$ip,[int[]]$ports)
    $open=@()
    foreach ($port in $ports) {
        try {
            $tcp=[System.Net.Sockets.TcpClient]::new()
            $c=$tcp.BeginConnect($ip,$port,$null,$null)
            if ($c.AsyncWaitHandle.WaitOne(500,$false) -and $tcp.Connected) { $open+=$port }
            try { $tcp.Close() } catch {}
        } catch {}
    }
    return ($open -join " ")
}
$Pool3=[RunspaceFactory]::CreateRunspacePool(1,[Math]::Min($TotalFound,64)); $Pool3.Open()
$PortH=[System.Collections.Generic.List[hashtable]]::new()
foreach ($ip in $AliveIPs) {
    $ps=[PowerShell]::Create(); $ps.RunspacePool=$Pool3
    $ps.AddScript($PortScript).AddArgument($ip).AddArgument($ScanPorts) | Out-Null
    $PortH.Add(@{PS=$ps;AR=$ps.BeginInvoke();IP=$ip})
}
# mDNS + SSDP run concurrently while port scan is in-flight
$ssdpMap = Get-SSDPDevices
$mdnsMap = Get-MDNSDevices ($AliveIPs.ToArray())
$portMap=@{}
foreach ($h in $PortH) { $r=$h.PS.EndInvoke($h.AR); if ($r) { $portMap[$h.IP]=[string]$r }; $h.PS.Dispose() }
$Pool3.Close(); $Pool3.Dispose()
$portsWithData=($portMap.Values | Where-Object { $_ -ne "" }).Count
phaseln "Phase 5/7 - Port scan + mDNS + SSDP:" ("  done $SYM_OK  (${portsWithData} ports$SYM_MID $($mdnsMap.Count) mDNS$SYM_MID $($ssdpMap.Count) SSDP)   ")

# ---- Phase 6: HTTP title scrape ------------------------------
# Parallel
phase "Phase 6/7 - HTTP titles:" "   scraping web interfaces...`r"
$HttpScript = {
    param([string]$ip,[string]$ports,[string]$skip)
    foreach ($cp in @(@{s="http";p=80},@{s="https";p=443},@{s="http";p=8080},@{s="https";p=8443})) {
        if ($ports -notmatch "(^| )$($cp.p)( |`$)") { continue }
        try {
            $iwr = @{
                Uri                = "$($cp.s)://${ip}:$($cp.p)/"
                TimeoutSec         = 4
                UseBasicParsing    = $true
                UserAgent          = "Mozilla/5.0"
                MaximumRedirection = 3
                ErrorAction        = 'Stop'
            }
            # -SkipCertificateCheck only exists in PS 6+. On 5.1 it made every
            # request throw; the trust-all callback set before Phase 6 covers it.
            if ($PSVersionTable.PSVersion.Major -ge 6) { $iwr.SkipCertificateCheck = $true }
            $r=Invoke-WebRequest @iwr
            if ($r.StatusCode -lt 400 -and $r.Content -match '<title[^>]*>([^<]{2,80})</title>') {
                $t=($Matches[1].Trim() -replace '\s+',' ')
                if ($t.Length -gt 3 -and $t -notmatch "(?i)($skip)") {
                    return $t.Substring(0,[Math]::Min(40,$t.Length))
                }
            }
        } catch {}
    }
    return ""
}
# Windows PowerShell 5.1: no -SkipCertificateCheck, so accept self-signed
# device certs via a compiled callback (a scriptblock callback fails on the
# runspace threads). It's process-wide, so the old values are restored after.
$prevCertCb = $null; $prevProto = $null
if ($PSVersionTable.PSVersion.Major -lt 6) {
    if (-not ('NetScanTrustAll' -as [type])) {
        Add-Type -TypeDefinition @'
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public static class NetScanTrustAll {
    public static bool Validate(object s, X509Certificate c, X509Chain ch, SslPolicyErrors e) { return true; }
    public static RemoteCertificateValidationCallback Callback {
        get { return new RemoteCertificateValidationCallback(Validate); }
    }
}
'@
    }
    $prevCertCb = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
    $prevProto  = [System.Net.ServicePointManager]::SecurityProtocol
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = [NetScanTrustAll]::Callback
    [System.Net.ServicePointManager]::SecurityProtocol =
        [System.Net.SecurityProtocolType]::Tls12 -bor
        [System.Net.SecurityProtocolType]::Tls11 -bor
        [System.Net.SecurityProtocolType]::Tls
}
$Pool4=[RunspaceFactory]::CreateRunspacePool(1,[Math]::Min($TotalFound,32)); $Pool4.Open()
$HttpH=[System.Collections.Generic.List[hashtable]]::new()
foreach ($ip in $AliveIPs) {
    $ps=[PowerShell]::Create(); $ps.RunspacePool=$Pool4
    $ipPorts = if ($portMap.ContainsKey($ip)) { $portMap[$ip] } else { "" }
    $ps.AddScript($HttpScript).AddArgument($ip).AddArgument($ipPorts).AddArgument($SkipTitles) | Out-Null
    $HttpH.Add(@{PS=$ps;AR=$ps.BeginInvoke();IP=$ip})
}
$titleMap=@{}
foreach ($h in $HttpH) { $r=$h.PS.EndInvoke($h.AR); if ($r) { $titleMap[$h.IP]=[string]$r }; $h.PS.Dispose() }
$Pool4.Close(); $Pool4.Dispose()
if ($PSVersionTable.PSVersion.Major -lt 6) {
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $prevCertCb
    [System.Net.ServicePointManager]::SecurityProtocol = $prevProto
}
$httpCount=($titleMap.Values | Where-Object { $_ -ne "" }).Count
phaseln "Phase 6/7 - HTTP titles:" "   done $SYM_OK  (${httpCount} title(s) found)                    "

# ---- Phase 7: Device identity merge --------------------------
# MDNS > SSDP > HTTP title, cached by MAC
phase "Phase 7/7 - Device identity:" "  merging...`r"
if (-not (Test-Path $DevCacheDir)) { New-Item -ItemType Directory $DevCacheDir -Force | Out-Null }
$deviceMap=@{}
foreach ($ip in $AliveIPs) {
    $winner=""
    if ($mdnsMap.ContainsKey($ip))      { $winner=$mdnsMap[$ip] }
    elseif ($ssdpMap.ContainsKey($ip))  { $winner=$ssdpMap[$ip] }
    elseif ($titleMap.ContainsKey($ip)) { $winner=$titleMap[$ip] }
    if (-not $macMap.ContainsKey($ip)) {
        # No MAC (VPN or routed host): show this scan's result, skip the cache
        if ($winner -ne "") { $deviceMap[$ip]=$winner }
        continue
    }
    $macKey=$macMap[$ip] -replace ':','-'
    $cf=Join-Path $DevCacheDir "device_$macKey"
    $cached=if (Test-Path $cf) { (Get-Content $cf -Raw).Trim() } else { "" }
    if ($winner -ne "") {
        if ($winner.Length -ge $cached.Length) { Set-Content $cf $winner -Encoding UTF8; $deviceMap[$ip]=$winner }
        else { $deviceMap[$ip]=$cached }
    } elseif ($cached -ne "") { $deviceMap[$ip]=$cached }
}
$devCount=$deviceMap.Count
phaseln "Phase 7/7 - Device identity:" "  done $SYM_OK  (${devCount} device(s) identified)               "

# ---- Results table -------------------------------------------
Write-Host ""; divider
$portCol = 16
foreach ($v in $portMap.Values) { if ($v.Length + 1 -gt $portCol) { $portCol = $v.Length + 1 } }
# Column headers - match bash layout
Write-Host -NoNewline "  "
Write-Host -NoNewline ("{0,-15}" -f "IP ADDRESS") -ForegroundColor Cyan
Write-Host -NoNewline "  "
Write-Host -NoNewline ("{0,-17}" -f "MAC ADDRESS") -ForegroundColor Magenta
Write-Host -NoNewline "  "
Write-Host -NoNewline ("{0,-16}" -f "VENDOR")     -ForegroundColor Yellow
Write-Host -NoNewline "  "
Write-Host -NoNewline ("{0,-18}" -f "HOSTNAME")   -ForegroundColor White
Write-Host -NoNewline "  "
Write-Host -NoNewline "OPEN PORTS".PadRight($portCol) -ForegroundColor White
Write-Host -NoNewline "  "
Write-Host            "DEVICE"                      -ForegroundColor White
Write-Host ""
foreach ($ip in $AliveIPs) {
    if ($ip -match '\.255$') { continue }
    $mac    = if ($macMap.ContainsKey($ip))    { $macMap[$ip] }    else { [string][char]0x2014 }
    $oui    = if ($mac -ne [char]0x2014) { ($mac -replace ':','').Substring(0,6) } else { "" }
    $vendor = if ($oui -and $vendorMap.ContainsKey($oui)) { $vendorMap[$oui] } else { "" }
    $hn     = if ($hostMap.ContainsKey($ip))   { $hostMap[$ip] }   else { "" }
    $ports  = if ($portMap.ContainsKey($ip))   { $portMap[$ip] }   else { "" }
    $device = if ($deviceMap.ContainsKey($ip)) { $deviceMap[$ip] } else { "" }
    if ($device.Length -gt 24) { $device = $device.Substring(0,24) }
    # Arrow for local machine (red), spaces otherwise
    if ($ip -eq $LocalIP) { wh "$SYM_ARR " Red -n } else { Write-Host -NoNewline "  " }
    # IP - cyan
    Write-Host -NoNewline ("{0,-15}" -f $ip) -ForegroundColor Cyan
    Write-Host -NoNewline "  "
    # MAC - magenta/purple
    Write-Host -NoNewline ("{0,-17}" -f $mac) -ForegroundColor Magenta
    Write-Host -NoNewline "  "
    # Vendor - yellow or dim
    $vs = if ($vendor) { $vendor.Substring(0,[Math]::Min(16,$vendor.Length)) } else { "" }
    Write-Host -NoNewline ("{0,-16}" -f $vs) -ForegroundColor $(if ($vendor -and $vendor -ne "Private MAC") { "Yellow" } else { "DarkGray" })
    Write-Host -NoNewline "  "
    # Hostname - white or dim
    $hs = if ($hn) { $hn.Substring(0,[Math]::Min(18,$hn.Length)) } else { "" }
    Write-Host -NoNewline ("{0,-18}" -f $hs) -ForegroundColor $(if ($hn) { "White" } else { "DarkGray" })
    Write-Host -NoNewline "  "
    # Open ports - green numbers with manual padding to keep DEVICE column aligned
    if ($ports) {
        $visible = 0
        foreach ($pn in ($ports -split ' ' | Where-Object { $_ })) {
            Write-Host -NoNewline $pn -ForegroundColor Green
            Write-Host -NoNewline " "
            $visible += $pn.Length + 1
        }
        $pad = $portCol - $visible; if ($pad -gt 0) { Write-Host -NoNewline (" " * $pad) }
    } else {
        Write-Host -NoNewline (" " * $portCol)
    }
    Write-Host -NoNewline "  "
    # Device name - dim (DarkGray)
    Write-Host $device -ForegroundColor DarkGray
}

# ---- Footer --------------------------------------------------
Write-Host ""; Write-Host ""
Write-Status 'ok' "Scan complete: $TotalFound device(s) on $Subnet"
if (-not $Elevated) {
    Write-Host "Ran without elevation. Missing MACs are expected for silent hosts." -ForegroundColor DarkGray
}
if ($Verbose) {
    Write-Host ""
    wh "Methods: ICMP ping sweep$SYM_MID ARP cache$SYM_MID UDP prime$SYM_MID reverse DNS$SYM_MID macvendors.com API (cached)$SYM_MID TCP connect$SYM_MID HTTP title$SYM_MID mDNS$SYM_MID SSDP" DarkGray
    if ($UseSendARP) { wh "MAC extra: SendARP (iphlpapi, user-mode)" DarkGray }
    else { wh "MAC extra: skipped (-Limited)" DarkGray }
    wh "Ports scanned: $($ScanPorts -join ', ')" DarkGray
    wh "Privileges: $(if ($Elevated) {'elevated'} else {'standard user'})" DarkGray
}
divider; Write-Host ""
Remove-Item $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

function Convert-NetScanArgs {
    param([object[]]$List)
    $p = @{}
    if (-not $List) { return $p }
    for ($i = 0; $i -lt $List.Count; $i++) {
        $t = [string]$List[$i]
        switch -Regex ($t) {
            '^-Interface:(.+)$' { $p.Interface = $Matches[1]; continue }
            '^-Network:(.+)$'   { $p.Network   = $Matches[1]; continue }
            '^-Timeout:(.+)$'   { $p.Timeout   = [int]$Matches[1]; continue }
            '^-Ports:(.+)$'     { $p.Ports     = $Matches[1]; continue }
            '^-Interface:?$'      { if ($i+1 -lt $List.Count) { $p.Interface = [string]$List[++$i] }; continue }
            '^-Network:?$'        { if ($i+1 -lt $List.Count) { $p.Network   = [string]$List[++$i] }; continue }
            '^-Timeout:?$'        { if ($i+1 -lt $List.Count) { $p.Timeout   = [int]$List[++$i] }; continue }
            '^-Ports:?$'          { if ($i+1 -lt $List.Count) { $p.Ports     = [string]$List[++$i] }; continue }
            '^-Verbose$'        { $p.Verbose = $true; continue }
            '^-Limited$'        { $p.Limited = $true; continue }
            '^-Help$'           { $p.Help    = $true; continue }
        }
    }
    return $p
}

$script:NetScanBound = Convert-NetScanArgs $args
Invoke-NetScan @script:NetScanBound

if ($RunFromFile -and -not $Outcome.Ok) { exit 1 }
