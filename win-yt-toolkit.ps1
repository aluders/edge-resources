# ============================================================================
# yt-toolkit.ps1 v1.0
# ============================================================================
#
# Imports YouTube subscriptions into a Google account from a Takeout
# subscriptions.csv, using the YouTube Data API v3.
#
# HOW IT WORKS
#   1. Finds the OAuth client (client_secrets.json). Uses the one already
#      saved by gyb-toolkit under EdgeTools\gyb-personal if there is one,
#      otherwise asks for the client ID and secret once.
#   2. You pick a saved account or sign in to a new one. Sign-in opens the
#      browser and catches Google's reply on a local loopback port. The
#      sign-in is saved (DPAPI-protected, this Windows user only) under
#      EdgeTools\yt\accounts.
#   3. Reads the channel IDs from the CSV, lists what the account is already
#      subscribed to, and only adds the missing ones. Re-running after a stop
#      picks up where it left off.
#
# USAGE
#   irm yt.vcc.net | iex
#   & ([scriptblock]::Create((irm yt.vcc.net))) -CsvPath C:\path\subscriptions.csv
#
# PARAMETERS
#   -CsvPath        Takeout subscriptions.csv (asked for if not given)
#   -DelaySeconds   Pause between subscriptions (default 3)
#
# NOTES
#   - Needs the YouTube Data API v3 enabled in the Cloud project, and the
#     account listed as a test user while the app is in Testing mode.
#   - Each subscription costs 50 of the project's 10,000 daily quota units,
#     so about 195 fit in one day. Quota resets at midnight Pacific.
#   - YouTube may refuse with "too many recent subscriptions". The script
#     stops there; run it again in a few hours.
#   - Sign-ins for an app in Testing mode expire after 7 days. The script
#     asks you to sign in again when that happens.
#
# CHANGELOG (newest first)
#   1.0  First version: import subscriptions from a Takeout CSV, skipping
#        channels the account already follows.
#
# ============================================================================

param(
    [string]$CsvPath,
    [int]$DelaySeconds = 3
)

# ---------------------------------------------------------------- CONFIG ----
$ScriptVersion  = '1.0'
$EdgeRoot       = Join-Path $env:LOCALAPPDATA 'EdgeTools'
$DataDir        = Join-Path $EdgeRoot 'yt'
$AccountsDir    = Join-Path $DataDir 'accounts'
$LogDir         = Join-Path $EdgeRoot 'logs'
$ClientFile     = Join-Path $DataDir 'client_secrets.json'
$GybClientFile  = Join-Path $EdgeRoot 'gyb-personal\client_secrets.json'
$Scopes         = 'openid email https://www.googleapis.com/auth/youtube'
$QuotaPerDay    = 10000
$QuotaPerInsert = 50
$SignInTimeout  = 300
# ----------------------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$script:LogFile = $null
$script:Session = $null

function Write-Log([string]$Text) {
    if ($script:LogFile) {
        Add-Content -Path $script:LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'HH:mm:ss'), $Text) -Encoding ASCII
    }
}
function Write-Ok([string]$Text)   { Write-Host "[+] $Text" -ForegroundColor Green;  Write-Log "[+] $Text" }
function Write-Info([string]$Text) { Write-Host "[*] $Text" -ForegroundColor Cyan;   Write-Log "[*] $Text" }
function Write-Warn([string]$Text) { Write-Host "[!] $Text" -ForegroundColor Yellow; Write-Log "[!] $Text" }
function Write-Fail([string]$Text) { Write-Host "[x] $Text" -ForegroundColor Red;    Write-Log "[x] $Text" }

function Show-Header {
    $bar = '=' * 60
    Write-Host ''
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host "  YT TOOLKIT v$ScriptVersion" -ForegroundColor Cyan
    Write-Host '  YouTube subscription import' -ForegroundColor Gray
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host ''
}

function Read-Choice([string]$Prompt = 'Select') {
    Write-Host ('-' * 40) -ForegroundColor DarkGray
    return (Read-Host $Prompt).Trim()
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function ConvertFrom-Base64Url([string]$Text) {
    $t = $Text.Replace('-', '+').Replace('_', '/')
    switch ($t.Length % 4) { 2 { $t += '==' } 3 { $t += '=' } }
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($t))
}

function Protect-Text([string]$Text) {
    return (ConvertTo-SecureString $Text -AsPlainText -Force | ConvertFrom-SecureString)
}

function Unprotect-Text([string]$Cipher) {
    $ss = ConvertTo-SecureString $Cipher
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

# ---------------------------------------------------------- OAuth client ----

function Get-OAuthClient {
    if (-not (Test-Path $ClientFile) -and (Test-Path $GybClientFile)) {
        Copy-Item $GybClientFile $ClientFile
        Write-Info 'Using the OAuth client saved by gyb-toolkit.'
    }
    if (-not (Test-Path $ClientFile)) {
        Write-Warn 'No OAuth client found. Enter the Desktop client from your Cloud project.'
        $id     = (Read-Host 'Client ID').Trim()
        $secret = (Read-Host 'Client secret').Trim()
        if (-not $id -or -not $secret) { Write-Fail 'Client ID and secret are both needed.'; return $null }
        $json = @{ installed = @{ client_id = $id; client_secret = $secret
                    auth_uri = 'https://accounts.google.com/o/oauth2/auth'
                    token_uri = 'https://oauth2.googleapis.com/token'
                    redirect_uris = @('http://localhost') } } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($ClientFile, $json)
        Write-Ok 'Saved the OAuth client.'
    }
    try {
        $c = (Get-Content $ClientFile -Raw | ConvertFrom-Json).installed
        if (-not $c.client_id) { throw 'no client_id' }
        return $c
    } catch {
        Write-Fail "client_secrets.json at $ClientFile is not a Desktop client. Delete it and run again."
        return $null
    }
}

# --------------------------------------------------------------- Sign-in ----

function Wait-OAuthRedirect($Listener, [string]$State) {
    $deadline = (Get-Date).AddSeconds($SignInTimeout)
    while ((Get-Date) -lt $deadline) {
        if (-not $Listener.Pending()) { Start-Sleep -Milliseconds 200; continue }
        $client = $Listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $reader = New-Object IO.StreamReader($stream)
            $line = $reader.ReadLine()
            $query = @{}
            if ($line -match '^GET\s+\S*\?(\S+)\s') {
                foreach ($pair in $Matches[1].Split('&')) {
                    $kv = $pair.Split('=', 2)
                    if ($kv.Count -eq 2) { $query[$kv[0]] = [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
                }
            }
            $done = $query.ContainsKey('code') -or $query.ContainsKey('error')
            $msg = if ($done) { 'Sign-in received. You can close this tab and go back to PowerShell.' } else { '' }
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html`r`nConnection: close`r`n`r`n<html><body style='font-family:sans-serif'><p>$msg</p></body></html>")
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        } finally { $client.Close() }
        if ($done) {
            if ($query['state'] -ne $State) { return @{ error = 'state mismatch' } }
            return $query
        }
    }
    return @{ error = 'timed out' }
}

function Save-Account($Account) {
    $out = [ordered]@{ email = $Account.email; channel = $Account.channel; token = (Protect-Text $Account.refresh_token) }
    [IO.File]::WriteAllText((Join-Path $AccountsDir "$($Account.email).json"), ($out | ConvertTo-Json))
}

function New-SignIn($Client) {
    $rng = New-Object Security.Cryptography.RNGCryptoServiceProvider
    $buf = New-Object byte[] 32; $rng.GetBytes($buf); $verifier = ConvertTo-Base64Url $buf
    $buf = New-Object byte[] 16; $rng.GetBytes($buf); $state = ConvertTo-Base64Url $buf
    $sha = [Security.Cryptography.SHA256]::Create()
    $challenge = ConvertTo-Base64Url ($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($verifier)))

    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try {
        $redirect = "http://127.0.0.1:$($listener.LocalEndpoint.Port)/"
        $url = 'https://accounts.google.com/o/oauth2/v2/auth' +
               '?client_id=' + [Uri]::EscapeDataString($Client.client_id) +
               '&redirect_uri=' + [Uri]::EscapeDataString($redirect) +
               '&response_type=code' +
               '&scope=' + [Uri]::EscapeDataString($Scopes) +
               '&access_type=offline&prompt=' + [Uri]::EscapeDataString('select_account consent') +
               '&code_challenge=' + $challenge + '&code_challenge_method=S256' +
               '&state=' + $state

        Write-Info 'Opening the browser for sign-in. Sign in as the account to import INTO.'
        Write-Host '    If the wrong Google account is signed in there, copy this link into' -ForegroundColor Gray
        Write-Host '    a private window instead:' -ForegroundColor Gray
        Write-Host "    $url" -ForegroundColor White
        Write-Host ''
        Start-Process $url
        Write-Info "Waiting for the sign-in (up to $([int]($SignInTimeout / 60)) minutes)..."
        $reply = Wait-OAuthRedirect $listener $state
    } finally { $listener.Stop() }

    if ($reply.error) { Write-Fail "Sign-in failed: $($reply.error)"; return $null }

    try {
        $tok = Invoke-RestMethod -Method Post -Uri 'https://oauth2.googleapis.com/token' -Body @{
            code = $reply.code; client_id = $Client.client_id; client_secret = $Client.client_secret
            redirect_uri = $redirect; grant_type = 'authorization_code'; code_verifier = $verifier }
    } catch { Write-Fail "Token exchange failed: $($_.Exception.Message)"; return $null }

    if (-not $tok.refresh_token) { Write-Fail 'Google did not return a refresh token.'; return $null }
    if ($tok.scope -notmatch 'auth/youtube') {
        Write-Fail 'YouTube access was not granted. Tick the YouTube box on the consent screen.'
        return $null
    }

    $email = (ConvertFrom-Base64Url ($tok.id_token.Split('.')[1]) | ConvertFrom-Json).email
    $acct = [pscustomobject]@{ email = $email; channel = ''; refresh_token = $tok.refresh_token
                               access_token = $tok.access_token; client = $Client }
    $script:Session = $acct
    $ch = Invoke-YtApi -Method Get -Uri 'https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true'
    if ($ch.Ok -and $ch.Data.items) { $acct.channel = $ch.Data.items[0].snippet.title }
    Save-Account $acct
    Write-Ok "Signed in as $email$(if ($acct.channel) { " (channel: $($acct.channel))" })."
    return $acct
}

function Update-AccessToken($Acct) {
    try {
        $tok = Invoke-RestMethod -Method Post -Uri 'https://oauth2.googleapis.com/token' -Body @{
            client_id = $Acct.client.client_id; client_secret = $Acct.client.client_secret
            refresh_token = $Acct.refresh_token; grant_type = 'refresh_token' }
        $Acct.access_token = $tok.access_token
        return $true
    } catch { return $false }
}

function Open-SavedAccount([string]$Path, $Client) {
    try {
        $j = Get-Content $Path -Raw | ConvertFrom-Json
        $acct = [pscustomobject]@{ email = $j.email; channel = $j.channel; refresh_token = (Unprotect-Text $j.token)
                                   access_token = $null; client = $Client }
    } catch { Write-Fail "Could not read the saved sign-in for $(Split-Path $Path -Leaf)."; return $null }
    if (Update-AccessToken $acct) { Write-Ok "Signed in as $($acct.email)."; return $acct }
    Write-Warn "The saved sign-in for $($acct.email) has expired (Testing-mode sign-ins last 7 days)."
    Write-Info 'Sign in again.'
    return (New-SignIn $Client)
}

function Select-Account($Client) {
    while ($true) {
        $saved = @(Get-ChildItem $AccountsDir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
        Write-Host 'Account to import into:' -ForegroundColor White
        for ($i = 0; $i -lt $saved.Count; $i++) {
            Write-Host ("  {0}) {1}" -f ($i + 1), $saved[$i].BaseName)
        }
        Write-Host '  N) Sign in to another account' -ForegroundColor White
        if ($saved.Count) { Write-Host '  R) Remove a saved sign-in' -ForegroundColor White }
        Write-Host '  Q) Quit' -ForegroundColor White
        $c = Read-Choice
        if ($c -match '^[Qq]$') { return $null }
        if ($c -match '^[Nn]$') { $a = New-SignIn $Client; if ($a) { return $a }; continue }
        if ($c -match '^[Rr]$' -and $saved.Count) {
            $n = (Read-Host 'Number to remove').Trim()
            if ($n -match '^\d+$' -and [int]$n -ge 1 -and [int]$n -le $saved.Count) {
                Remove-Item $saved[[int]$n - 1].FullName
                Write-Ok "Removed the saved sign-in for $($saved[[int]$n - 1].BaseName)."
            }
            Write-Host ''
            continue
        }
        if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $saved.Count) {
            $a = Open-SavedAccount $saved[[int]$c - 1].FullName $Client
            if ($a) { $script:Session = $a; return $a }
            continue
        }
        Write-Warn 'Not an option.'
    }
}

# ------------------------------------------------------------------- API ----

function Invoke-YtApi([string]$Method, [string]$Uri, $Body) {
    for ($try = 1; $try -le 2; $try++) {
        $args2 = @{ Method = $Method; Uri = $Uri; Headers = @{ Authorization = "Bearer $($script:Session.access_token)" } }
        if ($null -ne $Body) { $args2.Body = ($Body | ConvertTo-Json -Depth 5 -Compress); $args2.ContentType = 'application/json' }
        try {
            return [pscustomobject]@{ Ok = $true; Data = (Invoke-RestMethod @args2); Status = 200; Reason = ''; Message = '' }
        } catch {
            $status = 0; $text = $null
            if ($_.Exception.Response) { try { $status = [int]$_.Exception.Response.StatusCode } catch {} }
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $text = $_.ErrorDetails.Message }
            elseif ($_.Exception.Response) {
                try { $text = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch {}
            }
            $reason = ''; $message = $_.Exception.Message
            if ($text) {
                try {
                    $e = ($text | ConvertFrom-Json).error
                    if ($e.errors) { $reason = $e.errors[0].reason }
                    if ($e.message) { $message = $e.message }
                } catch {}
            }
            if ($status -eq 401 -and $try -eq 1 -and (Update-AccessToken $script:Session)) { continue }
            return [pscustomobject]@{ Ok = $false; Data = $null; Status = $status; Reason = $reason; Message = $message }
        }
    }
}

function Get-CurrentSubscriptions {
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    $page = ''
    do {
        $uri = 'https://www.googleapis.com/youtube/v3/subscriptions?part=snippet&mine=true&maxResults=50'
        if ($page) { $uri += "&pageToken=$page" }
        $r = Invoke-YtApi -Method Get -Uri $uri
        if (-not $r.Ok) { Write-Fail "Could not list current subscriptions: $($r.Message)"; return $null }
        foreach ($it in $r.Data.items) { [void]$ids.Add($it.snippet.resourceId.channelId) }
        $page = $r.Data.nextPageToken
    } while ($page)
    return ,$ids
}

# ---------------------------------------------------------------- Import ----

function Read-TakeoutCsv([string]$Path) {
    $rows = Import-Csv -Path $Path
    if (-not $rows -or -not ($rows[0].PSObject.Properties.Name -contains 'Channel Id')) {
        Write-Fail 'That file has no "Channel Id" column. Use subscriptions.csv from Takeout.'
        return $null
    }
    $seen = @{}
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($r in $rows) {
        $id = "$($r.'Channel Id')".Trim()
        if ($id -match '^UC[\w-]{22}$' -and -not $seen.ContainsKey($id)) {
            $seen[$id] = $true
            $list.Add([pscustomobject]@{ Id = $id; Title = "$($r.'Channel Title')".Trim() })
        }
    }
    return ,$list
}

function Start-Import($Acct) {
    $path = $CsvPath
    while (-not $path) {
        $path = (Read-Host 'Path to subscriptions.csv (drag the file here)').Trim().Trim('"').Trim("'")
        if ($path -and -not (Test-Path $path -PathType Leaf)) { Write-Warn 'File not found.'; $path = '' }
    }
    if (-not (Test-Path $path -PathType Leaf)) { Write-Fail "File not found: $path"; return }

    $wanted = Read-TakeoutCsv $path
    if ($null -eq $wanted) { return }
    Write-Info "$($wanted.Count) channels in the file."

    Write-Info 'Checking what the account already follows...'
    $have = Get-CurrentSubscriptions
    if ($null -eq $have) { return }
    $todo = @($wanted | Where-Object { -not $have.Contains($_.Id) })
    Write-Info "$($have.Count) current subscriptions; $($wanted.Count - $todo.Count) of the file's channels are already followed."

    if (-not $todo.Count) { Write-Ok 'Nothing to add. The account already follows every channel in the file.'; return }

    $units = $todo.Count * $QuotaPerInsert
    Write-Info "$($todo.Count) to add, about $units of the project's $QuotaPerDay daily quota units."
    if ($units -gt ($QuotaPerDay - 500)) {
        Write-Warn 'That may run past the daily quota. If it stops, run again after midnight Pacific to finish.'
    }
    $go = Read-Choice "Subscribe $($Acct.email) to $($todo.Count) channels? (y/N)"
    if ($go -notmatch '^[Yy]') { Write-Info 'Cancelled.'; return }

    $added = 0; $dupes = 0; $gone = 0; $failed = 0; $stopped = ''
    for ($i = 0; $i -lt $todo.Count; $i++) {
        $ch = $todo[$i]
        $label = "($($i + 1)/$($todo.Count)) $($ch.Title)"
        $body = @{ snippet = @{ resourceId = @{ kind = 'youtube#channel'; channelId = $ch.Id } } }
        $r = Invoke-YtApi -Method Post -Uri 'https://www.googleapis.com/youtube/v3/subscriptions?part=snippet' -Body $body

        if ($r.Ok) { $added++; Write-Ok $label }
        elseif ($r.Reason -eq 'subscriptionDuplicate') { $dupes++; Write-Info "$label already followed." }
        elseif ($r.Reason -match 'quotaExceeded|dailyLimitExceeded') {
            $stopped = 'The project hit its daily YouTube quota. Run again after midnight Pacific to finish.'
        }
        elseif ($r.Reason -eq 'subscriberNotFound') {
            $stopped = 'This account has no YouTube channel yet. Sign in at youtube.com once, create the channel, then run again.'
        }
        elseif ($r.Message -match 'Too many recent subscriptions') {
            $stopped = 'YouTube is limiting new subscriptions for now. Run again in a few hours to finish.'
        }
        elseif ($r.Message -match 'maximum number of subscriptions') {
            $stopped = 'The account has reached the YouTube subscription limit.'
        }
        elseif ($r.Status -eq 404) { $gone++; Write-Warn "$label skipped: channel no longer exists ($($ch.Id))." }
        elseif ($r.Status -eq 403 -and $r.Reason -match 'forbidden|insufficientPermissions') {
            $stopped = "Google refused the request: $($r.Message)"
        }
        else { $failed++; Write-Fail "$label failed: $($r.Message)" }

        if ($stopped) { break }
        if ($i -lt $todo.Count - 1 -and $DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }
    }

    $left = $todo.Count - $added - $dupes - $gone - $failed
    Write-Host ''
    if ($stopped) { Write-Warn $stopped }
    Write-Info "Added $added, already followed $dupes, channel gone $gone, failed $failed, not tried $left."
    if (-not $stopped -and -not $failed) { Write-Ok 'Import finished.' }
    elseif ($left -or $failed) { Write-Info 'Running the import again only tries the channels still missing.' }
}

# ------------------------------------------------------------------ Main ----

function Invoke-Main {
    Show-Header
    foreach ($d in @($DataDir, $AccountsDir, $LogDir)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $script:LogFile = Join-Path $LogDir ("yt-toolkit_{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Write-Log "yt-toolkit v$ScriptVersion started"

    $client = Get-OAuthClient
    if (-not $client) { return }
    Write-Host ''

    $acct = Select-Account $client
    if (-not $acct) { return }
    Write-Host ''

    Start-Import $acct
    Write-Host ''
    Write-Info "Log: $script:LogFile"
}

Invoke-Main
