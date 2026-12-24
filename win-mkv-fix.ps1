param(
    [string]$Path = "",
    [switch]$Strip,
    [string]$Remove = "",
    [int]$First = 0,
    [switch]$ShowTags,
    [switch]$Purge,
    [switch]$WhatIf,
    [switch]$Yes,
    [switch]$Help
)

# mkv-fix.ps1 - v2.9
#
# Batch remuxes .mp4 / .avi / .mkv files into clean, correctly tagged MKVs
# for Plex using mkvmerge, and keeps the originals in an _originals folder
# until you purge them.
#
# CONVERT (default) - every file goes through one pipeline:
#   1. Inspect   - read tracks with mkvmerge -J (and MP4 track names directly)
#   2. Plan      - work out what needs changing (see below)
#   3. Preview   - show the full plan, then ask before touching anything
#   4. Write     - mux to Name.mkv.tmp next to the source
#   5. Verify    - temp file must open cleanly with the expected tracks/duration
#   6. Finish    - move the source (and any SRTs used) into _originals beside it,
#                  then rename the temp file to Name.mkv
#
# WHAT GETS FIXED (always on):
#   - Untagged (und/blank) video and audio tracks are tagged English.
#     Tracks already tagged with a language are never relabeled.
#   - Embedded subtitle tracks named "forced" get the forced flag.
#   - Embedded subtitle tracks named SDH / CC get the hearing-impaired flag.
#   - MP4 track names (e.g. "English[Forced]") are carried into the MKV.
#   - Matching English SRT files are muxed in (forced / SDH flagged by name).
#   - The title field, global tags and track tags are removed. Track names,
#     languages, flags and chapters are not tags and are kept. mkvmerge's own
#     statistics tags are ignored (it rewrites them in every file).
#     An MKV that needs nothing else is edited in place with mkvpropedit: no
#     rewrite, and no copy in _originals.
#
# OPTIONAL:
#   - Strip: drop audio and subtitle tracks tagged with a non-English language.
#     Untagged tracks are kept. If a file has no English or untagged audio,
#     all audio is kept and a warning is shown (never writes a silent file).
#   - Remove: strip literal strings from the output filename.
#
# OUTPUT NAMING:
#   Every output is Name.mkv. Show.mp4 -> Show.mkv. Show.mkv is replaced in
#   place (the original moves to _originals first).
#
# ORIGINALS FOLDER:
#   Created beside each source. Gets a .plexignore containing * so Plex does
#   not show the originals as extra versions. Never scanned by this script.
#   If a file of the same name is already in _originals, that video is skipped
#   with a warning - nothing in _originals is ever overwritten.
#
# SAFE TO RE-RUN:
#   A .mkv that needs no changes is skipped, so a second run finds nothing to
#   do. If a run was interrupted after the original was moved but before the
#   rename, the next run finishes the rename (Name.mkv.tmp -> Name.mkv).
#
# SHOW TAGS (-ShowTags):
#   Lists what each file's title and tags contain, before they are removed. Use
#   with -WhatIf to look without changing anything.
#     title        the file's title field
#     global tag   tags about the whole file (comment, encoder, IMDB id...)
#     track tag    tags on one video / audio / subtitle track
#     mp4 tag      an MP4's own tags
#
# PURGE (-Purge):
#   Lists every _originals folder under -Path with file counts and sizes, asks,
#   then deletes them. Every folder named _originals under -Path is included.
#   Menu option 3 converts, then goes straight to this for the same folder.
#
# SUBTITLE MATCHING:
#   An SRT matches a video when its name is the video's name followed by a dot:
#     Show.S01E01.srt  Show.S01E01.en.srt  Show.S01E01.eng.SDH.srt
#     Show.S01E01.en.forced.srt
#   Non-English tags (Show.S01E01.fra.srt) are ignored. SRTs next to the video
#   win; otherwise any matching SRT under -Path is used (any subfolder name).
#   Show.E1 will not pick up Show.E10.en.srt.
#
# USAGE:
#   .\mkv-fix.ps1                          <- interactive menu: convert, purge,
#                                             or convert and purge
#   .\mkv-fix.ps1 -Path <folder> [options] <- convert
#   .\mkv-fix.ps1 -Path <folder> -Purge    <- delete _originals folders
#
#   -Path <folder>   Folder to scan (recursive). Local, mapped, UNC, brackets OK.
#                    Defaults to the script folder (or current folder via irm).
#   -Strip           Drop non-English audio and subtitle tracks.
#   -Remove <list>   Comma-separated literal strings to cut from output names.
#                    Example: -Remove '.Rus.Eng,.REPACK'
#   -First <n>       Only convert the first n files that need work.
#   -ShowTags        List what the title and tags contain.
#   -Purge           Delete _originals folders under -Path instead of converting.
#   -WhatIf          Show the plan and stop. Changes nothing.
#   -Yes             Skip the confirmation prompt (for unattended runs).
#   -Help            Show help. -h, --help and /? also work.
#
# DEPLOY:
#   irm mkv.vcc.net | iex                                      <- interactive
#   & ([scriptblock]::Create((irm mkv.vcc.net))) -Path X:\TV -Strip   <- with parameters
#
# NOTES:
#   Uses its own portable MKVToolNix and 7-Zip, shared with other EdgeTools
#   scripts, and never needs admin rights (so mapped drives keep working):
#     %LOCALAPPDATA%\EdgeTools\mkvtoolnix\   (mkvmerge.exe etc.)
#     %LOCALAPPDATA%\EdgeTools\7zip\         (7zr.exe - unpacks MKVToolNix)
#   Each run checks for a newer MKVToolNix (and 7-Zip when it's needed) and
#   updates before any work starts. A new version is unpacked and test-run
#   before it replaces the old one. Offline, the existing copy is used. Set
#   $MkvToolNixVersion in CONFIG to pin a release. -Purge needs neither tool.
#   Compatible with Windows PowerShell 5.1 and PowerShell 7.
#   Verify = output readable, expected track counts, and duration within 2s of
#   the source (MKV, and MP4 via its header; AVI has no reliable duration).
#   mkvmerge warnings that mean it stopped reading early count as a failure.
#   Deleted files may not be recoverable - -Purge lists everything and asks first.
#
# CHANGELOG (newest first):
#   2.9 - MKVs that only need the title / tags removed are edited in place with
#         mkvpropedit (seconds, no rewrite, no copy in _originals)
#   2.8 - Title, global tags and track tags are removed from every file by default
#         (an MKV that still has any counts as needing work)
#         Removed the show-tags question; -ShowTags stays as a command-line option
#         Statistics no longer shown
#         mkvmerge options are passed in a file (PowerShell 5.1 drops empty ones)
#   2.7 - Numbered start menu: Convert, Purge, Convert and purge (converts, then
#         offers to purge the same folder)
#         Added -ShowTags (asked in interactive mode): lists title, global tags,
#         track tags and MP4 tags while analyzing
#         A failed final rename is now reported as a failure, not as done
#   2.6 - .plexignore now contains just *; -Purge deletes every _originals
#         folder under -Path (no marker check - the listing and confirmation
#         are the safeguard); purge warning simplified
#   2.5 - Renamed from Convert-ToMKV.ps1 to mkv-fix.ps1
#         .plexignore marker is now "# mkv-fix"; -Purge still recognizes
#         _originals folders made by earlier versions
#   2.4 - Uses its own portable MKVToolNix in %LOCALAPPDATA%\EdgeTools\mkvtoolnix,
#         downloaded on first run and kept on the latest release (or a pinned
#         one); installed MKVToolNix is no longer used. Portable 7zr.exe in
#         %LOCALAPPDATA%\EdgeTools\7zip unpacks it, also kept current.
#         New versions are test-run before swapping in; offline uses the cache
#         mkvmerge version shown on the PLAN line
#   2.3 - Interactive: asks "Cut text from output names? (y/N)" before asking
#         for the text (answering n to the old prompt cut every letter n)
#         Warning beside the confirm prompt when a cut string is one character
#   2.2 - Originals folder renamed back to _originals (sorts first, stands out)
#   2.1 - Every output is Name.mkv (no more .en.mkv); MKVs replaced in place
#         Sources and SRTs used always move to Originals (no underscore) with a
#         .plexignore so Plex ignores them; -Source removed
#         Added -Purge: deletes Originals folders this script created, after a
#         listing with sizes and a confirmation
#         Skips (with warning) if the name is already taken in Originals or
#         the output name belongs to another file
#         Finishes an interrupted run's rename on the next run
#         Interactive mode asks Convert or Purge first
#   2.0 - Redesign: one pipeline for every file instead of separate modes
#         Plan preview + confirmation before any change; -WhatIf to preview only
#         Interactive prompts when run with no parameters (works with irm | iex)
#         Writes to a temp file, verifies, then renames; failed output removed
#         -Source Keep|Move|Delete replaced -Clean and -CleanSearch
#         -Strip works on all inputs and combines with every fix
#         -Test replaced by -First <n>
#         Fix: only untagged audio/video is tagged English (was relabeling all)
#         Fix: SRT matching is bracket-safe and requires a dot after the name
#         Fix: MP4 track names read directly (mkvmerge does not report them),
#         so forced detection actually works on MP4 sources
#         Fix: -Strip never drops every audio track
#         Truncated/unreadable sources fail verification instead of "succeeding"
#         One directory scan per run (was one per video for SRT lookup)
#         -h, --help, /? accepted; ASCII output; [+]/[*]/[!]/[x] status lines
#   1.5 - Forced subtitle detection by embedded track name
#   1.4 - Added .avi as accepted input format
#   1.3 - Added -CleanSearch flag
#   1.2 - Added -Remove flag
#   1.1 - Added -Strip mode, version in -Help banner, param block on line 1
#   1.0 - Initial release: remux, English tagging, SRT pickup, SDH flag,
#         -Test/-Clean/-Help, -LiteralPath throughout

$VERSION = "2.9"

# --- CONFIGURATION ---
$ToolsRoot         = Join-Path -Path "$env:LOCALAPPDATA" -ChildPath "EdgeTools"
$MkvToolNixVersion = "latest"   # or pin a release, e.g. "104.0"
$MkvToolNixFeed    = "https://mkvtoolnix.download/latest-release.xml"
$MkvToolNixUrl     = "https://mkvtoolnix.download/windows/releases/{0}/mkvtoolnix-64-bit-{0}.7z"
$SevenZipFeed      = "https://api.github.com/repos/ip7z/7zip/releases/latest"
$SevenZipFallback  = "https://www.7-zip.org/a/7zr.exe"
$UpdateTimeout     = 15   # seconds for version checks
$MkvMergePattern   = 'v(\d+\.\d+(?:\.\d+)?)'
$SevenZipPattern   = '7-Zip\D*(\d+\.\d+)'
$InputExtensions   = @(".mp4", ".avi", ".mkv")
$EnglishCodes      = @("eng", "en")
$SrtEnglishTokens  = @("eng", "en", "english")
$ForcedPattern     = '(?i)forced'
$SdhPattern        = '(?i)\bSDH\b|\bCC\b|closed caption'
$OriginalsFolder   = "_originals"
$StatTagPattern    = '^(BPS|DURATION|NUMBER_OF_FRAMES|NUMBER_OF_BYTES|SOURCE_ID|_STATISTICS_\w+)(-\w+)?$'
$TagValueLength    = 120   # longer tag values are cut in the listing
$DurationTolerance = 2   # seconds; checked for MKV and MP4 sources
$AbortPattern      = '(?i)aborting|could not read|truncated|premature end'
# ---------------------

# Captured before any function runs ($PSBoundParameters is per-scope)
$Interactive = ($PSBoundParameters.Count -eq 0)
$ScriptDir   = $PSScriptRoot

# ============================================================
# OUTPUT HELPERS
# ============================================================

function Write-Status {
    param([string]$Level, [string]$Message, [int]$Indent = 0)
    $colors = @{ "+" = "Green"; "*" = "Cyan"; "!" = "Yellow"; "x" = "Red" }
    Write-Host ((" " * $Indent) + "[$Level] $Message") -ForegroundColor $colors[$Level]
}

function Write-Detail {
    param([string]$Message, [int]$Indent = 6)
    Write-Host ((" " * $Indent) + $Message) -ForegroundColor DarkGray
}

function Show-Help {
    Write-Host ""
    Write-Host "  mkv-fix.ps1 v$VERSION - remux mp4/avi/mkv to clean MKVs for Plex" -ForegroundColor Cyan
    Write-Host "  ------------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  USAGE" -ForegroundColor Yellow
    Write-Host "    .\mkv-fix.ps1                           interactive menu"
    Write-Host "    .\mkv-fix.ps1 -Path <folder> [options]  convert"
    Write-Host "    .\mkv-fix.ps1 -Path <folder> -Purge     delete _originals folders"
    Write-Host ""
    Write-Host "  OPTIONS" -ForegroundColor Yellow
    Write-Host "    -Path <folder>   Folder to scan (recursive). Mapped, UNC and [brackets] OK."
    Write-Host "    -Strip           Drop non-English audio and subtitle tracks."
    Write-Host "    -Remove <list>   Comma-separated strings to cut from output names."
    Write-Host "    -First <n>       Only convert the first n files that need work."
    Write-Host "    -ShowTags        List what the title and tags contain."
    Write-Host "    -Purge           Delete _originals folders under -Path (asks first)."
    Write-Host "    -WhatIf          Show the plan and stop."
    Write-Host "    -Yes             Don't ask for confirmation."
    Write-Host ""
    Write-Host "  ALWAYS DONE" -ForegroundColor Yellow
    Write-Host "    - Untagged video/audio tagged English (tagged tracks left alone)"
    Write-Host "    - Subtitle tracks named Forced -> forced flag; SDH/CC -> hearing-impaired"
    Write-Host "    - Matching English SRTs muxed in (Name.srt, Name.en.srt, Name.en.SDH.srt,"
    Write-Host "      Name.en.forced.srt); beside the video first, then anywhere under -Path"
    Write-Host "    - Title, global tags and track tags removed (if an MKV needs nothing else,"
    Write-Host "      it is edited in place: fast, but no copy goes to _originals)"
    Write-Host ""
    Write-Host "  OUTPUT AND ORIGINALS" -ForegroundColor Yellow
    Write-Host "    Every output is Name.mkv. The source and SRTs used move to an _originals"
    Write-Host "    folder beside it, with a .plexignore so Plex doesn't list them."
    Write-Host "    Nothing in _originals is ever overwritten. Purge when you're happy."
    Write-Host ""
    Write-Host "  SAFE TO RE-RUN" -ForegroundColor Yellow
    Write-Host "    Files needing no changes are skipped. Output is verified before it"
    Write-Host "    gets its real name; an interrupted rename is finished next run."
    Write-Host ""
    Write-Host "  EXAMPLES" -ForegroundColor Yellow
    Write-Host "    .\mkv-fix.ps1 -Path 'X:\TV\Show [tvdb-451065]' -WhatIf"
    Write-Host "    .\mkv-fix.ps1 -Path \\nas\media\TV -Strip -Remove '.Rus.Eng'"
    Write-Host "    .\mkv-fix.ps1 -Path D:\Movies -First 1"
    Write-Host "    .\mkv-fix.ps1 -Path \\nas\media\TV -Purge -WhatIf"
    Write-Host ""
}

# ============================================================
# TOOLS (portable, shared with other EdgeTools scripts)
# ============================================================

function Initialize-Web {
    # Windows PowerShell 5.1 may default to TLS 1.0, which most sites now refuse
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
}

function Get-WebText {
    param([string]$Url)
    try {
        $content = (Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $UpdateTimeout -ErrorAction Stop).Content
        if ($content -is [byte[]]) { $content = [System.Text.Encoding]::UTF8.GetString($content) }
        return $content
    }
    catch { return $null }
}

function Save-WebFile {
    param([string]$Url, [string]$OutFile)
    $ProgressPreference = "SilentlyContinue"   # the 5.1 progress bar makes downloads many times slower
    try {
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -TimeoutSec 600 -ErrorAction Stop
        return (Test-Path -LiteralPath $OutFile)
    }
    catch { return $false }
}

function Get-ToolVersion {
    # Runs the tool and pulls a version number out of its output; $null if it won't run
    param([string]$Exe, [string[]]$ToolArgs, [string]$Pattern)
    if (-not (Test-Path -LiteralPath $Exe)) { return $null }
    try { $out = (& $Exe @ToolArgs 2>&1 | Out-String) } catch { return $null }
    if ($out -match $Pattern) { try { return [version]$matches[1] } catch { } }
    return $null
}

function Update-SevenZip {
    # Keeps EdgeTools\7zip\7zr.exe current. Returns its path, or $null if unavailable.
    $dir = Join-Path -Path $ToolsRoot -ChildPath "7zip"
    $exe = Join-Path -Path $dir -ChildPath "7zr.exe"
    $local = Get-ToolVersion $exe @() $SevenZipPattern

    $remote = $null
    $url = $null
    $json = Get-WebText $SevenZipFeed
    if ($json) {
        try {
            $release = $json | ConvertFrom-Json
            $remote = [version]($release.tag_name -replace '[^\d\.]', '')
            $url = ($release.assets | Where-Object { $_.name -eq "7zr.exe" } | Select-Object -First 1).browser_download_url
        }
        catch { }
    }
    if (-not $url -and -not $local) { $url = $SevenZipFallback }   # no copy at all: take 7-zip.org's current build

    if ($url -and (-not $local -or ($remote -and $remote -gt $local))) {
        [void][System.IO.Directory]::CreateDirectory($dir)
        $new = Join-Path -Path $dir -ChildPath "7zr.new.exe"
        if (Save-WebFile $url $new) {
            $newVersion = Get-ToolVersion $new @() $SevenZipPattern
            if ($newVersion) {
                if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe -Force }
                [System.IO.File]::Move($new, $exe)
                Write-Status "+" ("7-Zip {0}.{1:D2} installed to {2}" -f $newVersion.Major, $newVersion.Minor, $dir)
                $local = $newVersion
            }
            else { Write-Status "!" "Downloaded 7-Zip didn't run - keeping the current copy" }
        }
        elseif (-not $local) { Write-Status "!" "Couldn't download 7-Zip" }
        if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Force }
    }
    if ($local) { return $exe }
    return $null
}

function Update-MkvToolNix {
    # Keeps EdgeTools\mkvtoolnix current. Returns @{ Exe; Version }, or $null if unavailable.
    $dir = Join-Path -Path $ToolsRoot -ChildPath "mkvtoolnix"
    $exe = Join-Path -Path $dir -ChildPath "mkvmerge.exe"
    $local = Get-ToolVersion $exe @("--version") $MkvMergePattern

    $want = $null
    $wantText = $null
    $url = $null
    if ($MkvToolNixVersion -ne "latest") {
        $wantText = $MkvToolNixVersion
        $want = [version]$wantText
        $url = $MkvToolNixUrl -f $wantText
    }
    else {
        $xml = Get-WebText $MkvToolNixFeed
        if ($xml) {
            $m = [regex]::Match($xml, '(?s)<latest-windows-binary>.*?<version>\s*([\d\.]+)\s*</version>')
            if (-not $m.Success) { $m = [regex]::Match($xml, '<version>\s*([\d\.]+)\s*</version>') }
            if ($m.Success) {
                $wantText = $m.Groups[1].Value
                $want = [version]$wantText
                $u = [regex]::Match($xml, 'https?://[^<>"\s]*64-bit[^<>"\s]*\.7z')
                $url = if ($u.Success) { $u.Value } else { $MkvToolNixUrl -f $wantText }
            }
        }
        if (-not $want -and $local) { Write-Status "!" "Couldn't check for MKVToolNix updates - using v$local" }
    }

    $needed = $false
    if ($want) {
        if (-not $local) { $needed = $true }
        elseif ($MkvToolNixVersion -ne "latest") { $needed = ($local -ne $want) }
        else { $needed = ($want -gt $local) }
    }

    if ($needed) {
        $sevenZip = Update-SevenZip
        if (-not $sevenZip) {
            Write-Status "!" "7-Zip isn't available, so MKVToolNix can't be unpacked"
        }
        else {
            $stage = Join-Path -Path $ToolsRoot -ChildPath "mkvtoolnix.staging"
            $old = Join-Path -Path $ToolsRoot -ChildPath "mkvtoolnix.old"
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            [void][System.IO.Directory]::CreateDirectory($stage)
            $archive = Join-Path -Path $stage -ChildPath "mkvtoolnix.7z"
            $unpack = Join-Path -Path $stage -ChildPath "unpacked"

            Write-Status "*" "Downloading MKVToolNix v$wantText..."
            if (-not (Save-WebFile $url $archive)) {
                Write-Status "!" "Download failed: $url"
            }
            else {
                $null = & $sevenZip x $archive "-o$unpack" -y 2>&1
                $found = Get-ChildItem -LiteralPath $unpack -Recurse -Filter "mkvmerge.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
                $newVersion = if ($found) { Get-ToolVersion $found.FullName @("--version") $MkvMergePattern } else { $null }
                if (-not $newVersion) {
                    Write-Status "!" "Downloaded MKVToolNix didn't unpack or run - keeping the current copy"
                }
                else {
                    # Swap: current -> .old, new -> current; put the old one back if anything fails
                    try {
                        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
                        if (Test-Path -LiteralPath $dir) { [System.IO.Directory]::Move($dir, $old) }
                        [System.IO.Directory]::Move($found.DirectoryName, $dir)
                        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
                        Write-Status "+" "MKVToolNix v$newVersion installed to $dir"
                        $local = $newVersion
                    }
                    catch {
                        if (-not (Test-Path -LiteralPath $dir) -and (Test-Path -LiteralPath $old)) { [System.IO.Directory]::Move($old, $dir) }
                        Write-Status "!" "Couldn't swap in the new MKVToolNix (in use?) - keeping the current copy"
                    }
                }
            }
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    if ($local) { return [pscustomobject]@{ Exe = $exe; Version = $local } }
    return $null
}

# ============================================================
# INSPECTION
# ============================================================

function Get-MkvInfo {
    param([string]$FilePath)
    try {
        $raw = & $MkvMerge -J $FilePath 2>$null
        if (-not $raw) { return $null }
        $info = ($raw -join "`n") | ConvertFrom-Json
        if (-not $info.container.recognized) { return $null }
        return $info
    }
    catch { return $null }
}

function Get-UInt32BE {
    param([byte[]]$Buf, [long]$Pos)
    return ([long]$Buf[$Pos] * 16777216) + ([long]$Buf[$Pos + 1] * 65536) + ([long]$Buf[$Pos + 2] * 256) + [long]$Buf[$Pos + 3]
}

function Get-Mp4Boxes {
    param([byte[]]$Buf, [long]$Start, [long]$End)
    $boxes = @()
    $pos = $Start
    while ($pos + 8 -le $End) {
        $size = Get-UInt32BE $Buf $pos
        $type = [System.Text.Encoding]::ASCII.GetString($Buf, $pos + 4, 4)
        $hdr = 8
        if ($size -eq 1) { $size = ((Get-UInt32BE $Buf ($pos + 8)) * 4294967296) + (Get-UInt32BE $Buf ($pos + 12)); $hdr = 16 }
        elseif ($size -eq 0) { $size = $End - $pos }
        if ($size -lt $hdr -or $pos + $size -gt $End) { break }
        $boxes += [pscustomobject]@{ Type = $type; Data = $pos + $hdr; End = $pos + $size }
        $pos += $size
    }
    return $boxes
}

function Get-Mp4Tags {
    # Text tags from moov/udta/meta/ilst, as "name = value"
    param([byte[]]$Buf, $Top)
    $known = @{ "?nam" = "title"; "?cmt" = "comment"; "?too" = "encoder"; "?day" = "date"; "?gen" = "genre"; "?ART" = "artist"
                "?alb" = "album"; "tvsh" = "show"; "tven" = "episode id"; "tvnn" = "network"; "desc" = "description"
                "ldes" = "long description"; "cprt" = "copyright" }
    foreach ($udta in ($Top | Where-Object { $_.Type -eq "udta" })) {
        foreach ($meta in (Get-Mp4Boxes $Buf $udta.Data $udta.End | Where-Object { $_.Type -eq "meta" })) {
            $ilst = Get-Mp4Boxes $Buf ($meta.Data + 4) $meta.End | Where-Object { $_.Type -eq "ilst" } | Select-Object -First 1
            if (-not $ilst) { continue }
            foreach ($item in (Get-Mp4Boxes $Buf $ilst.Data $ilst.End)) {
                if ($item.Type -eq "covr") { "cover art (image)"; continue }
                $parts = @(Get-Mp4Boxes $Buf $item.Data $item.End)
                $name = if ($known.ContainsKey($item.Type)) { $known[$item.Type] } else { $item.Type }
                $custom = $parts | Where-Object { $_.Type -eq "name" } | Select-Object -First 1   # "----" items carry their own name
                if ($custom) { $name = [System.Text.Encoding]::UTF8.GetString($Buf, $custom.Data + 4, $custom.End - $custom.Data - 4) }
                foreach ($d in ($parts | Where-Object { $_.Type -eq "data" -and ($_.End - $_.Data) -gt 8 })) {
                    if ((Get-UInt32BE $Buf $d.Data) -ne 1) { continue }   # 1 = UTF-8 text
                    "$name = " + (Format-TagValue ([System.Text.Encoding]::UTF8.GetString($Buf, $d.Data + 8, $d.End - $d.Data - 8)))
                }
            }
        }
    }
}

function Get-Mp4Header {
    # mkvmerge doesn't report MP4 track names or duration, so read the moov box.
    # Returns Names = @{ <mp4 track_ID> = <name> }, Duration (seconds or $null) and
    # Tags (text tags as "name = value").
    # Names come from trak/udta/name; the handler name is used only when it
    # looks meaningful (forced / SDH / CC).
    param([string]$FilePath)
    $names = @{}
    $duration = $null
    $tagList = @()
    $fs = $null
    try {
        $fs = [System.IO.File]::OpenRead($FilePath)
        $head = New-Object byte[] 16
        $moov = $null
        while ($fs.Position + 8 -le $fs.Length) {
            $start = $fs.Position
            [void]$fs.Read($head, 0, 16)
            $size = Get-UInt32BE $head 0
            $type = [System.Text.Encoding]::ASCII.GetString($head, 4, 4)
            $hdr = 8
            if ($size -eq 1) { $size = ((Get-UInt32BE $head 8) * 4294967296) + (Get-UInt32BE $head 12); $hdr = 16 }
            elseif ($size -eq 0) { $size = $fs.Length - $start }
            if ($size -lt $hdr) { break }
            if ($type -eq "moov") {
                if ($size -gt 256MB) { break }
                $moov = New-Object byte[] ($size - $hdr)
                $fs.Position = $start + $hdr
                [void]$fs.Read($moov, 0, $moov.Length)
                break
            }
            $fs.Position = $start + $size
        }
        if (-not $moov) { return [pscustomobject]@{ Names = $names; Duration = $null; Tags = @() } }

        $top = Get-Mp4Boxes $moov 0 $moov.Length
        $mvhd = $top | Where-Object { $_.Type -eq "mvhd" } | Select-Object -First 1
        if ($mvhd) {
            if ($moov[$mvhd.Data] -eq 1) {
                $scale = Get-UInt32BE $moov ($mvhd.Data + 20)
                $units = ((Get-UInt32BE $moov ($mvhd.Data + 24)) * 4294967296) + (Get-UInt32BE $moov ($mvhd.Data + 28))
            } else {
                $scale = Get-UInt32BE $moov ($mvhd.Data + 12)
                $units = Get-UInt32BE $moov ($mvhd.Data + 16)
            }
            if ($scale -gt 0 -and $units -gt 0) { $duration = [double]$units / $scale }
        }

        if ($ShowTags) { $tagList = @(Get-Mp4Tags $moov $top) }

        foreach ($trak in ($top | Where-Object { $_.Type -eq "trak" })) {
            $trackId = $null
            $name = $null
            $handlerName = $null
            foreach ($box in (Get-Mp4Boxes $moov $trak.Data $trak.End)) {
                if ($box.Type -eq "tkhd") {
                    $offset = if ($moov[$box.Data] -eq 1) { 20 } else { 12 }
                    $trackId = Get-UInt32BE $moov ($box.Data + $offset)
                }
                elseif ($box.Type -eq "udta") {
                    $nameBox = Get-Mp4Boxes $moov $box.Data $box.End | Where-Object { $_.Type -eq "name" } | Select-Object -First 1
                    if ($nameBox) {
                        $name = [System.Text.Encoding]::UTF8.GetString($moov, $nameBox.Data, $nameBox.End - $nameBox.Data).Trim([char]0, " ")
                    }
                }
                elseif ($box.Type -eq "mdia") {
                    $hdlr = Get-Mp4Boxes $moov $box.Data $box.End | Where-Object { $_.Type -eq "hdlr" } | Select-Object -First 1
                    if ($hdlr -and ($hdlr.End - $hdlr.Data) -gt 24) {
                        $bytes = $moov[($hdlr.Data + 24)..($hdlr.End - 1)]
                        if ($bytes[0] -eq ($bytes.Length - 1)) { $bytes = $bytes[1..($bytes.Length - 1)] }   # Pascal-style string
                        $handlerName = [System.Text.Encoding]::UTF8.GetString([byte[]]$bytes).Trim([char]0, " ")
                    }
                }
            }
            if (-not $name -and $handlerName -and ($handlerName -match $ForcedPattern -or $handlerName -match $SdhPattern)) {
                $name = $handlerName
            }
            if ($trackId -and $name) { $names[[long]$trackId] = $name }
        }
    }
    catch { }
    finally { if ($fs) { $fs.Dispose() } }
    return [pscustomobject]@{ Names = $names; Duration = $duration; Tags = $tagList }
}

function Format-TagValue {
    # One line, no control characters, cut to a readable length
    param([string]$Text)
    $t = ($Text -replace '[\x00-\x1F\x7F]+', ' ').Trim()
    if ($t.Length -gt $TagValueLength) { $t = $t.Substring(0, $TagValueLength) + "... ($($t.Length) characters)" }
    return $t
}

function Get-TagLines {
    # What a file's metadata holds, one string per line to show
    param($File, $Info, $Mp4)
    if (-not $Info) { "tags: could not be read"; return }
    if ($Mp4) { foreach ($t in $Mp4.Tags) { "mp4 tag: $t" }; return }

    $title = [string]$Info.container.properties.title
    if ($title) { "title: " + (Format-TagValue $title) }
    if ($File.Extension -ine ".mkv") { return }

    # Via a file, not the console, so accented text survives
    $xmlFile = [System.IO.Path]::GetTempFileName()
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    try {
        $null = & $MkvExtract $File.FullName tags $xmlFile 2>&1
        if ($LASTEXITCODE -ge 2) { throw "mkvextract exit $LASTEXITCODE" }
        if ((Get-Item -LiteralPath $xmlFile).Length -eq 0) { return }   # no tags at all
        $xml.Load($xmlFile)
    }
    catch { "tags: could not be read"; return }
    finally { Remove-Item -LiteralPath $xmlFile -Force -ErrorAction SilentlyContinue }

    foreach ($tag in $xml.SelectNodes("/Tags/Tag")) {
        $uid = $tag.SelectSingleNode("Targets/TrackUID")
        $label = "global tag"
        $track = $null
        if ($uid) {
            $track = $Info.tracks | Where-Object { [string]$_.properties.uid -eq $uid.InnerText } | Select-Object -First 1
            $label = if ($track) { "track tag, $($track.type) $($track.id)" } else { "track tag" }
        }
        elseif ($tag.SelectSingleNode("Targets/ChapterUID | Targets/EditionUID")) { $label = "chapter tag" }
        elseif ($tag.SelectSingleNode("Targets/AttachmentUID")) { $label = "attachment tag" }

        foreach ($simple in $tag.SelectNodes(".//Simple")) {
            $nameNode = $simple.SelectSingleNode("Name")
            $valueNode = $simple.SelectSingleNode("String")
            $name = if ($nameNode) { $nameNode.InnerText } else { "(no name)" }
            if ($uid -and $name -match $StatTagPattern) { continue }   # mkvmerge's own statistics
            $value = if ($valueNode) { Format-TagValue $valueNode.InnerText } else { "(binary)" }
            "${label}: $name = $value"
        }
    }
}

# ============================================================
# PLANNING
# ============================================================

function Get-OutputPath {
    param($File)
    $base = $File.BaseName
    foreach ($r in $RemoveList) { $base = $base.Replace($r, "") }
    return Join-Path -Path $File.DirectoryName -ChildPath ($base + ".mkv")
}

function Get-SubtitleMatch {
    # Returns match info if $Srt belongs to a video named $BaseName, else $null
    param($Srt, [string]$BaseName)
    if (-not $Srt.Name.StartsWith($BaseName + ".", [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    $tokens = @($Srt.BaseName.Substring($BaseName.Length).ToLower() -split '[\.\-_ ]' | Where-Object { $_ })
    $isEnglish = ($tokens.Count -eq 0) -or [bool]($tokens | Where-Object { $SrtEnglishTokens -contains $_ })
    if (-not $isEnglish) { return $null }
    return [pscustomobject]@{
        File   = $Srt
        Forced = ($tokens -contains "forced")
        Sdh    = ($tokens -contains "sdh") -or ($tokens -contains "cc")
    }
}

function Find-Subtitles {
    param($Video, $SrtIndex)
    $matched = @($SrtIndex | ForEach-Object { Get-SubtitleMatch $_ $Video.BaseName } | Where-Object { $_ })
    $sibling = @($matched | Where-Object { $_.File.DirectoryName -eq $Video.DirectoryName })
    $use = if ($sibling.Count -gt 0) { $sibling } else { $matched }
    # Regular first, then forced, then SDH
    return @($use | Sort-Object @{ Expression = { $_.Sdh } }, @{ Expression = { $_.Forced } }, @{ Expression = { $_.File.Name } })
}

function New-Skip {
    param($File, [string]$Reason, [bool]$Warn = $false)
    return [pscustomobject]@{ IsSkip = $true; File = $File; Reason = $Reason; Warn = $Warn }
}

function Get-FilePlan {
    param($File, $SrtIndex, $Info, $Mp4)

    $isMkv = ($File.Extension -ieq ".mkv")
    $outputPath = Get-OutputPath $File
    $inPlace = ($outputPath -ieq $File.FullName)
    if (-not $inPlace -and (Test-Path -LiteralPath $outputPath)) {
        return New-Skip $File "output name already taken ($(Split-Path $outputPath -Leaf))" $true
    }
    if (-not $Info) {
        return New-Skip $File "mkvmerge can't read this file" $true
    }

    $mp4Names = @{}
    $sourceDuration = $null
    if ($Mp4) {
        $mp4Names = $Mp4.Names
        $sourceDuration = $Mp4.Duration
    }

    # Pass 1: classify every track
    $tracks = @()
    foreach ($t in $info.tracks) {
        $p = $t.properties
        $lang = [string]$p.language
        $name = [string]$p.track_name
        $nameFromMp4 = $false
        if (-not $name -and $p.number -and $mp4Names.ContainsKey([long]$p.number)) {
            $name = $mp4Names[[long]$p.number]
            $nameFromMp4 = $true
        }
        $untagged = [string]::IsNullOrWhiteSpace($lang) -or $lang -eq "und"
        $english = $EnglishCodes -contains $lang
        $keep = $true
        if ($Strip -and ($t.type -eq "audio" -or $t.type -eq "subtitles") -and -not ($english -or $untagged)) { $keep = $false }
        $tracks += [pscustomobject]@{
            Id = $t.id; Type = $t.type; Lang = $lang; Name = $name; NameFromMp4 = $nameFromMp4
            Untagged = $untagged; Keep = $keep
            IsForced = [bool]$p.forced_track; IsSdh = [bool]$p.flag_hearing_impaired
        }
    }

    $warnings = @()
    $audio = @($tracks | Where-Object { $_.Type -eq "audio" })
    if ($audio.Count -gt 0 -and -not ($audio | Where-Object { $_.Keep })) {
        foreach ($a in $audio) { $a.Keep = $true }
        $warnings += "no English or untagged audio - keeping all audio"
    }

    # Pass 2: fixes on kept tracks
    $trackArgs = @()
    $notes = @()
    $kept = @($tracks | Where-Object { $_.Keep })
    $dropped = @($tracks | Where-Object { -not $_.Keep })

    $langFix = @($kept | Where-Object { $_.Untagged -and ($_.Type -eq "video" -or $_.Type -eq "audio") })
    $forcedFix = @($kept | Where-Object { $_.Type -eq "subtitles" -and -not $_.IsForced -and $_.Name -match $ForcedPattern })
    $sdhFix = @($kept | Where-Object { $_.Type -eq "subtitles" -and -not $_.IsSdh -and $_.Name -match $SdhPattern })
    $nameFix = @($kept | Where-Object { $_.NameFromMp4 })

    foreach ($t in $langFix)   { $trackArgs += "--language";             $trackArgs += "$($t.Id):eng" }
    foreach ($t in $forcedFix) { $trackArgs += "--forced-display-flag";  $trackArgs += "$($t.Id):1" }
    foreach ($t in $sdhFix)    { $trackArgs += "--hearing-impaired-flag"; $trackArgs += "$($t.Id):1" }
    foreach ($t in $nameFix)   { $trackArgs += "--track-name";           $trackArgs += "$($t.Id):$($t.Name)" }

    $keptAudio = @($kept | Where-Object { $_.Type -eq "audio" })
    $keptSubs = @($kept | Where-Object { $_.Type -eq "subtitles" })
    if ($dropped | Where-Object { $_.Type -eq "audio" }) {
        $trackArgs += "--audio-tracks"; $trackArgs += (($keptAudio | ForEach-Object { $_.Id }) -join ",")
    }
    if ($dropped | Where-Object { $_.Type -eq "subtitles" }) {
        if ($keptSubs.Count -gt 0) { $trackArgs += "--subtitle-tracks"; $trackArgs += (($keptSubs | ForEach-Object { $_.Id }) -join ",") }
        else { $trackArgs += "--no-subtitles" }
    }

    $srts = Find-Subtitles $File $SrtIndex
    $srtArgs = @()
    foreach ($s in $srts) {
        $srtArgs += "--language"; $srtArgs += "0:eng"
        if ($s.Forced) { $srtArgs += "--forced-display-flag"; $srtArgs += "0:1" }
        if ($s.Sdh)    { $srtArgs += "--hearing-impaired-flag"; $srtArgs += "0:1" }
        $srtArgs += $s.File.FullName
    }

    # Describe the plan
    if (-not $isMkv) { $notes += "remux $($File.Extension.TrimStart('.')) -> mkv" }
    if ($dropped.Count -gt 0) { $notes += "drop: " + (($dropped | ForEach-Object { "$($_.Type) $($_.Id) ($($_.Lang))" }) -join ", ") }
    if ($langFix.Count -gt 0) { $notes += "tag English: " + (($langFix | ForEach-Object { "$($_.Type) $($_.Id)" }) -join ", ") }
    foreach ($t in $forcedFix) { $notes += "flag forced: sub $($t.Id) '$($t.Name)'" }
    foreach ($t in $sdhFix) { $notes += "flag SDH: sub $($t.Id) '$($t.Name)'" }
    foreach ($s in $srts) {
        $tags = @(); if ($s.Forced) { $tags += "forced" }; if ($s.Sdh) { $tags += "SDH" }
        $label = if ($tags) { " [" + ($tags -join ", ") + "]" } else { "" }
        $where = if ($s.File.DirectoryName -ne $File.DirectoryName) { "  (from $($s.File.DirectoryName))" } else { "" }
        $notes += "add sub: $($s.File.Name)$label$where"
    }

    # Title and tags (counts exclude mkvmerge's own statistics)
    $otherWork = ($notes.Count -gt 0) -or -not $isMkv -or -not $inPlace
    $title = [string]$Info.container.properties.title
    $globalTags = [int]($Info.global_tags | Measure-Object -Property num_entries -Sum).Sum
    $trackTags = [int]($Info.track_tags | Measure-Object -Property num_entries -Sum).Sum
    if ($title) { $notes += "remove title: '$(Format-TagValue $title)'" }
    if ($globalTags + $trackTags -gt 0) { $notes += "remove tags: $globalTags global, $trackTags track" }

    if ($isMkv -and -not $inPlace) { $notes += "rename" }

    if ($isMkv -and $notes.Count -eq 0) {
        return New-Skip $File "nothing to change"
    }

    # Only the title / tags to fix: edit the file directly instead of rewriting it
    if (-not $otherWork) {
        $editArgs = @()
        if ($trackTags -gt 0) { $editArgs += "--tags"; $editArgs += "all:" }
        elseif ($globalTags -gt 0) { $editArgs += "--tags"; $editArgs += "global:" }
        if ($title) { $editArgs += @("--edit", "info", "--delete", "title") }
        return [pscustomobject]@{
            IsSkip = $false; Kind = "EditTags"; File = $File; OutputPath = $outputPath; EditArgs = $editArgs
            Notes = @("edit in place (no copy kept)") + $notes; Warnings = $warnings; TrackCount = @($Info.tracks).Count
        }
    }

    # Never overwrite something already in _originals
    foreach ($u in (@($File) + @($srts | ForEach-Object { $_.File }))) {
        $dest = Join-Path -Path (Join-Path -Path $u.DirectoryName -ChildPath $OriginalsFolder) -ChildPath $u.Name
        if (Test-Path -LiteralPath $dest) {
            return New-Skip $File "$($u.Name) is already in $OriginalsFolder" $true
        }
    }

    if ($isMkv -and $info.container.properties.duration) { $sourceDuration = [double]$info.container.properties.duration / 1e9 }

    return [pscustomobject]@{
        IsSkip         = $false
        Kind           = "Convert"
        File           = $File
        OutputPath     = $outputPath
        SourceArgs     = $trackArgs
        SrtArgs        = $srtArgs
        Srts           = $srts
        Notes          = $notes
        Warnings       = $warnings
        ExpectVideo    = @($kept | Where-Object { $_.Type -eq "video" }).Count
        ExpectAudio    = $keptAudio.Count
        ExpectSubs     = $keptSubs.Count + $srts.Count
        SourceDuration = $sourceDuration
    }
}

# ============================================================
# EXECUTION
# ============================================================

function Test-Output {
    # Returns $null if the file looks right, otherwise a reason string
    param([string]$FilePath, $Plan)
    $info = Get-MkvInfo $FilePath
    if (-not $info) { return "output can't be read back" }
    $v = @($info.tracks | Where-Object { $_.type -eq "video" }).Count
    $a = @($info.tracks | Where-Object { $_.type -eq "audio" }).Count
    $s = @($info.tracks | Where-Object { $_.type -eq "subtitles" }).Count
    if ($v -ne $Plan.ExpectVideo -or $a -ne $Plan.ExpectAudio -or $s -ne $Plan.ExpectSubs) {
        return "track count mismatch (expected v$($Plan.ExpectVideo)/a$($Plan.ExpectAudio)/s$($Plan.ExpectSubs), got v$v/a$a/s$s)"
    }
    if ($Plan.SourceDuration -and $info.container.properties.duration) {
        $outDuration = [double]$info.container.properties.duration / 1e9
        if ([math]::Abs($outDuration - $Plan.SourceDuration) -gt $DurationTolerance) {
            return "duration mismatch (source $([math]::Round($Plan.SourceDuration))s, output $([math]::Round($outDuration))s)"
        }
    }
    return $null
}

function Get-OriginalsFolder {
    # Creates the _originals folder beside a file (with its .plexignore) and returns its path
    param([string]$Directory)
    $dir = Join-Path -Path $Directory -ChildPath $OriginalsFolder
    [void][System.IO.Directory]::CreateDirectory($dir)
    $ignore = Join-Path -Path $dir -ChildPath ".plexignore"
    if (-not (Test-Path -LiteralPath $ignore)) {
        [System.IO.File]::WriteAllText($ignore, "*`r`n")
    }
    return $dir
}

function Move-ToOriginals {
    param($File)
    $dest = Join-Path -Path (Get-OriginalsFolder $File.DirectoryName) -ChildPath $File.Name
    [System.IO.File]::Move($File.FullName, $dest)
}

function Invoke-Plan {
    param($Plan)
    $tmp = $Plan.OutputPath + ".tmp"
    $leaf = Split-Path $Plan.OutputPath -Leaf

    if ($Plan.Kind -eq "Finish") {
        [System.IO.File]::Move($Plan.TmpPath, $Plan.OutputPath)
        Write-Status "+" "Finished interrupted run -> $leaf" 4
        return $true
    }

    if ($Plan.Kind -eq "EditTags") {
        $editArgs = @($Plan.File.FullName) + $Plan.EditArgs
        $result = & $MkvPropEdit @editArgs 2>&1
        $code = $LASTEXITCODE
        $after = Get-MkvInfo $Plan.File.FullName
        $problem = $null
        if ($code -ge 2) { $problem = "mkvpropedit failed (exit $code)" }
        elseif (-not $after -or @($after.tracks).Count -ne $Plan.TrackCount) { $problem = "file doesn't read back correctly - check it" }
        elseif ($after.container.properties.title -or @($after.global_tags).Count -gt 0 -or @($after.track_tags).Count -gt 0) { $problem = "title or tags are still there" }
        if ($problem) {
            Write-Status "x" $problem 4
            $result | Where-Object { "$_" -match "Error" } | Select-Object -Last 3 | ForEach-Object { Write-Detail "$_" }
            return $false
        }
        Write-Status "+" "Tags removed" 4
        return $true
    }

    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }

    # Options go in a JSON file: PowerShell 5.1 drops empty arguments (--title "")
    [string[]]$mkvArgs = @("-o", $tmp, "--title", "", "--no-global-tags", "--no-track-tags") + $Plan.SourceArgs + @($Plan.File.FullName) + $Plan.SrtArgs
    $optFile = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($optFile, (ConvertTo-Json -InputObject $mkvArgs), (New-Object System.Text.UTF8Encoding($false)))
        $result = & $MkvMerge "@$optFile" 2>&1
        $code = $LASTEXITCODE
    }
    finally { Remove-Item -LiteralPath $optFile -Force -ErrorAction SilentlyContinue }

    # Exit 1 is "warnings", but a reader that gave up mid-file means a short output
    $aborted = @($result | Where-Object { "$_" -match $AbortPattern })
    if ($code -ge 2 -or $aborted.Count -gt 0) {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
        $why = if ($code -ge 2) { "mkvmerge failed (exit $code)" } else { "mkvmerge could not read the whole source" }
        Write-Status "x" "$why - output discarded" 4
        $lines = if ($aborted.Count -gt 0) { $aborted } else { @($result | Where-Object { "$_" -match "Error" }) }
        $lines | Select-Object -Last 3 | ForEach-Object { Write-Detail "$_" }
        return $false
    }

    $problem = Test-Output $tmp $Plan
    if ($problem) {
        Remove-Item -LiteralPath $tmp -Force
        Write-Status "x" "Verify failed: $problem - output discarded" 4
        return $false
    }

    # Source first: if it can't move (locked, permissions), nothing else changes
    try { Move-ToOriginals $Plan.File }
    catch {
        Remove-Item -LiteralPath $tmp -Force
        Write-Status "x" "Could not move source to $($OriginalsFolder): $($_.Exception.Message) - output discarded" 4
        return $false
    }
    foreach ($s in $Plan.Srts) {
        try { Move-ToOriginals $s.File }
        catch { Write-Status "!" "Could not move $($s.File.Name) to $($OriginalsFolder): $($_.Exception.Message)" 4 }
    }

    try { [System.IO.File]::Move($tmp, $Plan.OutputPath) }
    catch {
        Write-Status "x" "Converted, but the final rename failed: $($_.Exception.Message)" 4
        Write-Detail "The finished file is $leaf.tmp - run this again to finish it."
        return $false
    }
    $suffix = if ($code -eq 1) { " (mkvmerge warnings)" } else { "" }
    Write-Status "+" "Done -> $leaf$suffix" 4
    return $true
}

# ============================================================
# PURGE
# ============================================================

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return "{0:N1} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N0} MB" -f ($Bytes / 1MB) }
    return "{0:N0} KB" -f ($Bytes / 1KB)
}

function Invoke-Purge {
    Write-Host ""
    Write-Status "*" "Looking for $OriginalsFolder folders under $Path"
    $folders = @(Get-ChildItem -LiteralPath $Path -Recurse -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq $OriginalsFolder } | Sort-Object FullName)
    if ($folders.Count -eq 0) { Write-Status "+" "No $OriginalsFolder folders found."; return }

    $targets = @()
    foreach ($f in $folders) {
        $files = @(Get-ChildItem -LiteralPath $f.FullName -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne ".plexignore" })
        $bytes = ($files | Measure-Object -Property Length -Sum).Sum
        if (-not $bytes) { $bytes = 0 }
        $targets += [pscustomobject]@{ Folder = $f; Count = $files.Count; Bytes = $bytes }
    }

    Write-Host ""
    Write-Host "  PURGE PLAN" -ForegroundColor Yellow
    Write-Host ""
    foreach ($t in $targets) {
        $rel = $t.Folder.FullName.Substring($Path.Length).TrimStart('\', '/')
        if (-not $rel) { $rel = $t.Folder.FullName }
        Write-Host ("  {0,10}  {1,5} file(s)  {2}" -f (Format-Size $t.Bytes), $t.Count, $rel) -ForegroundColor White
    }
    $total = ($targets | Measure-Object -Property Bytes -Sum).Sum
    if (-not $total) { $total = 0 }
    Write-Host ""

    if ($targets.Count -eq 0) { Write-Status "+" "Nothing to purge."; return }
    Write-Detail "Total: $($targets.Count) folder(s), $(Format-Size $total)" 2
    Write-Host ""
    if ($WhatIf) { Write-Status "*" "WhatIf: nothing deleted."; return }

    if (-not $Yes) {
        Write-Status "!" "Deleted files may not be recoverable."
        if (-not (Read-YesNo "Delete $($targets.Count) folder(s), $(Format-Size $total)?")) { Write-Status "*" "Cancelled."; return }
        Write-Host ""
    }

    $ok = 0; $failed = 0
    foreach ($t in $targets) {
        try {
            Remove-Item -LiteralPath $t.Folder.FullName -Recurse -Force -ErrorAction Stop
            $ok++
        }
        catch {
            Write-Status "x" "Could not delete $($t.Folder.FullName): $($_.Exception.Message)" 2
            $failed++
        }
    }
    $level = if ($failed -gt 0) { "!" } else { "+" }
    Write-Status $level "Purged $ok folder(s), $failed failed."
}

# ============================================================
# INTERACTIVE
# ============================================================

function Read-YesNo {
    param([string]$Prompt, [bool]$Default = $false)
    $hint = if ($Default) { "Y/n" } else { "y/N" }
    $answer = Read-Host "  $Prompt ($hint)"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return ($answer.Trim() -match '^(?i)y')
}

function Read-Settings {
    param([string]$DefaultPath)
    $bar = "  " + ("=" * 60)
    $line = "  " + ("-" * 60)
    Write-Host ""
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host "  MKV-FIX v$VERSION" -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host "  (run with -Help to see the direct-use options)" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  1) Convert files" -ForegroundColor White
    Write-Host "  2) Purge $OriginalsFolder folders" -ForegroundColor White
    Write-Host "  3) Convert and purge" -ForegroundColor White
    Write-Host "  Q) Quit" -ForegroundColor White
    Write-Host $line -ForegroundColor DarkGray
    while ($true) {
        $m = "$(Read-Host '  Select')".Trim()
        if ($m -ieq "q") { return $null }
        if ($m -in @("1", "2", "3")) { break }
        Write-Status "!" "Enter 1, 2, 3 or Q" 2
    }
    $doConvert = ($m -ne "2")
    $doPurge = ($m -ne "1")
    Write-Host ""
    while ($true) {
        $p = Read-Host "  Folder to scan [$DefaultPath]"
        if ([string]::IsNullOrWhiteSpace($p)) { $p = $DefaultPath }
        $p = $p.Trim().Trim('"').Trim("'")
        if (Test-Path -LiteralPath $p -PathType Container) { break }
        Write-Status "!" "Folder not found: $p" 2
    }
    $s = $false
    $r = ""
    if ($doConvert) {
        $s = Read-YesNo "Strip non-English audio and subtitle tracks?"
        if (Read-YesNo "Cut text from output names?") {
            $r = Read-Host "  Text to cut (exact, case-sensitive, comma-separated)"
        }
    }
    return [pscustomobject]@{ Convert = $doConvert; Purge = $doPurge; Path = $p; Strip = $s; Remove = $r }
}

# ============================================================
# MAIN
# ============================================================

function Write-TagLines {
    param($Lines)
    if (@($Lines).Count -eq 0) { Write-Detail "no tags"; return }
    foreach ($l in $Lines) { Write-Host "      $l" -ForegroundColor DarkCyan }
}

function Invoke-Convert {
    # Returns $false if cancelled or unable to start, otherwise $true
    # Portable MKVToolNix in EdgeTools, installed / updated as needed
    Initialize-Web
    $tool = Update-MkvToolNix
    if (-not $tool) {
        Write-Status "x" "MKVToolNix isn't installed and couldn't be downloaded. The first run needs internet access."
        return $false
    }
    $MkvMerge = $tool.Exe
    $MkvExtract = Join-Path -Path (Split-Path $tool.Exe -Parent) -ChildPath "mkvextract.exe"
    $MkvPropEdit = Join-Path -Path (Split-Path $tool.Exe -Parent) -ChildPath "mkvpropedit.exe"

    $RemoveList = @()
    if ($Remove) { $RemoveList = @($Remove -split "," | Where-Object { $_ -ne "" }) }

    # One scan of the tree; _originals folders are never touched
    Write-Host ""
    Write-Status "*" "Scanning $Path"
    $sep = [regex]::Escape([System.IO.Path]::DirectorySeparatorChar)
    $origPattern = $sep + [regex]::Escape($OriginalsFolder) + $sep
    $all = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $origPattern })
    $videos = @($all | Where-Object { $InputExtensions -contains $_.Extension.ToLower() } | Sort-Object FullName)
    $srtIndex = @($all | Where-Object { $_.Extension -ieq ".srt" })
    $temps = @($all | Where-Object { $_.Name -like "*.mkv.tmp" })

    if ($videos.Count -eq 0 -and $temps.Count -eq 0) { Write-Status "!" "No .mp4, .avi or .mkv files found."; return $true }

    # Leftover Name.mkv.tmp with no source still waiting to produce it = a run
    # that stopped after moving the original. If it reads cleanly, finish it.
    $outputs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($v in $videos) { [void]$outputs.Add((Get-OutputPath $v)) }
    $results = @()
    foreach ($t in $temps) {
        $final = $t.FullName.Substring(0, $t.FullName.Length - 4)
        if ($outputs.Contains($final) -or (Test-Path -LiteralPath $final)) { continue }   # a source will redo it
        if (Get-MkvInfo $t.FullName) {
            $results += [pscustomobject]@{ IsSkip = $false; Kind = "Finish"; File = $t; TmpPath = $t.FullName; OutputPath = $final
                Notes = @("finish interrupted run (original already in $OriginalsFolder)"); Warnings = @() }
        }
        else { $results += New-Skip $t "leftover temp file that doesn't read cleanly - check it" $true }
    }

    Write-Status "*" "Inspecting $($videos.Count) file(s)..."
    foreach ($v in $videos) {
        $info = Get-MkvInfo $v.FullName
        $mp4 = if ($info -and $v.Extension -ieq ".mp4") { Get-Mp4Header $v.FullName } else { $null }
        $result = Get-FilePlan $v $srtIndex $info $mp4
        if ($ShowTags) { $result | Add-Member -NotePropertyName TagLines -NotePropertyValue @(Get-TagLines $v $info $mp4) }
        $results += $result
    }
    $plans = @($results | Where-Object { -not $_.IsSkip })
    $skips = @($results | Where-Object { $_.IsSkip })
    if ($First -gt 0 -and $plans.Count -gt $First) { $plans = @($plans | Select-Object -First $First) }

    # --- TAGS in files the plan won't list (above the plan, so the plan stays by the prompt) ---
    $tagged = @($skips | Where-Object { $_.PSObject.Properties["TagLines"] -and $_.TagLines.Count -gt 0 })
    if ($ShowTags -and $tagged.Count -gt 0) {
        Write-Host ""
        Write-Host "  TAGS IN SKIPPED FILES" -ForegroundColor Yellow
        Write-Host ""
        foreach ($s in $tagged) {
            Write-Host "  $($s.File.FullName.Substring($Path.Length).TrimStart('\', '/'))" -ForegroundColor White
            Write-TagLines $s.TagLines
        }
    }

    # --- PLAN ---
    Write-Host ""
    $opts = @("mkvmerge v$($tool.Version)", "Strip: $(if ($Strip) { 'on' } else { 'off' })")
    if ($RemoveList.Count -gt 0) { $opts += "Remove: " + ($RemoveList -join " | ") }
    if ($First -gt 0) { $opts += "First: $First" }
    Write-Host "  PLAN  ($($opts -join '   '))" -ForegroundColor Yellow
    Write-Host ""

    $i = 0
    foreach ($p in $plans) {
        $i++
        $rel = $p.File.FullName.Substring($Path.Length).TrimStart('\', '/')
        Write-Host "  [$i] $rel" -ForegroundColor White
        Write-Detail "-> $(Split-Path $p.OutputPath -Leaf)"
        foreach ($n in $p.Notes) { Write-Detail $n }
        if ($ShowTags -and $p.Kind -ne "Finish") { Write-TagLines $p.TagLines }
        foreach ($w in $p.Warnings) { Write-Status "!" $w 6 }
    }

    foreach ($s in ($skips | Where-Object { $_.Warn })) {
        Write-Status "!" "Skip $($s.File.Name): $($s.Reason)" 2
    }
    # Shown last, next to the prompt, so it can't scroll out of view
    foreach ($r in ($RemoveList | Where-Object { $_.Length -le 1 })) {
        Write-Status "!" "Cutting '$r' - a single character is removed everywhere it appears in every name" 2
    }
    $quiet = @($skips | Where-Object { -not $_.Warn })
    if ($quiet.Count -gt 0) {
        $summary = ($quiet | Group-Object Reason | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ", "
        Write-Detail "Skipped: $summary" 2
    }
    Write-Host ""

    if ($plans.Count -eq 0) { Write-Status "+" "Nothing to convert."; return $true }
    if ($WhatIf) { Write-Status "*" "WhatIf: no changes made."; return $true }

    if (-not $Yes) {
        $edits = @($plans | Where-Object { $_.Kind -eq "EditTags" }).Count
        if ($edits -lt $plans.Count) { Write-Detail "Originals and SRTs used will move to an $OriginalsFolder folder beside each file." 2 }
        if ($edits -gt 0) { Write-Detail "$edits file(s) only need tags removed: edited in place, no copy kept." 2 }
        if (-not (Read-YesNo "Process $($plans.Count) file(s)?")) { Write-Status "*" "Cancelled."; return $false }
        Write-Host ""
    }

    # --- RUN ---
    $ok = 0; $failed = 0; $i = 0
    foreach ($p in $plans) {
        $i++
        Write-Status "*" "($i/$($plans.Count)) $($p.File.Name)"
        if (Invoke-Plan $p) { $ok++ } else { $failed++ }
    }

    Write-Host ""
    $level = if ($failed -gt 0) { "!" } else { "+" }
    Write-Status $level "Finished: $ok done, $failed failed, $($skips.Count) skipped."
    return $true
}

function Main {
    if ($Help -or ($Path -in @("--help", "-help", "-h", "/h", "/?", "-?", "help", "?"))) { Show-Help; return }

    $defaultPath = if ($ScriptDir) { $ScriptDir } else { (Get-Location).Path }

    $doConvert = -not $Purge
    if ($Interactive) {
        $settings = Read-Settings $defaultPath
        if (-not $settings) { return }
        $doConvert = $settings.Convert; $Purge = $settings.Purge; $Path = $settings.Path
        $Strip = $settings.Strip; $Remove = $settings.Remove
    }
    elseif (-not $Path) { $Path = $defaultPath }

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { Write-Status "x" "Folder not found: $Path"; return }
    $Path = (Get-Item -LiteralPath $Path).FullName

    # Convert and purge: cancelling the convert (or a missing tool) stops there
    if ($doConvert) { if (-not (Invoke-Convert)) { return } }
    if ($Purge) { Invoke-Purge }
}

Main
