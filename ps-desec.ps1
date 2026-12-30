# ==============================================================
# desec.ps1 - deSEC dynamic DNS generator
# Edge Integrated - Edge Tools
#
# Usage:
#   irm desec.vcc.net | iex
#   & ([scriptblock]::Create((irm desec.vcc.net))) -Domain test.example.com
#   & ([scriptblock]::Create((irm desec.vcc.net))) -Domain test.example.com -Remove
#
# Parameters (all optional, prompted for if omitted):
#   -Domain     Full name, e.g. test.example.com. Skips the menu
#   -Remove     Remove the entry instead of creating it
#   -Token      deSEC API token (needed if the account has 2FA)
#   -Email      deSEC account email, with -Password
#   -Password   deSEC account password, with -Email
#
# Notes:
#   Runs on Windows, macOS and Linux (Windows PowerShell 5.1 or
#   PowerShell 7+). No admin needed and nothing is saved to disk.
#   An API token must have the "manage tokens" permission.
#
#   Create:
#     - Checks the domain is on the account
#     - Adds an A record (1.1.1.1 placeholder) if there isn't one;
#       the router updates it on its first DDNS check
#     - Creates a token that can only write that name's A and AAAA
#     - Shows the router settings and copies them to the clipboard
#
#   Remove:
#     - Finds tokens with the matching name (e.g. test-com) whose
#       policies cover this exact domain, and confirms first
#     - Deletes those tokens and the A and AAAA records
#
# Changelog:
#   1.1 - Bars and menus keep their colors on Mac and Linux terminals
#         whose theme remaps DarkCyan or White
#   1.0 - Initial PowerShell port of desec-generator.sh v1.3.
#         Remove checks each token's policies, since test.a.com and
#         test.b.com share a token name. A new token is deleted if
#         its policies fail, so an unrestricted one isn't left behind
# ==============================================================
param(
    [string]$Domain,
    [switch]$Remove,
    [string]$Token,
    [string]$Email,
    [string]$Password
)

# Child scope: keeps tokens and functions out of the caller's session,
# and lets 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '1.1'
$ApiUrl        = 'https://desec.io/api/v1'
$PlaceholderIP = '1.1.1.1'          # Initial A record until the router updates it
$RecordTtl     = 3600
$DdnsServer    = 'update.dedyn.io'
$TimeoutSec    = 30
# --------------------------------------------------------------

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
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
        'fail' { Write-Host "[x] $Message" -ForegroundColor Red }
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

function Read-Choice {
    Write-Color ('-' * 60) DarkCyan
    return "$(Read-Host 'Select')".Trim().ToUpper()
}

function Read-Secret {
    param([string]$Prompt)
    $secure = Read-Host $Prompt -AsSecureString
    $text   = (New-Object System.Net.NetworkCredential('', $secure)).Password
    # Some Windows consoles type Ctrl+V as a control character
    return "$text" -replace '[\x00-\x1F]', ''
}

# ---- API -----------------------------------------------------
# Returns @{ Code; Data; Error }. Code is 0 if deSEC wasn't reached.
function Invoke-Desec {
    param([string]$Method, [string]$Path, $Body, [string]$AuthToken)
    $req = @{
        Uri             = "$ApiUrl/$Path"
        Method          = $Method
        UseBasicParsing = $true
        TimeoutSec      = $TimeoutSec
        Headers         = @{ Accept = 'application/json' }
    }
    if ($AuthToken) { $req.Headers['Authorization'] = "Token $AuthToken" }
    if ($Body) {
        $req.ContentType = 'application/json'
        # Bytes, because PS 5.1 doesn't send strings as UTF-8
        $req.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress))
    }
    try {
        $r    = Invoke-WebRequest @req
        $data = $null
        if ($r.Content -is [string] -and $r.Content) { $data = $r.Content | ConvertFrom-Json }
        return @{ Code = [int]$r.StatusCode; Data = $data; Error = $null }
    } catch {
        $code = 0
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        $msg = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
        return @{ Code = $code; Data = $null; Error = $msg }
    }
}

function Write-ApiError {
    param([string]$What, $Response)
    $where = if ($Response.Code) { "HTTP $($Response.Code)" } else { 'no response' }
    Write-Status 'fail' "$What ($where)"
    if ($Response.Error) { Write-Host "    $(("$($Response.Error)" -replace '\s+', ' ').Trim())" -ForegroundColor Gray }
}

# ---- Sign in -------------------------------------------------
# Returns an API token, or $null
function Get-AuthToken {
    if ($Token) { return $Token.Trim() }

    $mail = $Email
    $pass = $Password
    if (-not ($mail -and $pass)) {
        Write-Host ''
        Write-Color '1) Email + password (no 2FA)' White
        Write-Color '2) API token (needed if 2FA is enabled)' White
        Write-Color 'Q) Quit' White
        switch (Read-Choice) {
            '1' {
                $mail = "$(Read-Host 'Email')".Trim()
                $pass = Read-Secret 'Password'
            }
            '2' {
                $entered = (Read-Secret 'API token').Trim()
                if (-not $entered) { Write-Status 'fail' 'No token entered. If Ctrl+V did nothing, right-click to paste.' }
                return $entered
            }
            'Q'     { return $null }
            default { Write-Status 'fail' 'Choose 1, 2 or Q.'; return $null }
        }
        if (-not ($mail -and $pass)) { Write-Status 'fail' 'Email and password are both needed.'; return $null }
    }

    $r = Invoke-Desec -Method 'POST' -Path 'auth/login/' -Body @{ email = $mail; password = $pass }
    if (-not $r.Data.token) { Write-ApiError 'Sign-in failed' $r; return $null }
    return [string]$r.Data.token
}

# ---- Domain input --------------------------------------------
# Splits test.example.com into its parts. Returns $null if unusable.
function Resolve-Entry {
    param([string]$Name)
    if (-not $Name) { $Name = Read-Host 'Full domain (e.g. test.example.com)' }
    $fqdn = "$Name".Trim().ToLower() -replace '^[a-z][a-z0-9+.-]*://', '' -replace '[/:?#].*$', ''
    $fqdn = $fqdn.TrimEnd('.')

    $sub, $zone = $fqdn -split '\.', 2
    if (-not $sub -or "$zone" -notmatch '^[^.\s]+(\.[^.\s]+)+$') {
        Write-Status 'fail' 'Enter a full name with a subdomain, e.g. test.example.com'
        return $null
    }
    if ($DomainNames -notcontains $zone) {
        Write-Status 'fail' "Domain '$zone' is not on this account"
        if ($DomainNames.Count -gt 0) { Write-Status 'info' "Available: $($DomainNames -join ', ')" }
        return $null
    }
    return @{ Fqdn = $fqdn; Sub = $sub; Zone = $zone; TokenName = "$sub-$(($zone -split '\.')[-1])" }
}

# ---- Create --------------------------------------------------
function New-DdnsEntry {
    param($Entry)
    Write-Section "Create $($Entry.Fqdn)"

    # A record
    $r = Invoke-Desec -Method 'GET' -Path "domains/$($Entry.Zone)/rrsets/$($Entry.Sub)/A/" -AuthToken $AuthToken
    if ($r.Code -eq 200) {
        Write-Status 'ok' 'A record already exists, leaving it as is'
    } elseif ($r.Code -eq 404) {
        $body = @{ subname = $Entry.Sub; type = 'A'; ttl = $RecordTtl; records = @($PlaceholderIP) }
        $r = Invoke-Desec -Method 'POST' -Path "domains/$($Entry.Zone)/rrsets/" -Body $body -AuthToken $AuthToken
        if ($r.Code -ne 201) { Write-ApiError 'Could not create the A record' $r; return }
        Write-Status 'ok' "A record created with placeholder $PlaceholderIP"
    } else {
        Write-ApiError 'Could not check for an A record' $r
        return
    }

    # Token
    $r = Invoke-Desec -Method 'POST' -Path 'auth/tokens/' -Body @{ name = $Entry.TokenName } -AuthToken $AuthToken
    if ($r.Code -ne 201) {
        Write-ApiError 'Could not create the DDNS token' $r
        if ($r.Code -eq 403) { Write-Status 'warn' 'Your API token needs the "manage tokens" permission' }
        return
    }
    $id     = $r.Data.id
    $secret = $r.Data.token
    Write-Status 'ok' "Token created: $($Entry.TokenName)"

    # Policies. The deny-all default has to come first.
    $policies = @(
        @{ domain = $null;       subname = $null;      type = $null;  perm_write = $false }
        @{ domain = $Entry.Zone; subname = $Entry.Sub; type = 'A';    perm_write = $true }
        @{ domain = $Entry.Zone; subname = $Entry.Sub; type = 'AAAA'; perm_write = $true }
    )
    foreach ($p in $policies) {
        $r = Invoke-Desec -Method 'POST' -Path "auth/tokens/$id/policies/rrsets/" -Body $p -AuthToken $AuthToken
        if ($r.Code -ne 201) {
            Write-ApiError 'Could not restrict the token' $r
            # Without its policies the token could write to every domain
            $d = Invoke-Desec -Method 'DELETE' -Path "auth/tokens/$id/" -AuthToken $AuthToken
            if ($d.Code -eq 204) { Write-Status 'info' 'Deleted the unfinished token' }
            else { Write-ApiError "Delete token $id at desec.io yourself, it may not be restricted" $d }
            return
        }
    }
    Write-Status 'ok' "Token restricted to A and AAAA for $($Entry.Fqdn)"

    $summary = @(
        "Token name:   $($Entry.TokenName)"
        "Token ID:     $id"
        ''
        "FQDN:         $($Entry.Fqdn)"
        "Username:     $($Entry.Fqdn)"
        "Password:     $secret"
        "Server:       $DdnsServer"
        "UniFi:        $DdnsServer/?myipv4=%i"
        'Protocol:     dyndns2'
    )
    Write-Section 'DDNS settings'
    $summary | ForEach-Object { Write-Color $_ White }
    Write-Host ''
    try {
        # On Linux, Set-Clipboard needs xclip and doesn't fail without it
        if ($IsLinux -and -not (Get-Command xclip -ErrorAction SilentlyContinue)) { throw 'no xclip' }
        Set-Clipboard -Value ($summary -join [Environment]::NewLine) -ErrorAction Stop
        Write-Status 'ok' 'Settings copied to the clipboard'
    } catch {
        Write-Status 'warn' 'Could not copy to the clipboard, copy the settings above'
    }
    Write-Status 'warn' 'deSEC only shows this password once'
}

# ---- Remove --------------------------------------------------
function Remove-DdnsEntry {
    param($Entry)
    Write-Section "Remove $($Entry.Fqdn)"

    $r = Invoke-Desec -Method 'GET' -Path 'auth/tokens/' -AuthToken $AuthToken
    if ($r.Code -ne 200) {
        Write-ApiError 'Could not list tokens' $r
        if ($r.Code -eq 403) { Write-Status 'warn' 'Your API token needs the "manage tokens" permission' }
        return
    }

    # test.a.com and test.b.com are both "test-com", so check what
    # each token is actually for before offering to delete it.
    $found = @()
    foreach ($t in @($r.Data | Where-Object { $_.name -eq $Entry.TokenName })) {
        $p = Invoke-Desec -Method 'GET' -Path "auth/tokens/$($t.id)/policies/rrsets/" -AuthToken $AuthToken
        if ($p.Code -ne 200) { Write-ApiError "Could not read the policies on token $($t.id)" $p; return }
        $mine = @($p.Data | Where-Object { $_.domain -eq $Entry.Zone -and $_.subname -eq $Entry.Sub })
        if ($mine.Count -gt 0) { $found += $t }
        else { Write-Status 'info' "Leaving token $($t.id): same name, not for $($Entry.Fqdn)" }
    }
    if ($found.Count -eq 0) {
        Write-Status 'fail' "No '$($Entry.TokenName)' token found for $($Entry.Fqdn). Nothing was removed."
        return
    }

    Write-Status 'info' "Found $($found.Count) token(s):"
    foreach ($t in $found) { Write-Color "    $($t.name)  $($t.id)" White }
    $answer = Read-Host "Delete these and the A/AAAA records for $($Entry.Fqdn)? [y/N]"
    if ("$answer".Trim() -notmatch '^(y|yes)$') { Write-Status 'info' 'Cancelled'; return }

    $failed = $false
    foreach ($t in $found) {
        $d = Invoke-Desec -Method 'DELETE' -Path "auth/tokens/$($t.id)/" -AuthToken $AuthToken
        if ($d.Code -eq 204) { Write-Status 'ok' "Token $($t.id) deleted" }
        else { Write-ApiError "Could not delete token $($t.id)" $d; $failed = $true }
    }
    foreach ($type in 'A', 'AAAA') {
        # deSEC answers 204 whether or not the record existed
        $d = Invoke-Desec -Method 'DELETE' -Path "domains/$($Entry.Zone)/rrsets/$($Entry.Sub)/$type/" -AuthToken $AuthToken
        if ($d.Code -eq 204 -or $d.Code -eq 404) { Write-Status 'ok' "No $type record remains" }
        else { Write-ApiError "Could not delete the $type record" $d; $failed = $true }
    }
    if ($failed) { Write-Status 'warn' 'Finished with errors, see above' }
    else         { Write-Status 'ok' "Removed $($Entry.Fqdn)" }
}

# ---- Main ----------------------------------------------------
Write-Section "deSEC DDNS Generator v$ScriptVersion"

$AuthToken = Get-AuthToken
if (-not $AuthToken) { return }

$r = Invoke-Desec -Method 'GET' -Path 'domains/' -AuthToken $AuthToken
if ($r.Code -ne 200) { Write-ApiError 'Could not list the domains on this account' $r; return }
$DomainNames = @($r.Data | Where-Object { $_ } | ForEach-Object { $_.name })
Write-Status 'ok' "Signed in, $($DomainNames.Count) domain(s) on this account"

# -Domain or -Remove: do that one job and finish
if ($Domain -or $Remove) {
    $entry = Resolve-Entry $Domain
    if (-not $entry) { return }
    if ($Remove) { Remove-DdnsEntry $entry } else { New-DdnsEntry $entry }
    return
}

while ($true) {
    Write-Host ''
    Write-Color '1) Create a DDNS entry' White
    Write-Color '2) Remove a DDNS entry' White
    Write-Color 'Q) Quit' White
    switch (Read-Choice) {
        '1'     { $entry = Resolve-Entry; if ($entry) { New-DdnsEntry $entry } }
        '2'     { $entry = Resolve-Entry; if ($entry) { Remove-DdnsEntry $entry } }
        'Q'     { return }
        default { Write-Status 'warn' 'Choose 1, 2 or Q.' }
    }
}

}
