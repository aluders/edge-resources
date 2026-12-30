# ==============================================================
# dnssec.ps1 - DNSSEC status report
# Edge Integrated - Edge Tools
#
# Usage:
#   irm dnssec.vcc.net | iex
#
# Notes:
#   Checks a domain's DNSSEC chain from the outside and reports
#   a plain verdict. All lookups go through a validating DoH
#   resolver (JSON API) so the AD flag is visible - something
#   Resolve-DnsName doesn't expose.
#
#   Checks:
#     - Registrar (RDAP) and nameservers
#     - DS record at the parent registry
#     - DNSKEY set published by the zone (KSK/ZSK, key tags)
#     - RRSIG signatures on the zone's SOA
#     - DS key tag matches a published KSK
#     - Validation (AD flag) and SERVFAIL vs checking-disabled
#
#   Verdicts:
#     SECURE      DS + DNSKEY + validates
#     NOT ACTIVE  Zone signed, no DS at registry yet
#     UNSIGNED    DNSSEC off - nothing broken
#     BROKEN      Fails validation (stale/mismatched DS, etc.)
#
#   Subdomains are walked up to their zone apex automatically.
#
# Changelog:
#   1.5 - Bars and menus keep their colors on Mac and Linux terminals
#         whose theme remaps DarkCyan or White
#   1.4 - RDAP: .com/.net query Verisign directly, 5s timeout with
#         one retry, failure reason shown
#   1.3 - Headers match netscan/wu-toolkit: DarkCyan bars, Cyan title
#   1.2 - Fix RRSIG false negative: single-record results lost .Count
#         on PS 5.1; revert 1.1 Google lookup (Cloudflare was fine)
#   1.1 - RRSIG check queries dns.google (Cloudflare JSON omits RRSIGs)
#   1.0 - Initial release
# ==============================================================

# ---- CONFIG --------------------------------------------------
$ScriptVersion  = '1.5'
$DohUrl         = 'https://cloudflare-dns.com/dns-query'  # Validating DoH JSON resolver
$ResolverName   = '1.1.1.1'                               # Label shown in output
$RdapUrl        = 'https://rdap.org/domain/'              # Registrar lookup (RDAP bootstrap)
$RdapDirect     = @{                                      # TLDs queried at the registry directly
    com = 'https://rdap.verisign.com/com/v1/domain/'
    net = 'https://rdap.verisign.com/net/v1/domain/'
}
$RdapTimeoutSec = 5                                       # Per attempt
$RdapRetries    = 1                                       # Extra attempts after the first
$TimeoutSec     = 10
# --------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$DnsStatus = @{ 0 = 'NOERROR'; 1 = 'FORMERR'; 2 = 'SERVFAIL'; 3 = 'NXDOMAIN'; 4 = 'NOTIMP'; 5 = 'REFUSED' }

$DnssecAlg = @{
    5 = 'RSASHA1'; 7 = 'RSASHA1-NSEC3'; 8 = 'RSASHA256'; 10 = 'RSASHA512'
    13 = 'ECDSAP256SHA256'; 14 = 'ECDSAP384SHA384'; 15 = 'ED25519'; 16 = 'ED448'
}

$DigestType = @{ 1 = 'SHA-1'; 2 = 'SHA-256'; 4 = 'SHA-384' }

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
        'fail' { Write-Host "[x] $Message" -ForegroundColor Red }
    }
}

function Write-Section {
    param([string]$Label)
    $bar = '=' * 60
    Write-Host ''
    # Same pairing as netscan: DarkCyan rules, Cyan title.
    Write-Color $bar DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Color $bar DarkCyan
}

function Get-AlgName {
    param([int]$Id)
    if ($DnssecAlg.ContainsKey($Id)) { return $DnssecAlg[$Id] }
    return "alg $Id"
}

# Query the DoH JSON API. DO bit always set; -CheckingDisabled sets CD
# so records come back even when validation would fail.
function Invoke-Doh {
    param([string]$Name, [string]$Type, [switch]$CheckingDisabled)
    $uri = "${DohUrl}?name=$Name&type=$Type&do=1"
    if ($CheckingDisabled) { $uri += '&cd=1' }
    try {
        $r = Invoke-RestMethod -Uri $uri -Headers @{ Accept = 'application/dns-json' } -TimeoutSec $TimeoutSec -ErrorAction Stop
        if ($r -is [string]) { $r = $r | ConvertFrom-Json }
        return $r
    } catch {
        return $null
    }
}

function Get-Records {
    param($Response, [int]$TypeId)
    if (-not $Response) { return ,@() }
    # Leading comma keeps the array intact - PS 5.1 unrolls a single
    # result to a bare object, which has no .Count
    return ,@($Response.Answer | Where-Object { $_.type -eq $TypeId })
}

# RFC 4034 Appendix B key tag, from DNSKEY presentation data
# ("257 3 13 base64...")
function Get-KeyTag {
    param([string]$Data)
    $parts = $Data.Trim() -split '\s+'
    if ($parts.Count -lt 4) { return $null }
    try {
        $key = [Convert]::FromBase64String(($parts[3..($parts.Count - 1)] -join ''))
    } catch {
        return $null
    }
    $flags = [int]$parts[0]
    $bytes = [byte[]](@([byte]($flags -shr 8), [byte]($flags -band 0xFF), [byte][int]$parts[1], [byte][int]$parts[2]) + $key)
    $ac = 0
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($i -band 1) { $ac += [int]$bytes[$i] } else { $ac += ([int]$bytes[$i] -shl 8) }
    }
    $ac += ($ac -shr 16) -band 0xFFFF
    return $ac -band 0xFFFF
}

# Returns @{ Name = <registrar or $null>; Error = <reason or $null> }.
# .com/.net go straight to Verisign; everything else via rdap.org.
# Each attempt gets $RdapTimeoutSec; retries $RdapRetries times.
function Get-Registrar {
    param([string]$Domain)
    $tld = ($Domain -split '\.')[-1]
    $uri = if ($RdapDirect.ContainsKey($tld)) { "$($RdapDirect[$tld])$Domain" } else { "$RdapUrl$Domain" }

    $err = $null
    for ($attempt = 0; $attempt -le $RdapRetries; $attempt++) {
        try {
            $r = Invoke-RestMethod -Uri $uri -TimeoutSec $RdapTimeoutSec -ErrorAction Stop
            if ($r -is [string]) { $r = $r | ConvertFrom-Json }
            $ent = $r.entities | Where-Object { $_.roles -contains 'registrar' } | Select-Object -First 1
            $fn  = if ($ent) { $ent.vcardArray[1] | Where-Object { $_[0] -eq 'fn' } | Select-Object -First 1 }
            if ($fn) { return @{ Name = [string]$fn[3]; Error = $null } }
            return @{ Name = $null; Error = 'no registrar in response' }
        } catch {
            $ex = $_.Exception
            if ($ex.Message -match 'time(d)? ?out|Timeout|canceled') {
                $err = 'timed out'
            } elseif ($ex.Response -and $ex.Response.StatusCode) {
                $code = [int]$ex.Response.StatusCode
                $err  = if ($code -eq 404) { 'domain not found (404)' } elseif ($code -eq 429) { 'rate limited (429)' } else { "HTTP $code" }
                if ($code -eq 404) { break }
            } else {
                $err = $ex.Message
            }
        }
    }
    return @{ Name = $null; Error = $err }
}

function ConvertTo-DomainName {
    param([string]$Text)
    $d = $Text.Trim().ToLower()
    $d = $d -replace '^[a-z][a-z0-9+.-]*://', ''
    $d = $d -replace '[/:?#].*$', ''
    return $d.TrimEnd('.')
}

function Test-Dnssec {
    param([string]$Domain)

    Write-Section $Domain

    # ---- Find zone apex ----
    $soaCd = Invoke-Doh -Name $Domain -Type 'SOA' -CheckingDisabled
    if (-not $soaCd) {
        Write-Status 'fail' "Resolver query failed ($DohUrl)"
        return
    }
    if ($soaCd.Status -eq 3) {
        Write-Status 'fail' 'NXDOMAIN - domain does not exist'
        return
    }

    $zone = $Domain
    if ((Get-Records $soaCd 6).Count -eq 0) {
        $auth = $soaCd.Authority | Where-Object { $_.type -eq 6 } | Select-Object -First 1
        if ($auth) {
            $zone = ([string]$auth.name).TrimEnd('.')
            Write-Status 'info' "$Domain is not a zone apex - checking zone $zone"
            $soaCd = Invoke-Doh -Name $zone -Type 'SOA' -CheckingDisabled
        }
    }

    # ---- Registrar / nameservers ----
    $rdap      = Get-Registrar $zone
    $registrar = $rdap.Name
    if ($registrar) { Write-Status 'info' "Registrar:   $registrar" }
    else            { Write-Status 'warn' "Registrar:   RDAP lookup failed ($($rdap.Error))" }

    $nsList = @((Get-Records (Invoke-Doh -Name $zone -Type 'NS' -CheckingDisabled) 2) | ForEach-Object { ([string]$_.data).TrimEnd('.') } | Sort-Object)
    if ($nsList.Count -gt 0) { Write-Status 'info' "Nameservers: $($nsList -join ', ')" }
    else                     { Write-Status 'warn' 'Nameservers: none returned' }

    # ---- DS at parent ----
    $dsRecs = Get-Records (Invoke-Doh -Name $zone -Type 'DS' -CheckingDisabled) 43
    $dsTags = @()
    if ($dsRecs.Count -gt 0) {
        foreach ($ds in $dsRecs) {
            $p = ([string]$ds.data).Trim() -split '\s+'
            $dsTags += [int]$p[0]
            $dig = if ($DigestType.ContainsKey([int]$p[2])) { $DigestType[[int]$p[2]] } else { "digest $($p[2])" }
            Write-Status 'ok' "DS:          key tag $($p[0]), $(Get-AlgName ([int]$p[1])), $dig"
        }
    } else {
        Write-Status 'warn' 'DS:          none at parent registry'
    }

    # ---- DNSKEY in zone ----
    $keyRecs = Get-Records (Invoke-Doh -Name $zone -Type 'DNSKEY' -CheckingDisabled) 48
    $kskTags = @()
    if ($keyRecs.Count -gt 0) {
        foreach ($k in $keyRecs) {
            $p    = ([string]$k.data).Trim() -split '\s+'
            $tag  = Get-KeyTag ([string]$k.data)
            $role = if (([int]$p[0] -band 1) -eq 1) { 'KSK' } else { 'ZSK' }
            if ($role -eq 'KSK' -and $null -ne $tag) { $kskTags += $tag }
            Write-Status 'ok' "DNSKEY:      $role, key tag $tag, $(Get-AlgName ([int]$p[2]))"
        }
    } else {
        Write-Status 'warn' 'DNSKEY:      none published by zone'
    }

    # ---- RRSIG on SOA ----
    $hasSig = (Get-Records $soaCd 46).Count -gt 0
    if ($hasSig) { Write-Status 'ok'   'RRSIG:       SOA is signed' }
    else         { Write-Status 'warn' 'RRSIG:       no signatures on SOA' }

    # ---- DS / KSK match ----
    $dsMatch = $false
    if ($dsTags.Count -gt 0 -and $kskTags.Count -gt 0) {
        $matched = @($dsTags | Where-Object { $kskTags -contains $_ })
        if ($matched.Count -gt 0) {
            $dsMatch = $true
            Write-Status 'ok' "DS match:    key tag $($matched -join ', ') matches published KSK"
        } else {
            Write-Status 'fail' "DS match:    DS key tag(s) $($dsTags -join ', ') not in published KSK(s) $($kskTags -join ', ')"
        }
    }

    # ---- Validation ----
    $val = Invoke-Doh -Name $zone -Type 'SOA'
    $servfail = $false
    if (-not $val) {
        Write-Status 'fail' 'Validation:  resolver query failed'
    } elseif ($val.Status -eq 2 -and $soaCd.Status -eq 0) {
        $servfail = $true
        Write-Status 'fail' "Validation:  SERVFAIL via $ResolverName (resolves with checking disabled)"
    } elseif ($val.AD) {
        Write-Status 'ok' "Validation:  AD flag set via $ResolverName"
    } else {
        $st = if ($DnsStatus.ContainsKey([int]$val.Status)) { $DnsStatus[[int]$val.Status] } else { "status $($val.Status)" }
        Write-Status 'info' "Validation:  no AD flag ($st) via $ResolverName"
    }

    # ---- Verdict ----
    $hasDS  = $dsRecs.Count -gt 0
    $hasKey = $keyRecs.Count -gt 0
    $onCfRegistrar = $registrar -match 'Cloudflare'

    Write-Host ''
    if ($servfail) {
        Write-Status 'fail' 'VERDICT: BROKEN - DNSSEC validation fails; validating resolvers cannot resolve this domain'
        if ($hasDS -and -not $hasKey) {
            Write-Status 'fail' 'Stale DS at the registry but the zone is not signed - remove the DS record at the registrar'
        } elseif ($hasDS -and -not $dsMatch) {
            Write-Status 'fail' 'DS does not match the current KSK - likely left over from a previous DNS host; replace or remove it'
        } else {
            Write-Status 'fail' 'Check signature expiry / algorithm support - dnsviz.net will show the broken link'
        }
    } elseif ($hasDS -and $hasKey -and $val.AD) {
        Write-Status 'ok' 'VERDICT: SECURE - DNSSEC enabled and validating'
    } elseif (-not $hasDS -and $hasKey) {
        Write-Status 'warn' 'VERDICT: NOT ACTIVE - zone is signed but no DS at the registry'
        if ($onCfRegistrar) { Write-Status 'warn' 'Cloudflare Registrar publishes the DS automatically - give it time after enabling' }
        else                { Write-Status 'warn' 'Add the DS record from the DNS host at the registrar to finish enabling' }
    } elseif (-not $hasDS -and -not $hasKey) {
        Write-Status 'info' 'VERDICT: UNSIGNED - DNSSEC is off (nothing broken)'
    } else {
        Write-Status 'warn' 'VERDICT: INCONSISTENT - review the details above (dnsviz.net for a full chain view)'
    }
}

# ---- Main ----------------------------------------------------
Write-Section "DNSSEC Report v$ScriptVersion"

while ($true) {
    Write-Host ''
    Write-Host 'Enter one or more domains (space or comma separated)'
    Write-Color 'Q) Quit' White
    Write-Color ('-' * 60) DarkCyan
    $input_ = Read-Host 'Domain(s)'

    if ($input_ -match '^\s*q\s*$') { break }

    $domains = @($input_ -split '[\s,;]+' | Where-Object { $_ } | ForEach-Object { ConvertTo-DomainName $_ } | Where-Object { $_ } | Select-Object -Unique)
    if ($domains.Count -eq 0) { continue }

    foreach ($d in $domains) { Test-Dnssec $d }
}
