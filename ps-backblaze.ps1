# ==============================================================
# backblaze.ps1 - Backblaze B2 upload
# Edge Integrated - Edge Tools
#
# Usage:
#   irm backblaze.vcc.net | iex
#   & ([scriptblock]::Create((irm backblaze.vcc.net))) -Bucket my-bucket -Path /path/to/dir
#   ./backblaze.ps1 <AppId> <AppKey> <Bucket> <Path> -Prefix backups/2026-12/
#
# Parameters (all optional, prompted for if omitted). With the first
# four given there are no prompts at all:
#   -AppId       B2 application key ID
#   -AppKey      B2 application key
#   -Bucket      Bucket ID or name
#   -Path        Local file, or folder uploaded recursively
#   -Prefix      Remote path prefix, e.g. backups/2026-12/
#   -Mode        auto | rclone | native (default auto)
#   -BucketName  Bucket name for rclone, if it can't be looked up
#   -Cutoff      auto: warn if native has to send a file this big (bytes)
#   -SkipHash    rclone: --b2-disable-checksum (no full-file SHA-1)
#   -ChunkSize   rclone chunk size (default 96M)
#   -Transfers   rclone parallel transfers (default 4)
#   -NoInstall   Don't download rclone if it's missing
#
# Modes:
#   auto    Prefer rclone, downloading a portable copy if there isn't
#           one. Falls back to native.
#   rclone  Multipart upload, best for large files. Stops if unavailable
#   native  B2 API directly. One request per file, 5 GB max
#
# Notes:
#   Runs on Windows, macOS and Linux (Windows PowerShell 5.1 or
#   PowerShell 7+). No admin, Homebrew, jq or python needed.
#   Blocks idle sleep while running on Windows and macOS.
#   Run as a file, the exit code is 0 on success and 1 on failure.
#
#   Data folder: %LOCALAPPDATA%\EdgeTools\backblaze on Windows,
#   ~/.local/share/EdgeTools/backblaze elsewhere. Holds portable
#   rclone and an empty rclone.conf. Credentials are never saved;
#   rclone gets them through its environment.
#
#   ASCII only, so it survives irm | iex without charset issues.
#
# Changelog:
#   1.4 - Bars and menus keep their colors on Mac and Linux terminals
#         whose theme remaps DarkCyan or White
#   1.3 - Runs on macOS and Linux, replacing mac-upload-b2.sh. Added
#         its command-line options, and exit codes when run as a file.
#         Native: an unreadable file no longer stops the whole upload
#   1.2 - Block sleep at launch, before prompts (doubles as a keep-awake tool)
#   1.1 - Block idle sleep while uploading (SetThreadExecutionState, no admin)
#   1.0 - Initial PowerShell port of backblaze.sh v1.6 (interactive only)
# ==============================================================
param(
    [string]$AppId,
    [string]$AppKey,
    [string]$Bucket,
    [string]$Path,
    [string]$Prefix,
    [string]$Mode,
    [string]$BucketName,
    [string]$Cutoff,
    [switch]$SkipHash,
    [string]$ChunkSize,
    [string]$Transfers,
    [switch]$NoInstall
)

# Under irm | iex there's no script file, and exit would close the window
$RunFromFile = [bool]$MyInvocation.MyCommand.Path
$Outcome     = @{ Ok = $false }

& {

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---- CONFIG -----------------------------------------------------------------
$Version          = '1.4'
$DefaultMode      = 'auto'
$DefaultCutoff    = 209715200          # 200 MiB: auto mode warns above this on native
$DefaultChunk     = '96M'
$DefaultTransfers = 4
$RcloneUpCutoff   = '200M'
$NativeMaxBytes   = 5000000000         # B2 single-request upload limit
$OnWindows        = $env:OS -eq 'Windows_NT'
$DataRoot         = if ($OnWindows) { $env:LOCALAPPDATA } else { Join-Path $HOME '.local/share' }
$DataDir          = Join-Path (Join-Path $DataRoot 'EdgeTools') 'backblaze'
$RcloneDir        = Join-Path $DataDir 'rclone'
$RcloneExe        = if ($OnWindows) { 'rclone.exe' } else { 'rclone' }
$RcloneConf       = Join-Path $DataDir 'rclone.conf'
$RcloneUrl        = 'https://downloads.rclone.org/rclone-current-{0}-{1}.zip'   # OS, CPU
$B2AuthUrl        = 'https://api.backblazeb2.com/b2api/v2/b2_authorize_account'
# -----------------------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Net.Http

$IsPS7 = $PSVersionTable.PSVersion.Major -ge 6
$B2    = @{ Auth = $null; BucketId = ''; BucketName = ''; UploadUrl = ''; UploadToken = '' }
$Awake = @{ Proc = $null }
$Http  = New-Object System.Net.Http.HttpClient
$Http.Timeout = [Threading.Timeout]::InfiniteTimeSpan

# ---- output helpers ----------------------------------------------------------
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

function Write-Ok   ([string]$m) { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Info ([string]$m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn ([string]$m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err  ([string]$m) { Write-Host "[x] $m" -ForegroundColor Red }

# ---- sleep prevention ----------------------------------------------------------
function Set-KeepAwake([bool]$On) {
    # Windows: ES_CONTINUOUS (0x80000000) | ES_SYSTEM_REQUIRED (0x1). Display may still
    # turn off. Released automatically if this PowerShell process exits.
    try {
        if ($IsMacOS) {
            if ($On) {
                # -w: caffeinate also quits by itself if this process dies
                $Awake.Proc = Start-Process caffeinate -ArgumentList '-i', '-w', $PID -PassThru
                Write-Info 'Sleep blocked until this script ends or the window is closed.'
            } elseif ($Awake.Proc) {
                $Awake.Proc | Stop-Process -ErrorAction SilentlyContinue
            }
            return
        }
        if (-not $OnWindows) { return }
        if (-not ('EdgeTools.Power' -as [type])) {
            Add-Type -Namespace EdgeTools -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern uint SetThreadExecutionState(uint esFlags);
'@
        }
        $flags = if ($On) { [uint32]2147483649 } else { [uint32]2147483648 }
        if ([EdgeTools.Power]::SetThreadExecutionState($flags) -eq 0) { throw 'call returned 0' }
        if ($On) { Write-Info 'Sleep blocked until this script ends or the window is closed.' }
    } catch {
        if ($On) { Write-Warn "Could not block sleep: $($_.Exception.Message)" }
    }
}

# ---- prompt helpers ----------------------------------------------------------
function Read-Default([string]$Prompt, [string]$Default) {
    $label = if ($Default) { "$Prompt [$Default]" } else { $Prompt }
    $v = Read-Host $label
    if ([string]::IsNullOrWhiteSpace($v)) { return $Default }
    $v.Trim()
}

function Read-Required([string]$Prompt) {
    do { $v = (Read-Host $Prompt).Trim() } while (-not $v)
    $v
}

function Read-Secret([string]$Prompt) {
    do {
        $s = Read-Host $Prompt -AsSecureString
        $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
        try     { $v = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
    } while (-not $v)
    $v.Trim()
}

function Read-YesNo([string]$Prompt, [bool]$Default) {
    $hint = if ($Default) { 'Y/n' } else { 'y/N' }
    $v = Read-Host "$Prompt ($hint)"
    if ([string]::IsNullOrWhiteSpace($v)) { return $Default }
    $v.Trim() -match '^(y|yes)$'
}

# Returns the full path, or $null if it doesn't exist
function Resolve-LocalPath([string]$p) {
    # Strip quotes added by drag-and-drop / "Copy as path"
    $p = $p.Trim().Trim('"').Trim("'")
    if (-not $p) { return $null }
    # Dragging into a Mac terminal escapes spaces: /Volumes/My\ Drive
    if (-not $OnWindows -and -not (Test-Path -LiteralPath $p)) { $p = $p -replace '\\(.)', '$1' }
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    (Resolve-Path -LiteralPath $p).ProviderPath
}

function Read-LocalPath {
    while ($true) {
        $p    = Read-Host 'Local file or folder path'
        $full = Resolve-LocalPath $p
        if ($full) { return $full }
        Write-Warn "Not a file or directory: $p"
    }
}

function Format-Prefix([string]$p) {
    if (-not $p) { return '' }
    $p = $p.Replace('\', '/').TrimStart('/')
    if ($p -and -not $p.EndsWith('/')) { $p += '/' }
    $p
}

# ---- file helpers --------------------------------------------------------------
function Get-SourceFiles {
    if ($IsDir) {
        # Symlinks are skipped on macOS/Linux, same as rclone does
        Get-ChildItem -LiteralPath $LocalPath -File -Recurse -Force |
            Where-Object { $OnWindows -or $_.LinkType -ne 'SymbolicLink' } | Sort-Object FullName
    } else {
        Get-Item -LiteralPath $LocalPath -Force
    }
}

function Get-RemoteName($File) {
    if ($IsDir) {
        $root = $LocalPath.TrimEnd([IO.Path]::DirectorySeparatorChar)
        $rel  = $File.FullName.Substring($root.Length).TrimStart([IO.Path]::DirectorySeparatorChar)
    } else {
        $rel = $File.Name
    }
    # A backslash is a legal filename character outside Windows
    if ($OnWindows) { $rel = $rel.Replace('\', '/') }
    $Prefix + $rel
}

function ConvertTo-B2Name([string]$Name) {
    # B2 wants UTF-8 percent-encoding; '/' stays literal
    ($Name -split '/' | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
}

function ConvertTo-ArgString([string[]]$Items) {
    # Quoting for ProcessStartInfo.Arguments (.NET parses it the same on every OS)
    ($Items | ForEach-Object {
        if ($_ -and $_ -notmatch '[\s"]') { $_ }
        else { '"' + (($_ -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"' }
    }) -join ' '
}

# ---- B2 API ------------------------------------------------------------------
function Get-B2ErrorMessage($ErrRecord) {
    $msg = $ErrRecord.ErrorDetails.Message
    if ($msg) {
        try { $j = $msg | ConvertFrom-Json; if ($j.message) { return $j.message } } catch { }
        return $msg
    }
    $ErrRecord.Exception.Message
}

function Invoke-B2Rest([hashtable]$Params) {
    # PS7 rejects B2's raw (scheme-less) Authorization tokens without this
    if ($IsPS7) { $Params.SkipHeaderValidation = $true }
    $Params.UseBasicParsing = $true
    Invoke-RestMethod @Params
}

function Invoke-B2Api([string]$Name, [hashtable]$Body) {
    try {
        Invoke-B2Rest @{
            Uri         = "$($B2.Auth.apiUrl)/b2api/v2/$Name"
            Method      = 'Post'
            Headers     = @{ Authorization = $B2.Auth.authorizationToken }
            ContentType = 'application/json'
            Body        = ($Body | ConvertTo-Json -Compress)
        }
    } catch {
        throw "$Name failed: $(Get-B2ErrorMessage $_)"
    }
}

function Connect-B2 {
    Write-Info 'Authorizing B2 account...'
    $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${AppId}:${AppKey}"))
    try {
        $B2.Auth = Invoke-B2Rest @{ Uri = $B2AuthUrl; Method = 'Get'; Headers = @{ Authorization = "Basic $basic" } }
    } catch {
        throw "Authorization failed: $(Get-B2ErrorMessage $_)"
    }
    # Restricted keys often include the allowed bucket name/id
    $allowed = $B2.Auth.allowed
    if ($allowed) {
        if (-not $B2.BucketName -and $allowed.bucketName) { $B2.BucketName = $allowed.bucketName }
        if ($allowed.bucketId) { $B2.BucketId = $allowed.bucketId }
    }
}

function Resolve-B2Bucket {
    # BucketRef may be an id or a name. Native wants id; rclone wants name.
    if ($BucketRef -match '^[0-9a-fA-F]{16,}$') {
        if (-not $B2.BucketId) { $B2.BucketId = $BucketRef }
    } elseif (-not $B2.BucketName) {
        $B2.BucketName = $BucketRef
    }
    if ($B2.BucketName -and $B2.BucketId) { return }

    try {
        $buckets = @((Invoke-B2Api 'b2_list_buckets' @{ accountId = $B2.Auth.accountId }).buckets)
    } catch {
        Write-Warn $_.Exception.Message
        return
    }
    if (-not $B2.BucketName -and $B2.BucketId) {
        $m = $buckets | Where-Object { $_.bucketId -eq $B2.BucketId } | Select-Object -First 1
        if ($m) { $B2.BucketName = $m.bucketName }
    }
    if (-not $B2.BucketId -and $B2.BucketName) {
        $m = $buckets | Where-Object { $_.bucketName -eq $B2.BucketName } | Select-Object -First 1
        if ($m) { $B2.BucketId = $m.bucketId }
    }
}

function Update-UploadUrl {
    $r = Invoke-B2Api 'b2_get_upload_url' @{ bucketId = $B2.BucketId }
    if (-not $r.uploadUrl -or -not $r.authorizationToken) { throw 'Failed to get upload URL.' }
    $B2.UploadUrl   = $r.uploadUrl
    $B2.UploadToken = $r.authorizationToken
}

# ---- native backend --------------------------------------------------------------
function Send-B2File($File, [string]$RemoteName) {
    $size = $File.Length
    Write-Info "-> $RemoteName  ($size bytes)  [native]"
    if ($size -gt $NativeMaxBytes) {
        Write-Err '     Larger than the 5 GB single-request limit. Use rclone mode.'
        return $false
    }
    # .NET rather than Get-FileHash, which can't open names containing a backslash
    $stream = $null
    $hasher = [Security.Cryptography.SHA1]::Create()
    try {
        $stream = [IO.File]::OpenRead($File.FullName)
        $sha1   = [BitConverter]::ToString($hasher.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
    } catch {
        Write-Err "     Can't read file: $($_.Exception.Message)"
        return $false
    } finally {
        if ($stream) { $stream.Dispose() }
        $hasher.Dispose()
    }
    $encoded = ConvertTo-B2Name $RemoteName

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $stream = $null; $req = $null; $resp = $null; $code = 0; $text = ''
        try {
            $stream  = [IO.File]::OpenRead($File.FullName)
            $content = New-Object System.Net.Http.StreamContent($stream, 1MB)
            $content.Headers.ContentType   = New-Object System.Net.Http.Headers.MediaTypeHeaderValue('application/octet-stream')
            $content.Headers.ContentLength = $size
            $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $B2.UploadUrl)
            $req.Content = $content
            [void]$req.Headers.TryAddWithoutValidation('Authorization', $B2.UploadToken)
            [void]$req.Headers.TryAddWithoutValidation('X-Bz-File-Name', $encoded)
            [void]$req.Headers.TryAddWithoutValidation('X-Bz-Content-Sha1', $sha1)
            $resp = $Http.SendAsync($req).GetAwaiter().GetResult()
            $code = [int]$resp.StatusCode
            $text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        } catch {
            $text = $_.Exception.Message
        } finally {
            if ($resp)   { $resp.Dispose() }
            if ($req)    { $req.Dispose() }
            if ($stream) { $stream.Dispose() }
        }

        if ($code -ge 200 -and $code -lt 300) {
            $fileId = $null
            try { $fileId = ($text | ConvertFrom-Json).fileId } catch { }
            if ($fileId) { Write-Ok "     $fileId"; return $true }
            Write-Err '     Unexpected 2xx without fileId'
            return $false
        }

        $msg = $text
        try { $j = $text | ConvertFrom-Json; if ($j.message) { $msg = $j.message } } catch { }
        Write-Warn "     HTTP $code (attempt $attempt) $msg"

        # Network errors, expired token, timeouts, throttling, server errors: new URL + retry
        if ($code -eq 0 -or $code -in 401, 408, 429 -or $code -ge 500) {
            try { Update-UploadUrl } catch { Write-Err "     $($_.Exception.Message)"; return $false }
            continue
        }
        return $false
    }
    $false
}

function Invoke-NativeBackend {
    if (-not $B2.BucketId) {
        Write-Err 'Could not resolve bucket id for native backend.'
        return $false
    }
    $files = @(Get-SourceFiles)
    if ($files.Count -eq 0) {
        Write-Warn "No files found under '$LocalPath'."
        return $false
    }
    Write-Info 'Retrieving upload URL...'
    Update-UploadUrl
    Write-Info 'Starting B2 upload via native API...'
    Write-Info "Source: $LocalPath"
    if ($Prefix) { Write-Info "Prefix: $Prefix" }

    $ok = 0; $fail = 0
    foreach ($f in $files) {
        if (Send-B2File $f (Get-RemoteName $f)) { $ok++ }
        else { $fail++; Write-Err "     Failed: $($f.FullName)" }
    }
    Write-Host ''
    $line = "Done. Uploaded $ok / $($files.Count) file(s). Failed: $fail"
    if ($fail -eq 0) { Write-Ok $line } else { Write-Err $line }
    $fail -eq 0
}

# ---- rclone backend --------------------------------------------------------------
function Find-Rclone {
    $cmd = Get-Command rclone -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    # Homebrew folders are often missing from PATH
    foreach ($p in (Join-Path $RcloneDir $RcloneExe), '/opt/homebrew/bin/rclone', '/usr/local/bin/rclone') {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $null
}

function Install-Rclone {
    $os  = if ($OnWindows) { 'windows' } elseif ($IsMacOS) { 'osx' } else { 'linux' }
    $cpu = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 }
           elseif ($OnWindows) { $env:PROCESSOR_ARCHITECTURE }
           else { [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture }
    $arch = switch ($cpu) { 'ARM64' { 'arm64' } 'x86' { '386' } 'Arm' { 'arm-v7' } default { 'amd64' } }
    $url  = $RcloneUrl -f $os, $arch
    $tmp  = Join-Path ([IO.Path]::GetTempPath()) ("rclone-" + [guid]::NewGuid().ToString('N'))
    $zip  = "$tmp.zip"
    Write-Info "rclone not found. Downloading portable rclone ($os $arch)..."
    try {
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
        Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
        $exe = Get-ChildItem -LiteralPath $tmp -Recurse -File -Filter $RcloneExe | Select-Object -First 1
        if (-not $exe) { throw "$RcloneExe not found in archive." }
        New-Item -ItemType Directory -Path $RcloneDir -Force | Out-Null
        Copy-Item -LiteralPath $exe.FullName -Destination (Join-Path $RcloneDir $RcloneExe) -Force
        if (-not $OnWindows) { & chmod +x (Join-Path $RcloneDir $RcloneExe) }   # unzipping drops this
        Write-Ok "rclone installed to $RcloneDir"
        return $true
    } catch {
        Write-Warn "rclone download failed: $($_.Exception.Message)"
        return $false
    } finally {
        Remove-Item -LiteralPath $zip, $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-RcloneBin {
    $bin = Find-Rclone
    if ($bin) { return $bin }
    if ($NoInstall) { Write-Warn 'rclone not found and -NoInstall was set.'; return $null }
    if (Install-Rclone) { return (Find-Rclone) }
    $null
}

function Invoke-RcloneBackend {
    if (-not $B2.BucketName) {
        Write-Err 'rclone needs a bucket name. Enter a name as the bucket, or set -BucketName.'
        return $false
    }
    $dest = (":b2:$($B2.BucketName)/$Prefix").TrimEnd('/')

    New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
    if (-not (Test-Path -LiteralPath $RcloneConf)) { New-Item -ItemType File -Path $RcloneConf | Out-Null }

    $rcArgs = @()
    if ($IsDir) { $rcArgs += 'copy', $LocalPath, $dest }
    else        { $rcArgs += 'copyto', $LocalPath, "$dest/$(Split-Path -Leaf $LocalPath)" }
    $rcArgs += '--b2-chunk-size', $ChunkSize,
               '--b2-upload-cutoff', $RcloneUpCutoff,
               '--transfers', "$Transfers",
               '--checkers', '8',
               '--stats', '10s',
               '--stats-one-line',
               '-P',
               '--config', $RcloneConf
    if ($SkipHash) {
        $rcArgs += '--b2-disable-checksum'
        Write-Info 'rclone checksums disabled for large files (skip hash).'
    }

    Write-Info 'Starting B2 upload via rclone...'
    Write-Info "Source: $LocalPath"
    Write-Info "Dest:   $dest"
    Write-Info "Chunk:  $ChunkSize   Transfers: $Transfers"

    # Run attached to this console (live -P progress); credentials only in the
    # child's environment, never on the command line or in a config file.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName        = $RcloneBin
    $psi.Arguments       = ConvertTo-ArgString $rcArgs
    $psi.UseShellExecute = $false
    $psi.EnvironmentVariables['RCLONE_B2_ACCOUNT'] = $AppId
    $psi.EnvironmentVariables['RCLONE_B2_KEY']     = $AppKey
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.WaitForExit()

    if ($proc.ExitCode -ne 0) {
        Write-Err "rclone exited with code $($proc.ExitCode)."
        return $false
    }
    Write-Ok 'rclone upload complete.'
    $true
}

# ==== main ====================================================================
try {
    $bar = '=' * 60
    Write-Host ''
    Write-Color $bar DarkCyan
    Write-Host "B2 UPLOAD V$Version" -ForegroundColor Cyan
    Write-Color $bar DarkCyan
    Write-Host ''

    # Check what was passed in before asking for anything
    if ($Mode -eq 'curl') { $Mode = 'native' }      # name used by the old bash version
    if ($Mode -and $Mode -notin 'auto', 'rclone', 'native') { throw "-Mode must be auto, rclone or native (got '$Mode')." }
    if ($Cutoff -and $Cutoff -notmatch '^\d+$')           { throw '-Cutoff must be a number of bytes.' }
    if ($Transfers -and $Transfers -notmatch '^[1-9]\d*$') { throw '-Transfers must be a number above 0.' }
    if ($Path) {
        $LocalPath = Resolve-LocalPath $Path
        if (-not $LocalPath) { throw "Not a file or directory: $Path" }
    }

    Set-KeepAwake $true

    $Ask         = -not ($AppId -and $AppKey -and $Bucket -and $Path)
    $AskAdvanced = $Ask -and -not ($BucketName -or $Cutoff -or $SkipHash -or $ChunkSize -or $Transfers -or $NoInstall)

    if (-not $AppId)  { $AppId  = Read-Required 'B2 Application Key ID' }
    if (-not $AppKey) { $AppKey = Read-Secret   'B2 Application Key' }
    $BucketRef = if ($Bucket) { $Bucket } else { Read-Required 'Bucket ID or name' }
    if ($Ask -and -not $Prefix) { $Prefix = Read-Default 'Remote prefix (optional, e.g. backups/2026-11/)' '' }
    $Prefix = Format-Prefix $Prefix
    if (-not $Path) { $LocalPath = Read-LocalPath }
    $IsDir = (Get-Item -LiteralPath $LocalPath -Force).PSIsContainer

    if (-not $Mode) {
        $Mode = $DefaultMode
        if ($Ask) {
            do {
                $Mode = (Read-Default 'Mode: auto | rclone | native' $DefaultMode).ToLowerInvariant()
                if ($Mode -eq 'curl') { $Mode = 'native' }
            } until ($Mode -in 'auto', 'rclone', 'native')
        }
    }

    if (-not $Cutoff)    { $Cutoff    = $DefaultCutoff }
    if (-not $ChunkSize) { $ChunkSize = $DefaultChunk }
    if (-not $Transfers) { $Transfers = $DefaultTransfers }

    if ($AskAdvanced -and (Read-YesNo 'Advanced options?' $false)) {
        $BucketName = Read-Default 'Bucket name for rclone (blank = resolve automatically)' ''
        do { $Cutoff = Read-Default 'Auto cutoff in bytes' "$DefaultCutoff" } until ($Cutoff -match '^\d+$')
        $SkipHash  = Read-YesNo 'Skip rclone full-file SHA-1 (--b2-disable-checksum)?' $false
        $ChunkSize = Read-Default 'rclone chunk size' $DefaultChunk
        do { $Transfers = Read-Default 'rclone parallel transfers' "$DefaultTransfers" } until ($Transfers -match '^[1-9]\d*$')
        $NoInstall = Read-YesNo 'Do not download rclone if missing?' $false
    }
    $Cutoff = [int64]$Cutoff
    if ($BucketName) { $B2.BucketName = $BucketName }

    Write-Color ('-' * 60) DarkCyan

    # ---- decide backend ----
    $Largest = [int64]((@(Get-SourceFiles) | Measure-Object -Property Length -Maximum).Maximum)
    Write-Info "Largest source object: $Largest bytes"
    Write-Info "Mode: $Mode   cutoff: $Cutoff"

    $RcloneBin = $null
    $Chosen    = ''
    if ($Mode -eq 'native') {
        $Chosen    = 'native'
        $RcloneBin = Find-Rclone
    } else {
        $RcloneBin = Get-RcloneBin
        if ($RcloneBin) {
            $Chosen = 'rclone'
        } elseif ($Mode -eq 'rclone') {
            Write-Err 'rclone is required for rclone mode.'
            Write-Err '   Re-run and allow the portable rclone download, or install rclone.'
            return
        } else {
            $Chosen = 'native'
            if ($Largest -ge $Cutoff) {
                Write-Warn 'rclone could not be installed; falling back to native.'
                Write-Warn '    native uses one HTTP request and a full SHA-1 first -- poor fit for huge files.'
            } else {
                Write-Warn 'rclone unavailable; using native backend.'
            }
        }
    }
    $rcShown = if ($RcloneBin) { $RcloneBin } else { 'not found' }
    Write-Info "Backend: $Chosen   rclone: $rcShown"

    Connect-B2
    Resolve-B2Bucket
    $idShown   = if ($B2.BucketId)   { $B2.BucketId }   else { 'unknown' }
    $nameShown = if ($B2.BucketName) { $B2.BucketName } else { 'unknown' }
    Write-Info "Bucket id:   $idShown"
    Write-Info "Bucket name: $nameShown"

    if ($Chosen -eq 'rclone') {
        if (Invoke-RcloneBackend) { $Outcome.Ok = $true; return }
        if ($Mode -eq 'auto') {
            Write-Warn 'rclone failed; falling back to native...'
            $Outcome.Ok = Invoke-NativeBackend
        }
        return
    }

    $Outcome.Ok = Invoke-NativeBackend
}
catch {
    Write-Err $_.Exception.Message
}
finally {
    Set-KeepAwake $false
    if ($Http) { $Http.Dispose() }
    $AppKey = $null
}

}

if ($RunFromFile) { exit $(if ($Outcome.Ok) { 0 } else { 1 }) }
