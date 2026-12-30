# ==============================================================
# yt-tools.ps1 - YouTube subscription and playlist import
# Edge Integrated - Edge Tools
#
# Usage:
#   irm yt.vcc.net | iex
#   & ([scriptblock]::Create((irm yt.vcc.net))) -CsvPath C:\path\subscriptions.csv
#   & ([scriptblock]::Create((irm yt.vcc.net))) -PlaylistFolder C:\path\playlists
#
#   Unattended:
#   & ([scriptblock]::Create((irm yt.vcc.net))) -Account name@gmail.com `
#       -Import Playlists -PlaylistFolder C:\path\playlists -Yes
#
# Parameters (all optional):
#   -Account         Saved sign-in to use, by email (skips the
#                    account menu)
#   -Import          Subscriptions or Playlists (skips the import
#                    menu and exits when done)
#   -Yes             No prompts: imports everything unfinished.
#                    Needs -Account, -Import and the matching path
#   -CsvPath         Takeout subscriptions.csv (asked for if not
#                    given)
#   -PlaylistFolder  Takeout playlists folder (asked for if not
#                    given)
#   -DelaySeconds    Pause between additions (default 3)
#
# Notes:
#   Imports YouTube subscriptions and playlists into a Google
#   account from a Google Takeout export, using the YouTube Data
#   API v3.
#
#   How it works:
#     1. Finds the OAuth client (client_secrets.json). Uses the
#        one already saved by gyb-toolkit under
#        EdgeTools\gyb-personal if there is one, otherwise asks
#        for the client ID and secret once.
#     2. You pick a saved account or sign in to a new one. Sign-in
#        opens the browser and catches Google's reply on a local
#        loopback port. The sign-in is saved (DPAPI-protected,
#        this Windows user only) under EdgeTools\yt\accounts.
#     3. Subscriptions: reads the channel IDs from
#        subscriptions.csv, lists what the account already
#        follows, and only adds the missing ones.
#     4. Playlists: reads a Takeout "playlists" folder
#        (playlists.csv plus one <name>-videos.csv per playlist).
#        Creates each playlist with its original title,
#        description and privacy unless one with that title
#        already exists, then adds the missing videos in their
#        original order. Smallest playlists go first. Watch later
#        can't be written by the API, so it becomes a private
#        playlist named "Watch later (imported)". Videos that are
#        deleted, private or restricted are skipped and remembered
#        in EdgeTools\yt\unavailable-videos_<email>.txt, so they
#        aren't retried. Delete that file to try them again.
#        "Precondition check failed" can be temporary, so it takes
#        failures on two different days (kept in
#        precondition-failures_<email>.txt) before a video is
#        marked unavailable.
#   Re-running either import after a stop picks up where it left
#   off.
#
#     - Needs the YouTube Data API v3 enabled in the Cloud
#       project, and the account listed as a test user while the
#       app is in Testing mode.
#     - Each subscription, new playlist and playlist video costs
#       50 of the project's 10,000 daily quota units, so about 195
#       fit in one day. Quota resets at midnight Pacific. A large
#       playlist folder takes several days of runs.
#     - YouTube may refuse with "too many recent subscriptions".
#       The script stops there; run it again in a few hours.
#     - Sign-ins for an app in Testing mode expire after 7 days.
#       The script asks you to sign in again when that happens.
#
# Changelog:
#   1.7 - House style: standard header, menu options at the left
#         edge in white, DarkCyan separator lines. No change to
#         what it does
#   1.6 - Renamed from yt-toolkit.ps1 to yt-tools.ps1. Log files
#         are now named yt-tools_<date>.log. Saved sign-ins and
#         data stay in EdgeTools\yt.
#   1.5 - New flags -Account, -Import and -Yes, so an import can
#         run without any prompts, for example from Task
#         Scheduler. With -Yes, a sign-in that no longer works
#         stops the script instead of opening a browser.
#   1.4 - A video refused with "Precondition check failed" is only
#         marked unavailable after failing on two different days.
#         After the first failure it is left alone for the rest of
#         that day. Videos already known to be unavailable are no
#         longer retried in later playlists of the same run.
#   1.3 - Quota, rate limit and missing-channel errors are now
#         explained in plain words while checking the account too,
#         not only while adding. HTML is stripped from Google's
#         messages. Videos refused with "Precondition check
#         failed" are skipped and remembered as unavailable.
#   1.2 - When YouTube answers "Requested entity already exists"
#         (it does this on new playlists), wait, check whether the
#         video went in, and add it again only if it didn't.
#   1.1 - New menu option: import playlists from a Takeout
#         playlists folder, smallest first, keeping title,
#         description, privacy and video order. Watch later
#         becomes "Watch later (imported)". Unavailable videos are
#         skipped and remembered per account.
#   1.0 - First version: import subscriptions from a Takeout CSV,
#         skipping channels the account already follows.
# ==============================================================
param(
    [string]$CsvPath,
    [string]$PlaylistFolder,
    [string]$Account,
    [string]$Import,
    [switch]$Yes,
    [int]$DelaySeconds = 3
)

# ---- CONFIG --------------------------------------------------
$ScriptVersion  = '1.7'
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
# --------------------------------------------------------------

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
    Write-Host "YT TOOLS V$ScriptVersion" -ForegroundColor Cyan
    Write-Host 'YouTube subscription and playlist import' -ForegroundColor Gray
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host ''
}

function Read-Choice([string]$Prompt = 'Select') {
    Write-Host ('-' * 60) -ForegroundColor DarkCyan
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

# ---- OAuth client --------------------------------------------

function Get-OAuthClient {
    if (-not (Test-Path $ClientFile) -and (Test-Path $GybClientFile)) {
        Copy-Item $GybClientFile $ClientFile
        Write-Info 'Using the OAuth client saved by gyb-toolkit.'
    }
    if (-not (Test-Path $ClientFile)) {
        if ($Yes) { Write-Fail 'No OAuth client saved yet. Run yt-tools without -Yes once to set it up.'; return $null }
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

# ---- Sign-in -------------------------------------------------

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
    } catch {
        $script:TokenError = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $script:TokenError = $_.ErrorDetails.Message -replace '\s+', ' ' }
        return $false
    }
}

function Open-SavedAccount([string]$Path, $Client) {
    try {
        $j = Get-Content $Path -Raw | ConvertFrom-Json
        $acct = [pscustomobject]@{ email = $j.email; channel = $j.channel; refresh_token = (Unprotect-Text $j.token)
                                   access_token = $null; client = $Client }
    } catch { Write-Fail "Could not read the saved sign-in for $(Split-Path $Path -Leaf)."; return $null }
    if (Update-AccessToken $acct) { Write-Ok "Signed in as $($acct.email)."; return $acct }
    if ($Yes) {
        Write-Fail "The saved sign-in for $($acct.email) did not work: $script:TokenError"
        Write-Warn 'If it has expired (Testing-mode sign-ins last 7 days), run yt-tools without -Yes and sign in again.'
        return $null
    }
    Write-Warn "The saved sign-in for $($acct.email) has expired (Testing-mode sign-ins last 7 days)."
    Write-Info 'Sign in again.'
    return (New-SignIn $Client)
}

function Get-NamedAccount([string]$Email, $Client) {
    $file = @(Get-ChildItem $AccountsDir -Filter '*.json' -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -eq $Email })
    if (-not $file.Count) { Write-Fail "No saved sign-in for $Email. Run yt-tools without flags and sign in first."; return $null }
    $a = Open-SavedAccount $file[0].FullName $Client
    if (-not $a) { return $null }
    if ($a.email -ne $Email) { Write-Fail "Signed in as $($a.email), not $Email. Nothing was imported."; return $null }
    $script:Session = $a
    return $a
}

function Select-Account($Client) {
    while ($true) {
        $saved = @(Get-ChildItem $AccountsDir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
        Write-Host 'Account to import into:' -ForegroundColor White
        for ($i = 0; $i -lt $saved.Count; $i++) {
            Write-Host ("{0}) {1}" -f ($i + 1), $saved[$i].BaseName) -ForegroundColor White
        }
        Write-Host 'N) Sign in to another account' -ForegroundColor White
        if ($saved.Count) { Write-Host 'R) Remove a saved sign-in' -ForegroundColor White }
        Write-Host 'Q) Quit' -ForegroundColor White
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

# ---- API -----------------------------------------------------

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
                    if ($e.message) { $message = [Net.WebUtility]::HtmlDecode(($e.message -replace '<[^>]+>', '')) }
                } catch {}
            }
            if ($status -eq 401 -and $try -eq 1 -and (Update-AccessToken $script:Session)) { continue }
            return [pscustomobject]@{ Ok = $false; Data = $null; Status = $status; Reason = $reason; Message = $message }
        }
    }
}

function Get-StopReason($R) {
    if ($R.Reason -match 'quotaExceeded|dailyLimitExceeded') {
        return 'The project hit its daily YouTube quota. Run again after midnight Pacific to continue.'
    }
    if ($R.Reason -match 'subscriberNotFound|youtubeSignupRequired|channelNotFound') {
        return 'This account has no YouTube channel yet. Sign in at youtube.com once, create the channel, then run again.'
    }
    if ($R.Message -match 'Too many recent' -or $R.Reason -match 'rateLimitExceeded') {
        return 'YouTube is limiting new additions for now. Run again in a few hours to continue.'
    }
    if ($R.Status -eq 401 -or $R.Reason -match 'insufficientPermissions') {
        return "Google refused the sign-in: $($R.Message)"
    }
    return ''
}

function Write-ListError([string]$What, $R) {
    $stop = Get-StopReason $R
    if ($stop) { Write-Warn $stop } else { Write-Fail "Could not list ${What}: $($R.Message)" }
}

function Get-CurrentSubscriptions {
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    $page = ''
    do {
        $uri = 'https://www.googleapis.com/youtube/v3/subscriptions?part=snippet&mine=true&maxResults=50'
        if ($page) { $uri += "&pageToken=$page" }
        $r = Invoke-YtApi -Method Get -Uri $uri
        if (-not $r.Ok) { Write-ListError 'current subscriptions' $r; return $null }
        foreach ($it in $r.Data.items) { [void]$ids.Add($it.snippet.resourceId.channelId) }
        $page = $r.Data.nextPageToken
    } while ($page)
    return ,$ids
}

# ---- Import --------------------------------------------------

function Read-TakeoutCsv([string]$Path) {
    $rows = Import-Csv -Path $Path
    if (-not $rows -or -not ($rows[0].PSObject.Properties.Name -contains 'Channel Id')) {
        Write-Fail 'That file has no "Channel Id" column. Use subscriptions.csv from Takeout.'
        return $null
    }
    $seen = New-Object Collections.Hashtable ([StringComparer]::Ordinal)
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
    $go = if ($Yes) { 'y' } else { Read-Choice "Subscribe $($Acct.email) to $($todo.Count) channels? (y/N)" }
    if ($go -notmatch '^[Yy]') { Write-Info 'Cancelled.'; return }

    $added = 0; $dupes = 0; $gone = 0; $failed = 0; $stopped = ''
    for ($i = 0; $i -lt $todo.Count; $i++) {
        $ch = $todo[$i]
        $label = "($($i + 1)/$($todo.Count)) $($ch.Title)"
        $body = @{ snippet = @{ resourceId = @{ kind = 'youtube#channel'; channelId = $ch.Id } } }
        $r = Invoke-YtApi -Method Post -Uri 'https://www.googleapis.com/youtube/v3/subscriptions?part=snippet' -Body $body

        if ($r.Ok) { $added++; Write-Ok $label }
        elseif ($r.Reason -eq 'subscriptionDuplicate') { $dupes++; Write-Info "$label already followed." }
        elseif ($stop = Get-StopReason $r) { $stopped = $stop }
        elseif ($r.Message -match 'maximum number of subscriptions') {
            $stopped = 'The account has reached the YouTube subscription limit.'
        }
        elseif ($r.Status -eq 404) { $gone++; Write-Warn "$label skipped: channel no longer exists ($($ch.Id))." }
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

# ---- Playlists -----------------------------------------------

function Get-CleanText([string]$Text, [int]$Max) {
    $t = ($Text -replace '[<>]', '').Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max) }
    return $t
}

function Read-PlaylistFolder([string]$Folder) {
    $meta = @{}
    $metaFile = Join-Path $Folder 'playlists.csv'
    if (Test-Path $metaFile) {
        $rows = @(Import-Csv $metaFile)
        if ($rows.Count) {
            $names = $rows[0].PSObject.Properties.Name
            $tCol = $names | Where-Object { $_ -match 'title' -and $_ -notmatch 'language' } | Select-Object -First 1
            $dCol = $names | Where-Object { $_ -match 'description' -and $_ -notmatch 'language' } | Select-Object -First 1
            $vCol = $names | Where-Object { $_ -match 'visibility|privacy' } | Select-Object -First 1
            if ($tCol) {
                foreach ($r in $rows) {
                    $t = "$($r.$tCol)".Trim()
                    if (-not $t) { continue }
                    $meta[$t.ToLowerInvariant()] = [pscustomobject]@{
                        Title       = $t
                        Description = $(if ($dCol) { "$($r.$dCol)" } else { '' })
                        Privacy     = $(if ($vCol) { "$($r.$vCol)".Trim().ToLowerInvariant() } else { '' })
                    }
                }
            }
        }
    } else {
        Write-Warn 'No playlists.csv in that folder. Titles come from the file names and playlists are made private.'
    }

    $list = New-Object System.Collections.Generic.List[object]
    foreach ($f in @(Get-ChildItem -Path $Folder -Filter '*.csv' -File | Where-Object { $_.Name -ne 'playlists.csv' })) {
        $base = ($f.BaseName -replace '-videos$', '').Trim()
        $ids = New-Object System.Collections.Generic.List[string]
        $seen = New-Object Collections.Hashtable ([StringComparer]::Ordinal)
        foreach ($line in (Get-Content -Path $f.FullName)) {
            $first = $line.Split(',')[0].Trim().Trim('"')
            if ($first -cmatch '^[A-Za-z0-9_-]{11}$' -and -not $seen.ContainsKey($first)) {
                $seen[$first] = $true
                $ids.Add($first)
            }
        }
        $m = $meta[$base.ToLowerInvariant()]
        $title = if ($m) { $m.Title } else { $base }
        $desc = if ($m) { $m.Description } else { '' }
        $privacy = if ($m -and $m.Privacy -in @('public', 'unlisted', 'private')) { $m.Privacy } else { 'private' }
        if ($base -match '^watch later$') { $title = 'Watch later (imported)'; $privacy = 'private' }
        $list.Add([pscustomobject]@{
            Title = (Get-CleanText $title 150); Description = (Get-CleanText $desc 5000); Privacy = $privacy
            Videos = $ids; Id = ''; Todo = @()
        })
    }
    return ,$list
}

function Get-MyPlaylists {
    $map = @{}
    $page = ''
    do {
        $uri = 'https://www.googleapis.com/youtube/v3/playlists?part=snippet&mine=true&maxResults=50'
        if ($page) { $uri += "&pageToken=$page" }
        $r = Invoke-YtApi -Method Get -Uri $uri
        if (-not $r.Ok) { Write-ListError "the account's playlists" $r; return $null }
        foreach ($it in $r.Data.items) {
            $k = "$($it.snippet.title)".Trim().ToLowerInvariant()
            if (-not $map.ContainsKey($k)) { $map[$k] = $it.id }
        }
        $page = $r.Data.nextPageToken
    } while ($page)
    return $map
}

function Get-PlaylistVideoIds([string]$PlaylistId) {
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    $page = ''
    do {
        $uri = "https://www.googleapis.com/youtube/v3/playlistItems?part=contentDetails&maxResults=50&playlistId=$PlaylistId"
        if ($page) { $uri += "&pageToken=$page" }
        $r = Invoke-YtApi -Method Get -Uri $uri
        if (-not $r.Ok) { Write-ListError "a playlist's videos" $r; return $null }
        foreach ($it in $r.Data.items) { [void]$ids.Add($it.contentDetails.videoId) }
        $page = $r.Data.nextPageToken
    } while ($page)
    return ,$ids
}

function Test-VideoInPlaylist([string]$PlaylistId, [string]$VideoId) {
    $r = Invoke-YtApi -Method Get -Uri "https://www.googleapis.com/youtube/v3/playlistItems?part=id&maxResults=1&playlistId=$PlaylistId&videoId=$VideoId"
    return ($r.Ok -and @($r.Data.items).Count -gt 0)
}

function Save-Strikes([string]$Path, $Strikes) {
    $lines = @($Strikes.Keys | Sort-Object | ForEach-Object { "$_,$($Strikes[$_])" })
    [IO.File]::WriteAllLines($Path, [string[]]$lines)
}

function Read-Selection([string]$Text, [int]$Max) {
    $picked = New-Object System.Collections.Generic.List[int]
    foreach ($part in $Text.Split(',')) {
        $p = $part.Trim()
        if ($p -match '^(\d+)-(\d+)$') { $from = [int]$Matches[1]; $to = [int]$Matches[2] }
        elseif ($p -match '^\d+$') { $from = [int]$p; $to = [int]$p }
        else { return $null }
        if ($from -lt 1 -or $to -gt $Max -or $from -gt $to) { return $null }
        for ($i = $from; $i -le $to; $i++) { if (-not $picked.Contains($i)) { $picked.Add($i) } }
    }
    return ,$picked
}

function Start-PlaylistImport($Acct) {
    $folder = $PlaylistFolder
    while (-not $folder) {
        $folder = (Read-Host 'Path to the Takeout playlists folder (drag the folder here)').Trim().Trim('"').Trim("'")
        if ($folder -and -not (Test-Path $folder -PathType Container)) { Write-Warn 'Folder not found.'; $folder = '' }
    }
    if (-not (Test-Path $folder -PathType Container)) { Write-Fail "Folder not found: $folder"; return }

    $pls = Read-PlaylistFolder $folder
    if (-not $pls.Count) { Write-Fail 'No playlist CSV files in that folder.'; return }
    Write-Info "$($pls.Count) playlists in the folder."

    $skipFile = Join-Path $DataDir "unavailable-videos_$($Acct.email).txt"
    $skip = New-Object 'System.Collections.Generic.HashSet[string]'
    if (Test-Path $skipFile) { foreach ($l in (Get-Content $skipFile)) { if ($l.Trim()) { [void]$skip.Add($l.Trim()) } } }

    # Precondition failures so far: video ID -> date of the first failure
    $strikeFile = Join-Path $DataDir "precondition-failures_$($Acct.email).txt"
    $strikes = New-Object Collections.Hashtable ([StringComparer]::Ordinal)
    if (Test-Path $strikeFile) {
        foreach ($l in (Get-Content $strikeFile)) {
            $f = $l.Trim().Split(',')
            if ($f.Count -eq 2) { $strikes[$f[0]] = $f[1] }
        }
    }
    $today = Get-Date -Format 'yyyy-MM-dd'

    Write-Info "Checking the account's playlists..."
    $mine = Get-MyPlaylists
    if ($null -eq $mine) { return }
    foreach ($p in $pls) {
        $have = $null
        $key = $p.Title.ToLowerInvariant()
        if ($mine.ContainsKey($key)) {
            $p.Id = $mine[$key]
            $have = Get-PlaylistVideoIds $p.Id
            if ($null -eq $have) { return }
        }
        $p.Todo = @($p.Videos | Where-Object { -not $skip.Contains($_) -and -not ($have -and $have.Contains($_)) })
    }

    $pls = @($pls | Sort-Object { $_.Videos.Count }, Title)
    Write-Host ''
    Write-Host 'Playlists, smallest first:' -ForegroundColor White
    for ($i = 0; $i -lt $pls.Count; $i++) {
        $p = $pls[$i]
        $status = if (-not $p.Id) { "new, $($p.Todo.Count) to add" } elseif ($p.Todo.Count) { "$($p.Todo.Count) to add" } else { 'done' }
        $name = if ($p.Title.Length -gt 44) { $p.Title.Substring(0, 41) + '...' } else { $p.Title }
        $color = if ($status -eq 'done') { 'DarkGray' } else { 'Gray' }
        Write-Host ("  {0,2}) {1,-44} {2,5} videos  {3}" -f ($i + 1), $name, $p.Videos.Count, $status) -ForegroundColor $color
    }
    $pending = @($pls | Where-Object { -not $_.Id -or $_.Todo.Count })
    if (-not $pending.Count) { Write-Ok 'Nothing to add. Every playlist is already complete.'; return }

    Write-Host ''
    while ($true) {
        $sel = if ($Yes) { '' } else { Read-Choice 'Enter for all unfinished playlists, or numbers like 1,3-5' }
        if (-not $sel) { $chosen = $pending; break }
        $nums = Read-Selection $sel $pls.Count
        if ($nums) { $chosen = @($nums | Sort-Object | ForEach-Object { $pls[$_ - 1] } | Where-Object { -not $_.Id -or $_.Todo.Count }); break }
        Write-Warn 'Use numbers from the list, like 1,3-5.'
    }
    if (-not $chosen.Count) { Write-Ok 'Those playlists are already complete.'; return }

    $videos = @($chosen | ForEach-Object { $_.Todo } | Where-Object { $strikes[$_] -ne $today }).Count
    $newCount = @($chosen | Where-Object { -not $_.Id }).Count
    $units = ($videos + $newCount) * $QuotaPerInsert
    $days = [math]::Ceiling($units / $QuotaPerDay)
    Write-Info "$($chosen.Count) playlists ($newCount new), $videos videos to add, about $units quota units."
    if ($days -gt 1) { Write-Warn "That's about $days days of quota. Run this again each day after midnight Pacific until it's done." }
    $go = if ($Yes) { 'y' } else { Read-Choice "Import into $($Acct.email)? (y/N)" }
    if ($go -notmatch '^[Yy]') { Write-Info 'Cancelled.'; return }

    $added = 0; $gone = 0; $held = 0; $failed = 0; $made = 0; $doneLists = 0; $stopped = ''
    foreach ($p in $chosen) {
        Write-Host ''
        if (-not $p.Id) {
            $body = @{ snippet = @{ title = $p.Title; description = $p.Description }; status = @{ privacyStatus = $p.Privacy } }
            $r = Invoke-YtApi -Method Post -Uri 'https://www.googleapis.com/youtube/v3/playlists?part=snippet,status' -Body $body
            if (-not $r.Ok) {
                $stopped = Get-StopReason $r
                if ($stopped) { break }
                $failed++; Write-Fail "Could not create playlist $($p.Title): $($r.Message)"; continue
            }
            $p.Id = $r.Data.id; $made++
            Write-Ok "Created playlist $($p.Title) ($($p.Privacy))."
        }
        Write-Info "$($p.Title): adding $($p.Todo.Count) videos."
        $pAdded = 0; $pGone = 0; $pHeld = 0
        for ($i = 0; $i -lt $p.Todo.Count; $i++) {
            $vid = $p.Todo[$i]
            if ($skip.Contains($vid)) { $pGone++; continue }
            if ($strikes[$vid] -eq $today) { $pHeld++; continue }
            $body = @{ snippet = @{ playlistId = $p.Id; resourceId = @{ kind = 'youtube#video'; videoId = $vid } } }
            $r = Invoke-YtApi -Method Post -Uri 'https://www.googleapis.com/youtube/v3/playlistItems?part=snippet' -Body $body
            for ($retry = 1; $retry -le 2 -and -not $r.Ok -and ($r.Status -eq 409 -or $r.Message -match 'already exists'); $retry++) {
                Write-Log "    $vid got 'already exists', checking (try $retry)"
                Start-Sleep -Seconds 5
                if (Test-VideoInPlaylist $p.Id $vid) { $r = [pscustomobject]@{ Ok = $true }; break }
                $r = Invoke-YtApi -Method Post -Uri 'https://www.googleapis.com/youtube/v3/playlistItems?part=snippet' -Body $body
            }
            if ($r.Ok) {
                $pAdded++
                Write-Log "    added $vid"
                if ($strikes.ContainsKey($vid)) { $strikes.Remove($vid); Save-Strikes $strikeFile $strikes }
            }
            elseif ($stop = Get-StopReason $r) { $stopped = $stop; break }
            elseif ($r.Reason -match 'playlistContainsMaximumNumberOfVideos') {
                Write-Host ''; Write-Warn "$($p.Title) is full (5,000 videos)."; break
            }
            elseif (($r.Reason -match 'failedPrecondition' -or $r.Message -match 'Precondition check failed') -and -not $strikes.ContainsKey($vid)) {
                $pHeld++
                $strikes[$vid] = $today
                Save-Strikes $strikeFile $strikes
                Write-Log "    refused $vid ($($r.Message)), will try once more on a later day"
            }
            elseif ($r.Status -eq 404 -or $r.Reason -match 'videoNotFound|forbidden|failedPrecondition' -or $r.Message -match 'Precondition check failed') {
                $pGone++
                [void]$skip.Add($vid)
                if ($strikes.ContainsKey($vid)) { $strikes.Remove($vid); Save-Strikes $strikeFile $strikes }
                Add-Content -Path $skipFile -Value $vid -Encoding ASCII
                Write-Log "    unavailable $vid ($($r.Reason): $($r.Message))"
            }
            else { $failed++; Write-Host ''; Write-Fail "Video $vid failed: $($r.Message)" }
            Write-Host ("`r    {0}/{1} done, {2} unavailable " -f ($i + 1), $p.Todo.Count, $pGone) -NoNewline
            if ($i -lt $p.Todo.Count - 1 -and $DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }
        }
        if ($p.Todo.Count) { Write-Host ("`r    {0}/{1} done, {2} unavailable " -f $i, $p.Todo.Count, $pGone) }
        $added += $pAdded; $gone += $pGone; $held += $pHeld
        if ($stopped) { break }
        $doneLists++
        Write-Ok "$($p.Title): added $pAdded$(if ($pGone) { ", $pGone unavailable (deleted, private or restricted)" })$(if ($pHeld) { ", $pHeld refused, to retry on a later day" })."
    }

    Write-Host ''
    if ($stopped) { Write-Warn $stopped }
    Write-Info "Playlists created $made, finished $doneLists of $($chosen.Count). Videos added $added, unavailable $gone, to retry later $held, failed $failed."
    if ($stopped -or $failed) { Write-Info 'Running the playlist import again only adds what is still missing.' }
    elseif ($held) { Write-Info 'Run the import again tomorrow or later to retry the refused videos.' }
    else { Write-Ok 'Playlist import finished.' }
}

# ---- Main ----------------------------------------------------

function Invoke-Main {
    Show-Header
    foreach ($d in @($DataDir, $AccountsDir, $LogDir)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $script:LogFile = Join-Path $LogDir ("yt-tools_{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Write-Log "yt-tools v$ScriptVersion started"

    if ($Import -and $Import -notin @('Subscriptions', 'Playlists')) {
        Write-Fail '-Import must be Subscriptions or Playlists.'; return
    }
    if ($Yes) {
        if (-not $Account -or -not $Import) { Write-Fail '-Yes also needs -Account and -Import.'; return }
        if ($Import -eq 'Playlists' -and -not $PlaylistFolder) { Write-Fail '-Yes also needs -PlaylistFolder.'; return }
        if ($Import -eq 'Subscriptions' -and -not $CsvPath) { Write-Fail '-Yes also needs -CsvPath.'; return }
    }

    $client = Get-OAuthClient
    if (-not $client) { return }
    Write-Host ''

    $acct = if ($Account) { Get-NamedAccount $Account $client } else { Select-Account $client }
    if (-not $acct) { return }
    Write-Host ''

    if ($Import) {
        if ($Import -eq 'Playlists') { Start-PlaylistImport $acct } else { Start-Import $acct }
        Write-Host ''
        Write-Info "Log: $script:LogFile"
        return
    }

    while ($true) {
        Write-Host 'What to import:' -ForegroundColor White
        Write-Host '1) Subscriptions (subscriptions.csv)' -ForegroundColor White
        Write-Host '2) Playlists (Takeout playlists folder)' -ForegroundColor White
        Write-Host 'Q) Quit' -ForegroundColor White
        $c = Read-Choice
        Write-Host ''
        if ($c -eq '1') { Start-Import $acct }
        elseif ($c -eq '2') { Start-PlaylistImport $acct }
        elseif ($c -match '^[Qq]$') { break }
        else { Write-Warn 'Not an option.'; continue }
        Write-Host ''
    }
    Write-Info "Log: $script:LogFile"
}

Invoke-Main
