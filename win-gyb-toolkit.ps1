# ============================================================================
# gyb-toolkit.ps1 v4.3
# ----------------------------------------------------------------------------
# All-in-one menu-driven toolkit for GYB (Got Your Back): backs up Google
# Workspace and personal Gmail mailboxes, restores backups into Gmail or
# Workspace accounts, and pulls attachments out of backups. Workspace work
# uses a domain-wide-delegated service account per domain (no per-mailbox
# password or consent); Gmail accounts use a one-time browser sign-in each.
#
# MAIN MENU
#   1) Back up Google Workspace mailboxes
#   2) Back up personal Gmail accounts
#   3) Restore backups into Gmail or Workspace accounts
#   4) Extract attachments from backups (Media, Documents or All)
#
# WHAT IT DOES ON EVERY RUN
#   - Installs a portable copy of GYB to %LOCALAPPDATA%\EdgeTools\gyb if it's
#     missing (latest Windows release from GitHub - no Python needed), and
#     checks for a newer GYB, asking before it updates. Keys and sign-ins
#     are kept across updates.
#   - Blocks sleep until the window is closed, so long runs aren't cut off.
#   - Writes a session log to %LOCALAPPDATA%\EdgeTools\logs and always cleans
#     up its scratch files in %LOCALAPPDATA%\EdgeTools\temp.
#   - Shows GYB's progress as one updating line. Messages Google skips while
#     busy (503s and the like) and batches it refuses are counted on that
#     line, and the mailbox is re-run once automatically to pick them up.
#     Messages Google refuses outright are counted separately, with its
#     reasons listed at the end. Anything still missing marks the mailbox
#     PARTIAL in the end-of-run summary.
#
# WORKSPACE BACKUP (option 1)
#   - Lists the Workspace domains already set up and asks which one to use,
#     or sets up a new one. Each domain keeps its own key and saved admin
#     under %LOCALAPPDATA%\EdgeTools\gyb-domains\<domain>, so domains in
#     different organizations don't interfere.
#   - New domain: a setup checklist walks through the Cloud project, service
#     account (or reusing an existing one), APIs to enable (Gmail, Admin SDK,
#     Drive) and domain-wide delegation in the Admin console. A key .json in
#     the script folder or Downloads is offered automatically.
#   - Checks the key against Google before use; if a mailbox comes back "not
#     authorized", it offers to swap in a different key for that domain.
#   - Mailboxes come from the Workspace directory, a text file, or typed
#     addresses, shown as a numbered list you pick from ("2,5,8-10").
#   - Asks where to save the backups after the mailboxes are picked, then
#     backs each one up into its own GYB folder. Re-running only downloads
#     what's new.
#
# GMAIL BACKUP (option 2) AND RESTORE (option 3)
#   - Restore lists backups from every folder you've backed up to, then pairs
#     each one you pick with a target account and an optional extra label.
#     Original labels are always kept. It checks the target's free space
#     first, and re-running resumes where the last restore stopped.
#   - Workspace targets restore through that domain's service account; a
#     domain not set up yet can be added during the restore.
#   - Gmail accounts (backup or restore target) are signed in up front, so
#     the runs themselves are unattended. The first time, a walkthrough
#     creates the Google sign-in client GYB needs for personal accounts in a
#     Cloud project you choose; each account is added as a test user and
#     signed in once. Saved under %LOCALAPPDATA%\EdgeTools\gyb-personal.
#     These sign-ins expire after about a week; the script notices and signs
#     the account in again.
#
# EXTRACT ATTACHMENTS (option 4)
#   - Saves attachments under <backup folder>\extracted\media, \documents and
#     \other (archives fall under All) as YYYY-MMDD_<hash>_<name>, lowercase
#     with accented letters swapped for plain ones. Re-running only adds
#     what's new. Images and video under 15 KB are skipped (-MinMediaSize 0
#     keeps everything).
#
#   Re-running anything is safe: finished setup steps are skipped and GYB
#   picks up where it left off. Nothing here needs an elevated PowerShell.
#
# REQUIREMENTS
#   - Windows 10/11, PowerShell 5.1+
#   - Workspace: a super admin to authorize each domain's service account
#   - Gmail: a Google Cloud project to hold the personal sign-in client
#   - Outbound HTTPS to github.com, accounts.google.com, *.googleapis.com
#
# USAGE
#   .\gyb-toolkit.ps1
#       Interactive: shows the main menu.
#
#   .\gyb-toolkit.ps1 -Mailboxes user1@domain.com,user2@domain.com
#   .\gyb-toolkit.ps1 -MailboxListPath C:\lists\mailboxes.txt
#   .\gyb-toolkit.ps1 -Domain example.com -PullFromDirectory
#       Workspace backup without the menu (any backup-only parameter implies
#       -Mode Backup). List files take one address per line; blank lines and
#       lines starting with # are ignored.
#
#   .\gyb-toolkit.ps1 -Mode GmailBackup
#   .\gyb-toolkit.ps1 -Mode Restore
#   .\gyb-toolkit.ps1 -Mode Extract -ExtractType Documents
#       Jump straight to a menu option.
#
#   .\gyb-toolkit.ps1 -SkipBackup        Set up a domain only, no backups
#   .\gyb-toolkit.ps1 -Reauthorize       Redo a domain's service account setup
#   .\gyb-toolkit.ps1 -SkipUpdateCheck   Don't check GitHub for a newer GYB
#   .\gyb-toolkit.ps1 -Help              Full parameter list
#
# REMOTE USE (no saved copy needed)
#   irm gyb.vcc.net | iex
#       Fully interactive run, same as the first example above.
#
#   & ([scriptblock]::Create((irm gyb.vcc.net))) -Mode Restore
#       Same as running the saved file with parameters.
#
#   Either way it never closes your PowerShell window, and everything it
#   keeps (GYB, keys, sign-ins, logs, scratch files) lives under
#   %LOCALAPPDATA%\EdgeTools. Backups go to %USERPROFILE%\GYB-Backups unless
#   you choose another folder.
#
# CHANGELOG (newest first)
#   4.3  Progress line now tells "Google busy" (overloaded, fixed by a re-run)
#        apart from messages Google refused outright, such as one it won't
#        import during a restore. Refusals alone don't trigger the automatic
#        second pass, and Google's reasons are listed when the mailbox ends.
#        Clearer Gmail sign-in step: the instructions now go in order (press
#        Enter to open GYB's menu, then 0, 5, 7), and while the menu is open
#        the window's title bar shows the keys to press, since GYB clears the
#        screen. Header notes rewritten to match what the toolkit does now.
#   4.2  Fixed Gmail sign-in hanging on a blank screen: GYB's permissions menu
#        was being captured instead of shown, so it waited for input you
#        couldn't see. GYB now gets the console directly for sign-ins.
#   4.1  A whole batch Google refuses (GYB's "400: ... - Giving up." lines, e.g.
#        "Precondition check failed") now counts like skipped messages: shown
#        on the progress line instead of printed, and it triggers the
#        automatic second pass and PARTIAL status. -Mailboxes a,b,c now works
#        when the script is started with "powershell -File" (scheduled tasks),
#        which passed the list as one string.
#   4.0  Extracted filenames now start with the date as YYYY-MMDD
#        (2026-1120_<hash>_name). "Already extracted" now matches on the hash
#        alone, so files saved under earlier date or name formats still count
#        as done.
#   3.9  Extracted filenames are all lowercase (beach_day.jpg). Files already
#        saved in mixed case still count as extracted.
#   3.8  Extracted filenames keep accented letters as their plain versions
#        (Resume.docx, not R_sum_.docx). "Already extracted" is now decided
#        by the date + hash part of the name, so a file saved under an older
#        naming rule isn't extracted again.
#   3.7  New main option 4: extract attachments from backups - Media
#        (images/video), Documents (PDF, Office, OpenDocument, RTF, TXT, CSV)
#        or All (adds archives and everything else). Files go next to each
#        backup in extracted\media, \documents and \other, named
#        YYYY-MM-DD_<hash>_<name> like extract-gyb-media.sh, so re-running
#        after a new backup only adds new attachments. Images/video under
#        15 KB (signature logos, tracking pixels) are skipped. Emails are read
#        by a small built-in MIME parser compiled on first use - nothing to
#        download.
#   3.6  Sleep stays blocked until the PowerShell window is closed rather than
#        being released when the run ends, so the window doubles as a
#        keep-awake tool.
#   3.5  Renamed from Backup-GYBMailboxes.ps1 to gyb-toolkit.ps1, since it now
#        backs up and restores both Workspace and Gmail accounts.
#   3.4  Status lines read as plain sentences ("Sleep blocked until this run
#        finishes", "GYB is up to date") instead of a label column with the
#        value set off to the side.
#   3.3  Back up personal Gmail accounts too (start menu option 2, or -Mode
#        GmailBackup), using the same saved browser sign-ins as restores.
#        Sign-ins now ask for GYB's "Backup And Restore" permission so one
#        sign-in does both; older restore-only sign-ins are redone when first
#        used for a backup. Messages Google skips with "service unavailable"
#        (503) errors are now counted on the progress line instead of
#        flooding the screen, and a mailbox that finished with skipped
#        messages is run once more automatically to pick them up. The start
#        menu is now 1) Workspace backup 2) Gmail backup 3) Restore.
#   3.2  Restores can now go into Google Workspace accounts as well as
#        personal Gmail: an address in a Workspace domain set up here restores
#        through that domain's service account, and an unknown domain can be
#        set up on the spot. Free-space check now covers Workspace targets too
#        (uses the drive.appdata scope already delegated; needs the Drive API
#        on in the project). Keys are now marked verified once they work; an
#        unverified key is shown as such and you're asked whether to keep it,
#        and a "client not authorized" failure offers to choose a different key
#        and retry instead of stopping. New-service-account walkthrough also
#        enables the Drive API.
#   3.1  Blocks idle sleep for the whole run (same method as the Backblaze
#        script, no admin needed), released when the run ends, fails or is
#        stopped with Ctrl+C. The screen can still turn off.
#   3.0  Restore mode: restore backups into personal Gmail accounts, chosen at
#        the start or with -Mode Restore. Lists backups from every folder
#        backups were saved to (now remembered), shows where each was already
#        restored, pairs each chosen backup with a Gmail account and optional
#        extra label, signs new or expired accounts in up front, checks free
#        storage, confirms, then restores one after another with the same
#        progress line, log and summary as backups. Failed backups now also
#        set a non-zero exit code.
#   2.9  New-service-account wizard now also enables the Admin SDK API
#        (without it a new project's mailbox picker fails with a 403), says
#        "create or select" for the project, and explains the "key creation
#        is disabled" organization policy if Google blocks the key. Directory
#        errors now show Google's actual reason on Windows PowerShell 5.1
#        instead of a bare "(403) Forbidden".
#   2.8  Multiple Workspace domains: each gets its own folder under
#        EdgeTools\gyb-domains (key + saved directory admin), chosen from a
#        numbered list at start or with -Domain, and passed to GYB with
#        --config-folder. A new domain can reuse an existing service
#        account and only needs delegation authorized in its own Admin
#        console. The pre-2.8 key next to gyb.exe is moved into a folder
#        named after its saved admin's domain. Startup output is now a
#        short aligned checklist. Fixed the GYB update check never firing:
#        GYB's own update nag was mixed into its version output so the
#        version couldn't be read; the nag is now switched off with
#        noupdatecheck.txt (also removes its 15-second wait).
#   2.7  Runs remotely via "irm gyb.vcc.net | iex" or with parameters via
#        "& ([scriptblock]::Create((irm gyb.vcc.net))) -Param ...", as well
#        as from a saved file. No more "exit" calls outside file mode, so
#        it can't close the console. Session logs moved to -LogDir
#        (default %LOCALAPPDATA%\EdgeTools\logs) since remote runs have no
#        script folder. Service account JSON auto-detect now checks the
#        current folder as well as the script's folder. Replaced
#        "#requires" with an explicit PowerShell version check.
#   2.6  Install/update scratch files (downloaded zip, extraction staging,
#        key-preservation backup) now go under a new -TempDir, defaulting
#        to %LOCALAPPDATA%\EdgeTools\temp, instead of the system %TEMP%.
#   2.5  Install/update's scratch files (downloaded zip, extraction
#        staging folder, key-preservation backup folder) are now cleaned
#        up in a finally block, so a failure partway through no longer
#        leaves orphaned folders in %TEMP%. Also fixed three duplicated
#        "CHANGELOG (newest first)" header lines here from an earlier
#        edit - cosmetic, no functional impact.
#   2.4  Installs now always land in $InstallDir\gyb\gyb.exe - extraction
#        goes to a scratch folder first, then whatever sits next to
#        gyb.exe gets moved into a "gyb" folder we name ourselves, instead
#        of trusting the release zip's internal layout. Also fixes a real
#        bug this introduced: an update would have deleted the existing
#        oauth2service.json (and saved directory admin) along with the
#        old files - those are now backed up and restored across the
#        swap.
#   2.3  Default install path simplified to %LOCALAPPDATA%\EdgeTools - the
#        release zip already contains its own "gyb" subfolder, so the
#        previous \EdgeTools\GYB default just duplicated that layer.
#   2.2  Default install path moved under %LOCALAPPDATA%\EdgeTools\GYB to
#        keep tool data grouped under one parent folder. Added a check
#        against GitHub's latest release when GYB is already installed -
#        prompts to update if a newer version exists (-SkipUpdateCheck to
#        skip it and keep the pinned version).
#   2.1  Blank stderr noise from GYB (shown as a bare
#        "System.Management.Automation.RemoteException" line once the
#        progress-collapsing logic started extracting message text
#        itself) is now dropped from the live display instead of printed.
#        Still captured in the log file; real error messages still show.
#   2.0  Backup-location prompt now comes after mailbox selection instead
#        of before, so you pick who's being backed up first and where to
#        put it second.
#   1.9  GYB's repeating per-batch lines ("Got N Message IDs", "backed up
#        N of M messages") now overwrite a single status line on screen
#        instead of scrolling one line per batch. Milestone lines ("Using
#        backup folder...", "GYB needs to...") still print normally, and
#        the log file still gets every line, uncollapsed.
#   1.8  Now keeps a full session log (session-log-<timestamp>.log) next to
#        the script itself, capturing everything from the version banner
#        onward - setup steps, the pre-flight test, and all GYB output,
#        including any stray "NativeCommandError" noise from merged
#        stderr. Independent of -BackupRoot, so it's still there even if
#        that's a network/removable drive.
#   1.7  Now confirms the backup destination folder (showing the default,
#        editable) before gathering mailboxes, instead of silently using
#        %USERPROFILE%\GYB-Backups. Skipped when -BackupRoot is passed
#        explicitly.
#   1.6  Directory pull failures now surface Google's actual JSON error
#        body instead of a generic "(403) Forbidden" - and the hint text
#        now calls out the Admin SDK API needing to be enabled in the
#        Cloud project, which is a separate step from Gmail API and easy
#        to miss.
#   1.5  Pre-flight auth test no longer asks for a separate throwaway
#        mailbox - it now reuses the first address from whatever list you
#        end up with (directory pull, file, or typed). -SkipBackup still
#        asks on its own since there's no list to draw from in that mode.
#   1.4  Added an option to auto-pull the full mailbox list from the
#        Workspace directory (Admin SDK) instead of typing or maintaining
#        a file, then run it through the same numbered picker. Needs one
#        extra delegated scope -
#        https://www.googleapis.com/auth/admin.directory.user.readonly -
#        on top of the three already in use; the delegation step now
#        mentions it. Signs its own JWT for this since Windows
#        PowerShell's .NET runtime can't import PKCS#8 keys directly.
#   1.3  Mailbox lists (from -MailboxListPath or typed in) now show as a
#        numbered menu - pick a subset with something like "2,5,8-10", or
#        press Enter to use all of them.
#   1.2  Fixed a bug where GYB's own console output leaked into the
#        auth-test return value, making a successful test look like a
#        failure. Native command output is now routed through Out-Host so
#        it can't get captured.
#   1.1  Auto-detect a service account JSON sitting next to the script and
#        offer to use it; added a shortcut for "I already have a key" /
#        "delegation's already done" so the wizard only asks about what's
#        actually missing.
#   1.0  Initial version - GYB install, service account wizard, mailbox
#        loop with logging/summary.
# ============================================================================

param(
    # No [ValidateSet] here on purpose: under "irm | iex" PowerShell checks it against the
    # empty default and refuses to run. Resolve-RunMode validates -Mode instead.
    [string]$Mode,
    [string[]]$Mailboxes,
    [string]$MailboxListPath,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'EdgeTools'),
    [string]$BackupRoot = (Join-Path $env:USERPROFILE 'GYB-Backups'),
    [string]$TempDir = (Join-Path $env:LOCALAPPDATA 'EdgeTools\temp'),
    [string]$LogDir = (Join-Path $env:LOCALAPPDATA 'EdgeTools\logs'),
    [string]$Domain,
    [string]$ExtractType,
    [int]$MinMediaSize = 15360,
    [string]$TestMailbox,
    [string]$DirectoryAdmin,
    [switch]$PullFromDirectory,
    [switch]$Reauthorize,
    [switch]$SkipBackup,
    [switch]$SkipUpdateCheck,
    [switch]$Help
)

$ScriptVersion = '4.3'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# How we were launched decides how we finish. A saved .ps1 can safely "exit" with a code
# (useful for scheduled tasks); "irm | iex" and the scriptblock form must never call exit,
# because that would close the caller's PowerShell window.
$RunningAsFile       = ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript')
$ScriptFolder        = if ($RunningAsFile) { $PSScriptRoot } else { $null }
$BackupRootWasPassed = $PSBoundParameters.ContainsKey('BackupRoot')
$BoundParamNames     = @($PSBoundParameters.Keys)
$script:GybExitCode  = 0
$script:DirectoryPullWorked = $false
$script:LastDirectoryAdmin  = $null
$script:StreamSkipped       = 0
$script:StreamRefusedBatches = 0
$script:StreamRefused       = 0
$script:StreamReasons       = @{}
$script:PendingError        = $null
$script:LastProgressLine    = ''

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-Status {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Success', 'Info', 'Warn', 'Error')][string]$Type = 'Info'
    )
    switch ($Type) {
        'Success' { Write-Host "[+] $Message" -ForegroundColor Green }
        'Info'    { Write-Host "[*] $Message" -ForegroundColor Cyan }
        'Warn'    { Write-Host "[!] $Message" -ForegroundColor Yellow }
        'Error'   { Write-Host "[x] $Message" -ForegroundColor Red }
    }
}

function Set-KeepAwake {
    # Blocks idle sleep while this PowerShell process runs: ES_CONTINUOUS (0x80000000) |
    # ES_SYSTEM_REQUIRED (0x1). No admin needed. The display can still turn off. Windows
    # releases it automatically if the window is closed.
    param([bool]$On)
    if ($env:OS -ne 'Windows_NT') { return }
    try {
        if (-not ('EdgeTools.Power' -as [type])) {
            Add-Type -Namespace EdgeTools -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern uint SetThreadExecutionState(uint esFlags);
'@
        }
        $flags = if ($On) { [uint32]2147483649 } else { [uint32]2147483648 }
        if ([EdgeTools.Power]::SetThreadExecutionState($flags) -eq 0) { throw 'call returned 0' }
        if ($On) { Write-Status 'Sleep blocked until this window is closed' Success }
    } catch {
        if ($On) { Write-Status "Couldn't block sleep: $($_.Exception.Message)" Warn }
    }
}

function Show-Usage {
    Write-Host @"
gyb-toolkit.ps1 v$ScriptVersion
GYB installer + Workspace and Gmail backups + restores + attachment extraction

  .\gyb-toolkit.ps1
      Interactive: installs or updates GYB if needed, then shows the
      main menu (Workspace backup, Gmail backup, restore, extract).

  .\gyb-toolkit.ps1 -Mailboxes user1@domain.com,user2@domain.com
  .\gyb-toolkit.ps1 -MailboxListPath C:\lists\mailboxes.txt
  .\gyb-toolkit.ps1 -PullFromDirectory -DirectoryAdmin admin@domain.com
  .\gyb-toolkit.ps1 -Domain example.com -PullFromDirectory
  .\gyb-toolkit.ps1 -SkipBackup
  .\gyb-toolkit.ps1 -Reauthorize
  .\gyb-toolkit.ps1 -Mode GmailBackup
  .\gyb-toolkit.ps1 -Mode Restore
  .\gyb-toolkit.ps1 -Mode Extract -ExtractType Documents
  .\gyb-toolkit.ps1 -Help

Remote (no saved copy):
  irm gyb.vcc.net | iex
  & ([scriptblock]::Create((irm gyb.vcc.net))) -PullFromDirectory -DirectoryAdmin admin@domain.com

Parameters:
  -Mode               Backup, GmailBackup, Restore or Extract (asked at the start if left out; any
                       backup-only parameter below implies Backup)
  -Domain             Workspace domain to use (picks or creates its folder
                       under %LOCALAPPDATA%\EdgeTools\gyb-domains without asking)
  -Mailboxes          One or more addresses to back up
  -MailboxListPath    Text file, one address per line (# comments ok) -
                       shown as a numbered pick list, e.g. "2,5,8-10"
  -PullFromDirectory  Pull the mailbox list from the Workspace directory
                       instead of a file/typed list, same numbered picker
  -DirectoryAdmin     Admin email to impersonate for the directory lookup
                       (remembered per domain after first use)
  -InstallDir         Where GYB gets installed  (default: %LOCALAPPDATA%\EdgeTools)
  -ExtractType        Media, Documents or All for -Mode Extract (asked if left out)
  -MinMediaSize       Skip extracted images/video smaller than this many bytes (default 15360)
  -TempDir            Scratch space for downloads/extraction (default: %LOCALAPPDATA%\EdgeTools\temp)
  -LogDir             Where session logs go (default: %LOCALAPPDATA%\EdgeTools\logs)
  -BackupRoot         Where backups get written (default: %USERPROFILE%\GYB-Backups);
                       restore mode also looks for backups there
  -TestMailbox        Address to use for the pre-flight auth check
  -Reauthorize        Redo the service account setup for the chosen domain
  -SkipBackup         Run setup only, skip the backup loop
  -SkipUpdateCheck    Don't check GitHub for a newer GYB release
"@
}

function Get-GYBExecutable {
    param([string]$InstallDir)
    if (-not (Test-Path $InstallDir)) { return $null }
    # The normal location first, so the recursive search below rarely has to run.
    $usual = Join-Path $InstallDir 'gyb\gyb.exe'
    if (Test-Path $usual) { return $usual }
    $found = Get-ChildItem -Path $InstallDir -Filter 'gyb.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Set-GYBNoUpdateCheck {
    # GYB has its own update nag that dumps release notes and waits 15 seconds. A file named
    # noupdatecheck.txt next to gyb.exe turns it off; this script does its own update check.
    param([string]$GybExe)
    $flag = Join-Path (Split-Path $GybExe -Parent) 'noupdatecheck.txt'
    if (-not (Test-Path $flag)) {
        Set-Content -Path $flag -Value 'Created by gyb-toolkit.ps1, which checks for updates itself.' -ErrorAction SilentlyContinue
    }
}

function Get-GYBVersion {
    # Returns just the version (e.g. 1.97) as a [version], or $null. GYB's --version output is
    # many lines, and stderr lines come back as ErrorRecords, so flatten everything to text first.
    param([string]$GybExe)
    $text = (& $GybExe --version 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } }) -join "`n"
    if ($text -match 'Got Your Back (\d+(?:\.\d+)+)') {
        try { return [version]$matches[1] } catch {}
    }
    return $null
}

function Get-LatestGYBRelease {
    $headers = @{ 'User-Agent' = 'gyb-toolkit' }
    return Invoke-RestMethod -Uri 'https://api.github.com/repos/GAM-team/got-your-back/releases/latest' -Headers $headers
}

function Install-GYB {
    param([string]$InstallDir, [object]$Release, [string]$TempDir)

    if (-not $Release) {
        Write-Status 'Looking up the latest GYB release on GitHub...' Info
        try {
            $Release = Get-LatestGYBRelease
        } catch {
            Write-Status "Couldn't reach the GitHub API: $($_.Exception.Message)" Error
            throw
        }
    }

    $asset = $Release.assets | Where-Object { $_.name -like '*windows-x86_64.zip' } | Select-Object -First 1
    if (-not $asset) {
        Write-Status "No Windows zip found in release $($Release.tag_name). Grab it manually: https://github.com/GAM-team/got-your-back/releases" Error
        throw 'GYB Windows asset not found'
    }

    New-Item -ItemType Directory -Path $TempDir -Force | Out-Null
    Write-Status "Downloading GYB $($Release.tag_name) ($($asset.name))..." Info
    $zipPath = Join-Path $TempDir $asset.name
    $stagingDir = Join-Path $TempDir "gyb-extract-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    $backupDir = $null

    try {
        Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -UseBasicParsing

        # Extract to a scratch folder first, then move whatever sits alongside gyb.exe into
        # a folder we name ourselves - so the result is always $InstallDir\gyb\gyb.exe
        # regardless of whether the release zip nests things in its own subfolder or not.
        New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
        Expand-Archive -Path $zipPath -DestinationPath $stagingDir -Force

        $extractedExe = Get-GYBExecutable -InstallDir $stagingDir
        if (-not $extractedExe) { throw "Extracted the release but couldn't find gyb.exe anywhere in it" }
        $sourceFolder = Split-Path $extractedExe -Parent

        $targetDir = Join-Path $InstallDir 'gyb'
        if (Test-Path $targetDir) {
            # Updating an existing install - don't lose the service account key or saved
            # directory admin that live alongside gyb.exe when we clean-replace the folder.
            $keepFiles = @('oauth2service.json', 'directory-admin.txt') | Where-Object { Test-Path (Join-Path $targetDir $_) }
            if ($keepFiles) {
                $backupDir = Join-Path $TempDir "gyb-keep-$([guid]::NewGuid().ToString('N').Substring(0,8))"
                New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
                foreach ($name in $keepFiles) {
                    Copy-Item -Path (Join-Path $targetDir $name) -Destination (Join-Path $backupDir $name) -Force
                }
            }
            Remove-Item $targetDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        Get-ChildItem -Path $sourceFolder -Force | Move-Item -Destination $targetDir -Force

        if ($backupDir) {
            Get-ChildItem -Path $backupDir -Force | Move-Item -Destination $targetDir -Force
        }

        $exe = Join-Path $targetDir 'gyb.exe'
        if (-not (Test-Path $exe)) { throw "Moved the extracted files but gyb.exe isn't at $exe" }

        Write-Status "GYB installed: $exe" Success
        return $exe
    }
    finally {
        # Runs on success or failure - nothing scratch-related should ever survive this function.
        Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
        Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        if ($backupDir) { Remove-Item $backupDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Test-ServiceAccountKeyFile {
    # Returns the parsed key object if $Path is a valid service account JSON key, otherwise $null.
    param([string]$Path)
    try {
        $json = Get-Content $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($json.type -eq 'service_account') { return $json }
    } catch {}
    return $null
}

function Find-ServiceAccountKeyCandidates {
    # Any *.json file in the given folders that looks like a service account key.
    # Folders are de-duplicated so the script folder and current folder aren't scanned twice.
    param([string[]]$Directories)
    $candidates = @()
    $seen = @{}
    foreach ($dir in $Directories) {
        if (-not $dir -or -not (Test-Path $dir)) { continue }
        $full = (Resolve-Path $dir).Path.TrimEnd('\', '/')
        if ($seen.ContainsKey($full)) { continue }
        $seen[$full] = $true
        foreach ($file in Get-ChildItem -Path $full -Filter '*.json' -File -ErrorAction SilentlyContinue) {
            $parsed = Test-ServiceAccountKeyFile -Path $file.FullName
            if ($parsed) { $candidates += [PSCustomObject]@{ Path = $file.FullName; Json = $parsed } }
        }
    }
    return $candidates
}

function Invoke-CreateServiceAccountFlow {
    # Full browser walkthrough for someone with no service account yet.
    Write-Host ''
    Write-Status '=== Creating a new service account ===' Info
    Write-Host ''

    Write-Host '  Use the Google account that owns (or will own) the Cloud project for steps 1-5.'
    Write-Host ''

    Write-Status 'Step 1: Create a Google Cloud project, or select one you already use for GYB' Info
    Write-Host '  Opening: https://console.cloud.google.com/projectcreate'
    Start-Process 'https://console.cloud.google.com/projectcreate'
    Read-Host '  Press Enter once the project exists and is selected at the top of the console' | Out-Null

    # Both APIs are switched on per project - a new project needs both, or backups (Gmail)
    # and the mailbox picker (Admin SDK) fail with 403s.
    Write-Status 'Step 2: Enable the Gmail API for that project' Info
    Write-Host '  Opening: https://console.cloud.google.com/apis/library/gmail.googleapis.com'
    Start-Process 'https://console.cloud.google.com/apis/library/gmail.googleapis.com'
    Read-Host "  Press Enter once you've clicked Enable (or it already says API Enabled)" | Out-Null

    Write-Status 'Step 3: Enable the Admin SDK API for that project (used by the mailbox picker)' Info
    Write-Host '  Opening: https://console.cloud.google.com/apis/library/admin.googleapis.com'
    Start-Process 'https://console.cloud.google.com/apis/library/admin.googleapis.com'
    Read-Host "  Press Enter once you've clicked Enable (or it already says API Enabled)" | Out-Null

    Write-Status 'Step 4: Enable the Google Drive API for that project (used for free-space checks on restores)' Info
    Write-Host '  Opening: https://console.cloud.google.com/apis/library/drive.googleapis.com'
    Start-Process 'https://console.cloud.google.com/apis/library/drive.googleapis.com'
    Read-Host "  Press Enter once you've clicked Enable (or it already says API Enabled)" | Out-Null

    Write-Status 'Step 5: Create a service account + JSON key' Info
    Write-Host '  Opening: https://console.cloud.google.com/iam-admin/serviceaccounts'
    Write-Host "  - Create Service Account, name it e.g. 'GYB Backup'"
    Write-Host '  - Skip granting it a role, click Done'
    Write-Host '  - Open it -> Keys -> Add Key -> Create new key -> JSON'
    Write-Host '  - Your browser will download a .json file'
    Write-Host '  If it says "Service account key creation is disabled", your organization blocks keys by'
    Write-Host '  default: grant yourself Organization Policy Administrator on the organization, then'
    Write-Host '  turn off iam.disableServiceAccountKeyCreation for this project under Organization Policies.'
    Start-Process 'https://console.cloud.google.com/iam-admin/serviceaccounts'

    $downloadedPath = (Read-Host '  Paste the full path to the downloaded JSON key file').Trim('"')
    $parsed = Test-ServiceAccountKeyFile -Path $downloadedPath
    while (-not $parsed) {
        Write-Status "Can't find that file, or it's not a service account key." Error
        $downloadedPath = (Read-Host '  Paste the full path again').Trim('"')
        $parsed = Test-ServiceAccountKeyFile -Path $downloadedPath
    }

    return [PSCustomObject]@{ Path = $downloadedPath; Json = $parsed }
}

function Get-ServiceAccountKey {
    # Figures out where the service account key comes from: the key another domain already
    # uses (one service account can be authorized in several Workspace tenants), a JSON in
    # the script's folder or the current folder, one saved elsewhere, or a brand new one via
    # the full Cloud Console walkthrough. Returns @{ Path; Json }.
    param([string[]]$SearchDirs, [object[]]$ReuseFrom)

    foreach ($other in $ReuseFrom) {
        Write-Status "Reuse the service account from $($other.Name)? ($($other.ClientEmail))" Info
        Write-Host '  Saves the Google Cloud setup - you only authorize its Client ID in this domain''s Admin console.'
        $reuse = Read-Host '  Reuse it? (y/n)'
        if ($reuse -eq 'y') {
            return [PSCustomObject]@{ Path = $other.KeyFile; Json = (Test-ServiceAccountKeyFile -Path $other.KeyFile) }
        }
    }

    $candidates = Find-ServiceAccountKeyCandidates -Directories $SearchDirs
    foreach ($candidate in $candidates) {
        Write-Status "Found a service account key: $($candidate.Path) ($($candidate.Json.client_email))" Info
        $use = Read-Host '  Use this key? (y/n)'
        if ($use -eq 'y') { return $candidate }
    }

    $already = Read-Host "`nDo you already have a service account JSON key downloaded somewhere? (y/n)"
    if ($already -eq 'y') {
        $path = (Read-Host '  Full path to the JSON key file').Trim('"')
        $parsed = Test-ServiceAccountKeyFile -Path $path
        while (-not $parsed) {
            Write-Status "That's not a valid service account key file." Error
            $path = (Read-Host '  Full path to the JSON key file').Trim('"')
            $parsed = Test-ServiceAccountKeyFile -Path $path
        }
        return [PSCustomObject]@{ Path = $path; Json = $parsed }
    }

    return Invoke-CreateServiceAccountFlow
}

function Invoke-DelegationStep {
    # Domain-wide delegation authorization is a separate yes/no since someone reusing an
    # existing key has usually already done this.
    param($KeyJson, [string]$DomainName)

    $already = Read-Host "`nHas domain-wide delegation already been authorized for this service account in the $DomainName Admin console? (y/n)"
    if ($already -eq 'y') {
        Write-Status 'Skipping delegation step' Success
        return
    }

    Write-Status "Authorize domain-wide delegation in the $DomainName Admin console" Info
    Write-Host "  Sign in to the browser as a $DomainName super admin first."
    Write-Host "  Client ID:  $($KeyJson.client_id)"
    Write-Host '  Scopes (paste as one comma-separated line):'
    Write-Host '    https://mail.google.com/,https://www.googleapis.com/auth/apps.groups.migration,https://www.googleapis.com/auth/drive.appdata,https://www.googleapis.com/auth/admin.directory.user.readonly'
    Write-Host '  Opening: https://admin.google.com/ac/owl/domainwidedelegation'
    Start-Process 'https://admin.google.com/ac/owl/domainwidedelegation'
    Read-Host "  Press Enter once you've added the Client ID + scopes and clicked Authorize" | Out-Null

    Write-Status 'Delegation authorized' Success
    Write-Status 'Can take a few minutes to propagate - if the test below fails, wait and retry' Warn
}

function ConvertTo-DomainName {
    # Normalizes what someone types into a folder-safe domain: "Admin@Example.com " -> "example.com".
    param([string]$Text)
    if (-not $Text) { return $null }
    $d = $Text.Trim().ToLowerInvariant()
    if ($d.Contains('@')) { $d = $d.Substring($d.LastIndexOf('@') + 1) }
    if ($d -match '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$') { return $d }
    return $null
}

function Get-DomainProfiles {
    # Each Workspace domain gets its own folder holding its oauth2service.json and saved
    # directory admin. GYB is pointed at that folder with --config-folder.
    param([string]$DomainsRoot)
    if (-not (Test-Path $DomainsRoot)) { return @() }
    $profiles = @()
    foreach ($dir in Get-ChildItem -Path $DomainsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
        $keyFile = Join-Path $dir.FullName 'oauth2service.json'
        $key = Test-ServiceAccountKeyFile -Path $keyFile
        if (-not $key) { continue }
        $adminFile = Join-Path $dir.FullName 'directory-admin.txt'
        $admin = if (Test-Path $adminFile) { (Get-Content $adminFile -Raw).Trim() } else { $null }
        $profiles += [PSCustomObject]@{
            Name        = $dir.Name
            Dir         = $dir.FullName
            KeyFile     = $keyFile
            ClientEmail = $key.client_email
            ProjectId   = $key.project_id
            Admin       = $admin
            Verified    = (Test-DomainKeyVerified -Dir $dir.FullName -ClientEmail $key.client_email)
        }
    }
    return $profiles
}

function Test-DomainKeyVerified {
    # A domain's key counts as verified once it has worked (pre-flight test, directory pull
    # or restore check). key-status.txt holds the service account's email and 'verified' or
    # 'pending', so swapping in a different key starts it over as pending. Domains set up
    # before v3.2 have no status file; a saved directory admin there proves the key worked.
    param([string]$Dir, [string]$ClientEmail)
    $statusFile = Join-Path $Dir 'key-status.txt'
    if (Test-Path $statusFile) {
        $lines = @(Get-Content $statusFile | ForEach-Object { $_.Trim() })
        return ($lines.Count -ge 2 -and $lines[0] -eq $ClientEmail -and $lines[1] -eq 'verified')
    }
    return (Test-Path (Join-Path $Dir 'directory-admin.txt'))
}

function Set-DomainKeyStatus {
    param([string]$Dir, [string]$ClientEmail, [ValidateSet('verified', 'pending')][string]$State = 'verified')
    try { Set-Content -Path (Join-Path $Dir 'key-status.txt') -Value @($ClientEmail, $State) -ErrorAction Stop } catch {}
}

function Test-KeyMismatchError {
    # Google's answers when a service account's Client ID isn't authorized in a domain.
    param([string]$Message)
    return ($Message -match 'unauthorized_client|not authorized|Client is unauthorized|access_denied')
}

function Set-DomainKey {
    # Chooses (or creates) the service account key for one domain and walks through its
    # delegation. Returns the key's parsed JSON. The new key starts out unverified.
    param([object]$DomainProfile, [string]$DomainsRoot)

    $configFolder = $DomainProfile.Dir
    $keyFile = Join-Path $configFolder 'oauth2service.json'
    Write-Host ''
    Write-Status "Setting up the service account for $($DomainProfile.Name)" Info
    New-Item -ItemType Directory -Path $configFolder -Force | Out-Null

    $current = Test-ServiceAccountKeyFile -Path $keyFile
    # Other domains' keys can be reused (but not the one being replaced); remote runs have no
    # script folder, so the current folder is always searched too.
    $otherDomains = @(Get-DomainProfiles -DomainsRoot $DomainsRoot | Where-Object {
        $_.Name -ne $DomainProfile.Name -and (-not $current -or $_.ClientEmail -ne $current.client_email)
    } | Sort-Object { -not $_.Verified }, Name | Group-Object ClientEmail | ForEach-Object { $_.Group[0] })
    $keyResult = Get-ServiceAccountKey -SearchDirs @($ScriptFolder, (Get-Location).Path) -ReuseFrom $otherDomains
    $sourceFull = (Resolve-Path $keyResult.Path).Path
    if (-not (Test-Path $keyFile) -or $sourceFull -ne (Resolve-Path $keyFile).Path) {
        Copy-Item -Path $keyResult.Path -Destination $keyFile -Force
    }
    Invoke-DelegationStep -KeyJson $keyResult.Json -DomainName $DomainProfile.Name
    Set-DomainKeyStatus -Dir $configFolder -ClientEmail $keyResult.Json.client_email -State 'pending'
    Write-Status "Service account $($keyResult.Json.client_email) saved for $($DomainProfile.Name) (not verified yet)" Success
    return $keyResult.Json
}

function Get-DomainKeyReady {
    # Returns the parsed key for a domain, setting one up if it has none. A key that hasn't
    # worked yet is shown as unverified and you're asked whether to keep it. -Force replaces
    # it regardless (-Reauthorize).
    param([object]$DomainProfile, [string]$DomainsRoot, [switch]$Force)

    $keyFile = Join-Path $DomainProfile.Dir 'oauth2service.json'
    if ((Test-Path $keyFile) -and -not $Force) {
        $key = Test-ServiceAccountKeyFile -Path $keyFile
        if (-not $key) {
            Write-Status "The saved key for $($DomainProfile.Name) isn't valid - choose a key" Warn
            return (Set-DomainKey -DomainProfile $DomainProfile -DomainsRoot $DomainsRoot)
        }
        if (Test-DomainKeyVerified -Dir $DomainProfile.Dir -ClientEmail $key.client_email) {
            Write-Status "Service account: $($key.client_email)" Success
            return $key
        }
        Write-Status "Service account $($key.client_email) hasn't been verified yet" Warn
        $keep = (Read-Host "  This key hasn't worked for $($DomainProfile.Name) yet. Keep it? [Y/n]").Trim()
        if ($keep -match '^[nN]') { return (Set-DomainKey -DomainProfile $DomainProfile -DomainsRoot $DomainsRoot) }
        return $key
    }
    return (Set-DomainKey -DomainProfile $DomainProfile -DomainsRoot $DomainsRoot)
}

function Move-LegacyGYBKey {
    # Before v2.8 the key lived next to gyb.exe. Move it (and the saved directory admin) into
    # its own domain folder, named from the saved admin's domain when there is one.
    param([string]$GybFolder, [string]$DomainsRoot)
    $legacyKey = Join-Path $GybFolder 'oauth2service.json'
    if (-not (Test-Path $legacyKey)) { return }

    $legacyAdmin = Join-Path $GybFolder 'directory-admin.txt'
    $name = $null
    if (Test-Path $legacyAdmin) { $name = ConvertTo-DomainName ((Get-Content $legacyAdmin -Raw).Trim()) }
    if (-not $name) { $name = 'previous-domain' }

    $target = Join-Path $DomainsRoot $name
    if (Test-Path (Join-Path $target 'oauth2service.json')) {
        Write-Status "Found an old key next to gyb.exe, but $name already has one - leaving the old key where it is" Warn
        return
    }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Move-Item -Path $legacyKey -Destination $target -Force
    if (Test-Path $legacyAdmin) { Move-Item -Path $legacyAdmin -Destination $target -Force }
    Write-Status "Moved the existing key into the '$name' domain" Info
}

function Select-DomainProfile {
    # Picks which Workspace domain this run is for: -Domain if given, otherwise a numbered
    # list of domains already set up plus a "new domain" choice. Returns @{ Name; Dir; IsNew }.
    param([string]$DomainsRoot, [string]$Domain)

    $profiles = @(Get-DomainProfiles -DomainsRoot $DomainsRoot)

    if ($Domain) {
        $name = ConvertTo-DomainName $Domain
        if (-not $name) { throw "'$Domain' doesn't look like a domain name (e.g. example.com)" }
        $match = $profiles | Where-Object { $_.Name -eq $name } | Select-Object -First 1
        if ($match) { return [PSCustomObject]@{ Name = $match.Name; Dir = $match.Dir; IsNew = $false } }
        return [PSCustomObject]@{ Name = $name; Dir = (Join-Path $DomainsRoot $name); IsNew = $true }
    }

    if ($profiles.Count -gt 0) {
        Write-Host ''
        Write-Status 'Workspace domains already set up:' Info
        for ($i = 0; $i -lt $profiles.Count; $i++) {
            $p = $profiles[$i]
            $adminNote = if ($p.Admin) { "admin $($p.Admin)" } else { 'no directory admin saved yet' }
            Write-Host ('  {0,3}) {1,-28} {2}' -f ($i + 1), $p.Name, $adminNote)
        }
        Write-Host '    N) Set up a new domain'
        while ($true) {
            $choice = (Read-Host 'Which domain? [1]').Trim()
            if (-not $choice) { $choice = '1' }
            if ($choice -match '^[nN]') { break }
            if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $profiles.Count) {
                $p = $profiles[[int]$choice - 1]
                return [PSCustomObject]@{ Name = $p.Name; Dir = $p.Dir; IsNew = $false }
            }
            Write-Status "Enter a number from 1 to $($profiles.Count), or N for a new domain" Warn
        }
    }

    while ($true) {
        $name = ConvertTo-DomainName (Read-Host "`nNew Workspace domain (e.g. example.com)")
        if ($name) { break }
        Write-Status "That doesn't look like a domain name - try something like example.com" Warn
    }
    $existing = $profiles | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if ($existing) {
        Write-Status "$name is already set up - using it" Info
        return [PSCustomObject]@{ Name = $existing.Name; Dir = $existing.Dir; IsNew = $false }
    }
    return [PSCustomObject]@{ Name = $name; Dir = (Join-Path $DomainsRoot $name); IsNew = $true }
}

function Test-GYBAuth {
    param([string]$GybExe, [string]$TestEmail, [string]$ConfigFolder)
    Write-Status "Testing service account access for $TestEmail ..." Info
    & $GybExe --email $TestEmail --service-account --config-folder $ConfigFolder --action count 2>&1 |
        ForEach-Object {
            # Blank stderr lines come back as empty ErrorRecords - same noise as in the backup loop.
            $text = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
            if (-not [string]::IsNullOrWhiteSpace($text)) { Write-Host "    $text" }
        }
    return $LASTEXITCODE
}

function ConvertFrom-SelectionText {
    # Turns "2,5,8-10" into the sorted, de-duplicated numbers 2,5,8,9,10 (1-based), warning
    # about and dropping anything unparseable or outside 1..$Max.
    param([string]$Text, [int]$Max)
    $indices = New-Object System.Collections.Generic.List[int]
    foreach ($part in $Text -split ',') {
        $part = $part.Trim()
        if (-not $part) { continue }
        if ($part -match '^(\d+)\s*-\s*(\d+)$') {
            $lo = [int]$matches[1]; $hi = [int]$matches[2]
            if ($lo -gt $hi) { $lo, $hi = $hi, $lo }
            for ($n = $lo; $n -le $hi; $n++) { $indices.Add($n) }
        } elseif ($part -match '^\d+$') {
            $indices.Add([int]$part)
        } else {
            Write-Status "Ignoring unrecognized selection: '$part'" Warn
        }
    }
    $valid = @()
    foreach ($n in ($indices | Sort-Object -Unique)) {
        if ($n -ge 1 -and $n -le $Max) { $valid += $n } else { Write-Status "Skipping out-of-range selection: $n" Warn }
    }
    return $valid
}

function Select-Mailboxes {
    # Shows a numbered list and lets the person narrow it down with something like
    # "2,5,8-9" instead of retyping addresses. Blank input = use everything.
    param([string[]]$Candidates)

    if ($Candidates.Count -le 1) { return $Candidates }

    Write-Host ''
    Write-Status 'Available mailboxes:' Info
    for ($i = 0; $i -lt $Candidates.Count; $i++) {
        Write-Host ('  {0,3}) {1}' -f ($i + 1), $Candidates[$i])
    }
    Write-Host ''
    $selection = Read-Host 'Which ones? (e.g. 2,5,8-10 - Enter for all)'

    if ([string]::IsNullOrWhiteSpace($selection)) { return $Candidates }

    $chosen = New-Object System.Collections.Generic.List[string]
    foreach ($n in (ConvertFrom-SelectionText -Text $selection -Max $Candidates.Count)) {
        $chosen.Add($Candidates[$n - 1])
    }

    if ($chosen.Count -eq 0) {
        Write-Status 'Nothing valid selected - using the full list instead' Warn
        return $Candidates
    }

    return $chosen
}

function ConvertTo-Base64Url {
    param([byte[]]$Bytes)
    return ([Convert]::ToBase64String($Bytes)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-DerTlvContent {
    # Content bytes of the DER TLV starting at $StartOffset.
    param([byte[]]$Bytes, [int]$StartOffset = 0)
    $pos = $StartOffset + 1
    $lenByte = $Bytes[$pos]; $pos++
    if ($lenByte -lt 0x80) {
        $len = [int]$lenByte
    } else {
        $numLenBytes = $lenByte -band 0x7F
        $len = 0
        for ($i = 0; $i -lt $numLenBytes; $i++) { $len = ($len -shl 8) -bor $Bytes[$pos]; $pos++ }
    }
    $value = New-Object byte[] $len
    [Array]::Copy($Bytes, $pos, $value, 0, $len)
    return $value
}

function Get-DerChildren {
    # Splits the content of a DER SEQUENCE into its child TLVs' value bytes.
    param([byte[]]$Content)
    $children = New-Object System.Collections.Generic.List[byte[]]
    $pos = 0
    while ($pos -lt $Content.Length) {
        $pos++
        $lenByte = $Content[$pos]; $pos++
        if ($lenByte -lt 0x80) {
            $len = [int]$lenByte
        } else {
            $numLenBytes = $lenByte -band 0x7F
            $len = 0
            for ($i = 0; $i -lt $numLenBytes; $i++) { $len = ($len -shl 8) -bor $Content[$pos]; $pos++ }
        }
        $value = New-Object byte[] $len
        [Array]::Copy($Content, $pos, $value, 0, $len)
        $children.Add($value)
        $pos += $len
    }
    return $children
}

function ConvertTo-UnsignedBytes {
    # Strips DER's leading 0x00 sign byte and left-pads to $TargetLength if given.
    param([byte[]]$Bytes, [int]$TargetLength = 0)
    $trimmed = $Bytes
    while ($trimmed.Length -gt 1 -and $trimmed[0] -eq 0) { $trimmed = $trimmed[1..($trimmed.Length - 1)] }
    if ($TargetLength -gt 0 -and $trimmed.Length -lt $TargetLength) {
        $padded = New-Object byte[] $TargetLength
        [Array]::Copy($trimmed, 0, $padded, $TargetLength - $trimmed.Length, $trimmed.Length)
        return $padded
    }
    return $trimmed
}

function Get-RSAFromServiceAccountKey {
    # Builds an RSACryptoServiceProvider from a Google service account key's PKCS#8 PEM.
    # Windows PowerShell runs on .NET Framework, which has no RSA.ImportPkcs8PrivateKey,
    # so this walks the DER structure by hand instead.
    param([string]$Pem)

    $b64 = (($Pem -replace '-----BEGIN PRIVATE KEY-----', '') -replace '-----END PRIVATE KEY-----', '') -replace '\s', ''
    $pkcs8Bytes = [Convert]::FromBase64String($b64)

    $pkcs8Content = Get-DerTlvContent -Bytes $pkcs8Bytes
    $pkcs8Children = Get-DerChildren -Content $pkcs8Content
    $rsaKeyDer = $pkcs8Children[2]                        # privateKey OCTET STRING = inner RSAPrivateKey DER

    $rsaContent = Get-DerTlvContent -Bytes $rsaKeyDer
    $rsaChildren = Get-DerChildren -Content $rsaContent    # version, n, e, d, p, q, dp, dq, qinv

    $modulus = ConvertTo-UnsignedBytes $rsaChildren[1]
    $keyBytes = $modulus.Length
    $halfBytes = [int]($keyBytes / 2)

    $params = New-Object System.Security.Cryptography.RSAParameters
    $params.Modulus  = $modulus
    $params.Exponent = ConvertTo-UnsignedBytes $rsaChildren[2]
    $params.D        = ConvertTo-UnsignedBytes $rsaChildren[3] -TargetLength $keyBytes
    $params.P        = ConvertTo-UnsignedBytes $rsaChildren[4] -TargetLength $halfBytes
    $params.Q        = ConvertTo-UnsignedBytes $rsaChildren[5] -TargetLength $halfBytes
    $params.DP       = ConvertTo-UnsignedBytes $rsaChildren[6] -TargetLength $halfBytes
    $params.DQ       = ConvertTo-UnsignedBytes $rsaChildren[7] -TargetLength $halfBytes
    $params.InverseQ = ConvertTo-UnsignedBytes $rsaChildren[8] -TargetLength $halfBytes

    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    $rsa.ImportParameters($params)
    return $rsa
}

function Get-HttpErrorBody {
    # The raw response body from a failed Invoke-RestMethod/Invoke-WebRequest, or $null.
    # Windows PowerShell 5.1 has already read it into ErrorDetails.Message by the time we see
    # the error (the response stream is empty by then); otherwise try the stream.
    param($ErrorRecord)
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) { return $ErrorRecord.ErrorDetails.Message }
    try {
        $resp = $ErrorRecord.Exception.Response
        if ($resp) {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $text = $reader.ReadToEnd()
            if ($text) { return $text }
        }
    } catch {}
    return $null
}

function Get-HttpErrorDetail {
    # Invoke-RestMethod only says "(403) Forbidden" - Google's actual reason is in the response
    # body. Windows PowerShell 5.1 has already read that body into ErrorDetails.Message by the
    # time we see the error (the response stream is empty by then), so check there first.
    param($ErrorRecord)

    $bodyText = Get-HttpErrorBody -ErrorRecord $ErrorRecord
    if ($bodyText) {
        # Google returns either {"error":{"message":...}} (APIs) or
        # {"error":"...","error_description":"..."} (the token endpoint).
        try {
            $json = $bodyText | ConvertFrom-Json -ErrorAction Stop
            if ($json.error.message) { return "$($ErrorRecord.Exception.Message) $($json.error.message)" }
            if ($json.error_description) { return "$($ErrorRecord.Exception.Message) $($json.error): $($json.error_description)" }
        } catch {}
        return "$($ErrorRecord.Exception.Message) $($bodyText.Trim())"
    }
    return $ErrorRecord.Exception.Message
}

function Get-DirectoryAccessToken {
    param([string]$ClientEmail, [string]$PrivateKeyPem, [string]$ImpersonateEmail)
    return (Get-ServiceAccountToken -ClientEmail $ClientEmail -PrivateKeyPem $PrivateKeyPem `
        -ImpersonateEmail $ImpersonateEmail -Scope 'https://www.googleapis.com/auth/admin.directory.user.readonly')
}

function Get-ServiceAccountToken {
    # Signs a JWT as the service account (impersonating $ImpersonateEmail) and exchanges
    # it for an access token with the given delegated scope.
    param([string]$ClientEmail, [string]$PrivateKeyPem, [string]$ImpersonateEmail, [string]$Scope)

    $rsa = Get-RSAFromServiceAccountKey -Pem $PrivateKeyPem
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

    $header = '{"alg":"RS256","typ":"JWT"}'
    $claims = @{
        iss   = $ClientEmail
        scope = $Scope
        aud   = 'https://oauth2.googleapis.com/token'
        iat   = $now
        exp   = $now + 3600
        sub   = $ImpersonateEmail
    } | ConvertTo-Json -Compress

    $headerB64 = ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($header))
    $claimsB64 = ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($claims))
    $signingInput = "$headerB64.$claimsB64"
    $signature = $rsa.SignData([Text.Encoding]::UTF8.GetBytes($signingInput), 'SHA256')
    $jwt = "$signingInput.$(ConvertTo-Base64Url $signature)"

    $body = @{
        grant_type = 'urn:ietf:params:oauth:grant-type:jwt-bearer'
        assertion  = $jwt
    }
    try {
        $response = Invoke-RestMethod -Uri 'https://oauth2.googleapis.com/token' -Method Post -Body $body
    } catch {
        throw (Get-HttpErrorDetail -ErrorRecord $_)
    }
    return $response.access_token
}

function Get-DirectoryMailboxes {
    # Pulls every active user's primary email from the Workspace directory.
    param([string]$ClientEmail, [string]$PrivateKeyPem, [string]$ImpersonateEmail)

    $token = Get-DirectoryAccessToken -ClientEmail $ClientEmail -PrivateKeyPem $PrivateKeyPem -ImpersonateEmail $ImpersonateEmail
    $headers = @{ Authorization = "Bearer $token" }

    $emails = New-Object System.Collections.Generic.List[string]
    $pageToken = $null
    do {
        $uri = 'https://admin.googleapis.com/admin/directory/v1/users?customer=my_customer&maxResults=500&orderBy=email'
        if ($pageToken) { $uri += "&pageToken=$pageToken" }
        try {
            $resp = Invoke-RestMethod -Uri $uri -Headers $headers
        } catch {
            throw (Get-HttpErrorDetail -ErrorRecord $_)
        }
        foreach ($u in $resp.users) {
            if (-not $u.suspended) { $emails.Add($u.primaryEmail) }
        }
        $pageToken = $resp.nextPageToken
    } while ($pageToken)

    return $emails
}

function Get-MailboxList {
    param(
        [string[]]$Mailboxes,
        [string]$MailboxListPath,
        [switch]$PullFromDirectory,
        [string]$DirectoryAdmin,
        [string]$ClientEmail,
        [string]$PrivateKeyPem,
        [string]$KeyFolder,
        [string]$DomainName
    )

    # An explicit -Mailboxes list from the caller is already a final selection
    # (keeps non-interactive/scheduled-task usage prompt-free).
    if ($Mailboxes -and $Mailboxes.Count -gt 0) {
        # Split on commas too: "powershell -File" (scheduled tasks) passes a,b,c as one string.
        return $Mailboxes | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique
    }

    $pool = New-Object System.Collections.Generic.List[string]

    if ($MailboxListPath) {
        if (-not (Test-Path $MailboxListPath)) { throw "Mailbox list file not found: $MailboxListPath" }
        Get-Content $MailboxListPath | ForEach-Object {
            $line = $_.Trim()
            if ($line -and -not $line.StartsWith('#')) { $pool.Add($line) }
        }
    } else {
        $useDirectory = [bool]$PullFromDirectory
        if (-not $useDirectory) {
            Write-Host ''
            $choice = Read-Host 'No mailbox list supplied - (1) pull the full list from the Workspace directory, or (2) type addresses in? [1/2]'
            $useDirectory = ($choice -eq '1')
        }

        if ($useDirectory) {
            $adminFile = Join-Path $KeyFolder 'directory-admin.txt'
            if (-not $DirectoryAdmin -and (Test-Path $adminFile)) {
                $DirectoryAdmin = (Get-Content $adminFile -Raw).Trim()
                Write-Status "Directory admin: $DirectoryAdmin (saved)" Success
            }
            if (-not $DirectoryAdmin) {
                $DirectoryAdmin = Read-Host "  $DomainName super admin email to use for the directory lookup"
            }

            $script:LastDirectoryAdmin = $DirectoryAdmin
            Write-Status "Pulling mailbox list from the Workspace directory (as $DirectoryAdmin)..." Info
            try {
                $directoryUsers = Get-DirectoryMailboxes -ClientEmail $ClientEmail -PrivateKeyPem $PrivateKeyPem -ImpersonateEmail $DirectoryAdmin
            } catch {
                $msg = $_.Exception.Message
                Write-Status "Directory pull failed: $msg" Error
                if (Test-KeyMismatchError $msg) {
                    # Caught by the backup flow, which offers to choose a different key.
                    Write-Host "  This service account's Client ID isn't authorized in the $DomainName Admin console."
                    throw "KEYMISMATCH: $msg"
                }
                Write-Host "  Likely causes:"
                Write-Host "  - Admin SDK API not enabled for this project: https://console.cloud.google.com/apis/library/admin.googleapis.com"
                Write-Host "  - https://www.googleapis.com/auth/admin.directory.user.readonly missing from this"
                Write-Host "    service account's scopes at https://admin.google.com/ac/owl/domainwidedelegation"
                Write-Host "  - $DirectoryAdmin isn't a real super admin (or lacks directory read rights)"
                throw
            }
            Set-Content -Path $adminFile -Value $DirectoryAdmin
            $script:DirectoryPullWorked = $true
            $directoryUsers | ForEach-Object { $pool.Add($_) }
            Write-Status "Found $($pool.Count) mailboxes in the directory" Success
        } else {
            Write-Status 'Enter addresses now (blank line to finish)' Info
            while ($true) {
                $entry = Read-Host '  Mailbox'
                if ([string]::IsNullOrWhiteSpace($entry)) { break }
                $entry = $entry.Trim()
                if ($entry -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { Write-Status "'$entry' isn't an email address - skipped" Warn; continue }
                $pool.Add($entry)
            }
        }
    }

    $pool = @($pool | Select-Object -Unique)
    if ($pool.Count -eq 0) { return @() }

    return Select-Mailboxes -Candidates $pool
}

function Write-GYBOutputLine {
    # Collapses GYB's repeating per-batch progress lines ("Got N Message IDs",
    # "backed up N of M messages", "restoring N messages (x/y)") into one overwritten
    # status line, while milestone/stage lines ("Using backup folder...", "GYB needs
    # to...") still print normally. $InProgress tracks whether the cursor is mid-overwrite.
    # Messages Google turns away mid-run are counted and shown on the progress line rather
    # than printed. Two kinds, kept apart so the line says what really happened:
    #   busy    - "<HttpError 429/5xx ...>": Google overloaded; usually fine on a re-run
    #             ($script:StreamSkipped)
    #   refused - any other "<HttpError 4xx ...>", or "ERROR: 400: ... Skipping message
    #             restore." while restoring: Google rejected that message itself, which a
    #             re-run won't fix ($script:StreamRefused)
    # Google's reason for each refusal is tallied in $script:StreamReasons for the end of
    # the run. GYB's own retry chatter ("Temp error ... Backing off", "attempt 1/10") is hidden.
    # The log file still gets every line.
    # A whole batch Google refuses shows as "400: Precondition check failed. - failedPrecondition"
    # followed by "- Giving up." That first line is held in $script:PendingError until the next
    # line shows whether GYB gave up and carried on (counted in $script:StreamRefusedBatches) or
    # stopped (printed as a real error).
    param([string]$Line, [ref]$InProgress)

    if ([string]::IsNullOrWhiteSpace($Line)) { return }
    $Line = $Line.Trim()

    if ($Line -match '^-\s*Giving up\.?$') {
        if ($script:PendingError) { Add-RefusalReason (($script:PendingError -replace '^\d{3}:\s*', '') -replace '\s*-\s*\w+$', '') }
        $script:PendingError = $null
        $script:StreamRefusedBatches++
        $Line = $script:LastProgressLine
        if (-not $Line) { return }
    } elseif ($Line -match '^\d{3}: .+ - \w+$') {
        if ($script:PendingError) { Write-PendingGybError -InProgress $InProgress }
        $script:PendingError = $Line
        return
    } elseif ($script:PendingError) {
        Write-PendingGybError -InProgress $InProgress
    }

    $isProgress = $Line -match '^(Got \d+ Message IDs|back(ed|ing) up \d+ of \d+ messages|refreshed \d+ of \d+ messages|restor(ing|ed) .*\(\d+/\d+\))$'
    if ($Line -match '^<HttpError (\d{3})') {
        $httpCode = [int]$Matches[1]
        if ($httpCode -eq 429 -or $httpCode -ge 500) {
            $script:StreamSkipped++
        } else {
            $script:StreamRefused++
            $why = if ($Line -match 'returned "([^"]+)"') { $Matches[1] } else { "HTTP $httpCode" }
            Add-RefusalReason $why
        }
        $Line = $script:LastProgressLine
        $isProgress = $true
    } elseif ($Line -match 'Skipping message restore') {
        $script:StreamRefused++
        $why = if ($Line -match 'ERROR:\s*\d{3}:\s*(.+?)\.?\s*Skipping message restore') { $Matches[1] } else { $Line }
        Add-RefusalReason $why
        $Line = $script:LastProgressLine
        $isProgress = $true
    } elseif ($Line -match '^(Temp error|attempt \d+/\d+)') {
        return
    } elseif ($isProgress) {
        $script:LastProgressLine = $Line
    }

    if ($isProgress) {
        $shown = $Line
        $issues = Format-SkippedText -Skipped $script:StreamSkipped -Refused $script:StreamRefused -Batches $script:StreamRefusedBatches
        if ($issues) { $shown += "  - $issues" }
        Write-Host ("`r" + $shown.PadRight(80)) -NoNewline
        $InProgress.Value = $true
    } else {
        if ($InProgress.Value) {
            Write-Host ''
            $InProgress.Value = $false
        }
        Write-Host $Line
    }
}

function Write-PendingGybError {
    # Prints a held GYB error line that turned out not to be a skipped batch.
    param([ref]$InProgress)
    if ($InProgress.Value) { Write-Host ''; $InProgress.Value = $false }
    Write-Host $script:PendingError
    $script:PendingError = $null
}

function Format-SkippedText {
    # "Google busy, 3 skipped", "1 refused by Google", "2 batches refused", joined with "; ",
    # or '' for none.
    param([int]$Skipped, [int]$Refused, [int]$Batches)
    $bits = @()
    if ($Skipped -gt 0) { $bits += "Google busy, $Skipped skipped" }
    if ($Refused -gt 0) { $bits += "$Refused refused by Google" }
    if ($Batches -gt 0) { $bits += "$Batches $(if ($Batches -eq 1) { 'batch' } else { 'batches' }) refused" }
    return ($bits -join '; ')
}

function Add-RefusalReason {
    # Tallies Google's reason for a refused message or batch, for Write-RefusalReasons.
    param([string]$Reason)
    $Reason = $Reason.Trim()
    if (-not $Reason) { $Reason = 'no reason given' }
    if ($script:StreamReasons.ContainsKey($Reason)) { $script:StreamReasons[$Reason]++ } else { $script:StreamReasons[$Reason] = 1 }
}

function Write-RefusalReasons {
    # Lists Google's reasons for what it refused, one line each with a count.
    param([hashtable]$Reasons, [string]$LogFile)
    if (-not $Reasons -or $Reasons.Count -eq 0) { return }
    Write-Host "  Google's reason$(if ($Reasons.Count -gt 1) { 's' }):"
    foreach ($k in ($Reasons.Keys | Sort-Object)) {
        $n = $Reasons[$k]
        Write-Host "    $k$(if ($n -gt 1) { " (x$n)" })"
    }
    Write-Host "  Full GYB error lines are in $LogFile"
}

function Invoke-GYBStreamed {
    # Runs GYB with every output line appended to $LogFile and shown through the progress
    # collapser. Returns GYB's exit code. Used by both backups and restores. Only for runs
    # that can't stop to ask anything - sign-ins, which do, run GYB directly instead.
    param([string]$GybExe, [string[]]$Arguments, [string]$LogFile)

    $inProgress = $false
    $script:StreamSkipped = 0
    $script:StreamRefusedBatches = 0
    $script:StreamRefused = 0
    $script:StreamReasons = @{}
    $script:PendingError = $null
    $script:LastProgressLine = ''
    & $GybExe @Arguments 2>&1 |
        Tee-Object -FilePath $LogFile -Append |
        ForEach-Object {
            $item = $_
            if ($item -is [System.Management.Automation.ErrorRecord]) {
                # Native stderr comes through as ErrorRecord objects. GYB sometimes writes a
                # blank stderr line, which shows up with no real message - that's just noise
                # from the redirect, not an actual error, so skip it on screen.
                if ([string]::IsNullOrWhiteSpace($item.Exception.Message)) { return }
                Write-GYBOutputLine -Line $item.Exception.Message -InProgress ([ref]$inProgress)
            } else {
                Write-GYBOutputLine -Line $item.ToString() -InProgress ([ref]$inProgress)
            }
        }
    $code = $LASTEXITCODE
    if ($script:PendingError) { $ip = $inProgress; Write-PendingGybError -InProgress ([ref]$ip); $inProgress = $ip }
    if ($inProgress) { Write-Host '' }
    return $code
}

function Invoke-GYBWithRerun {
    # Runs GYB once; if it finished but Google was busy (503s and the like) or refused whole
    # batches, runs it once more - GYB only redoes what's missing, so the second pass is short.
    # Messages Google refused on their own don't trigger the second pass (a re-run gets the
    # same answer), though one that happens anyway retries them too. Returns
    # @{ ExitCode; Skipped (all kinds); Retryable (busy + batches); Refused; Text; Reasons }
    # for the last pass.
    param([string]$GybExe, [string[]]$Arguments, [string]$LogFile, [string]$What)
    $code = Invoke-GYBStreamed -GybExe $GybExe -Arguments $Arguments -LogFile $LogFile
    if ($code -eq 0 -and ($script:StreamSkipped + $script:StreamRefusedBatches) -gt 0) {
        $text = Format-SkippedText -Skipped $script:StreamSkipped -Refused $script:StreamRefused -Batches $script:StreamRefusedBatches
        Write-Status "$text - running $What once more to pick up what was missed" Warn
        $code = Invoke-GYBStreamed -GybExe $GybExe -Arguments $Arguments -LogFile $LogFile
    }
    return @{
        ExitCode  = $code
        Skipped   = $script:StreamSkipped + $script:StreamRefusedBatches + $script:StreamRefused
        Retryable = $script:StreamSkipped + $script:StreamRefusedBatches
        Refused   = $script:StreamRefused
        Text      = (Format-SkippedText -Skipped $script:StreamSkipped -Refused $script:StreamRefused -Batches $script:StreamRefusedBatches)
        Reasons   = $script:StreamReasons.Clone()
    }
}

function Write-RunSummary {
    # Prints the end-of-run table. Row by row rather than via Format-Table, which can come out
    # blank when the console width can't be detected (seen when output is redirected or run
    # remotely). $Results rows need Item, Status and Elapsed.
    param([object[]]$Results, [string]$ItemHeader)
    Write-Host ''
    Write-Status '=== Summary ===' Info
    $width = [Math]::Max($ItemHeader.Length, ($Results | ForEach-Object { $_.Item.Length } | Measure-Object -Maximum).Maximum)
    Write-Host ("  {0,-$width}  {1,-7}  {2}" -f $ItemHeader, 'Status', 'Elapsed')
    foreach ($r in $Results) {
        $color = switch ($r.Status) { 'OK' { 'Green' } 'PARTIAL' { 'Yellow' } default { 'Red' } }
        Write-Host ("  {0,-$width}  {1,-7}  {2}" -f $r.Item, $r.Status, $r.Elapsed) -ForegroundColor $color
    }
    Write-Host ''
}

function Get-BackupRootsFile { Join-Path $InstallDir 'gyb-backup-roots.txt' }

function Add-BackupRoot {
    # Remembers a folder that holds GYB backups, so restore mode can list what's there later.
    param([string]$Root)
    try { $full = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/') } catch { return }
    $file = Get-BackupRootsFile
    $known = @()
    if (Test-Path $file) { $known = @(Get-Content $file | Where-Object { $_.Trim() }) }
    if ($known -notcontains $full) {
        New-Item -ItemType Directory -Path (Split-Path $file -Parent) -Force | Out-Null
        Add-Content -Path $file -Value $full
    }
}

function Invoke-GYBBackups {
    # -Personal backs up through saved Gmail sign-ins instead of a domain's service account.
    param([string]$GybExe, [string[]]$MailboxList, [string]$BackupRoot, [string]$ConfigFolder, [switch]$Personal)

    New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
    Add-BackupRoot -Root $BackupRoot
    $logDir = Join-Path $BackupRoot '_logs'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $logFile = Join-Path $logDir "backup-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"

    $results = @()
    $i = 0
    foreach ($mailbox in $MailboxList) {
        $i++
        Write-Host ''
        Write-Status "[$i/$($MailboxList.Count)] Backing up $mailbox" Info

        $folder = Join-Path $BackupRoot "GYB-GMail-Backup-$mailbox"
        $start = Get-Date
        $gybArgs = @('--email', $mailbox)
        if (-not $Personal) { $gybArgs += '--service-account' }
        $gybArgs += @('--config-folder', $ConfigFolder, '--action', 'backup', '--local-folder', $folder)
        $run = Invoke-GYBWithRerun -GybExe $GybExe -Arguments $gybArgs -LogFile $logFile -What 'this mailbox'
        $exitCode = $run.ExitCode
        $elapsed = (Get-Date) - $start

        if ($exitCode -eq 0 -and $run.Skipped -gt 0) {
            if ($run.Retryable -gt 0) {
                Write-Status "$mailbox finished with some mail missing ($($run.Text)) - run it again later to pick up what was missed" Warn
            } else {
                Write-Status "$mailbox finished, but Google refused some messages ($($run.Text)) - a re-run won't change that" Warn
            }
            Write-RefusalReasons -Reasons $run.Reasons -LogFile $logFile
            $status = 'PARTIAL'
            $script:GybExitCode = 1
        } elseif ($exitCode -eq 0) {
            Write-Status "$mailbox done in $([int]$elapsed.TotalMinutes)m $($elapsed.Seconds)s" Success
            $status = 'OK'
        } else {
            Write-Status "$mailbox failed (exit $exitCode) - see $logFile" Error
            $status = 'FAILED'
            $script:GybExitCode = 1
        }

        $results += [PSCustomObject]@{
            Item    = $mailbox
            Status  = $status
            Elapsed = $elapsed.ToString('hh\:mm\:ss')
        }
    }

    Write-RunSummary -Results $results -ItemHeader 'Mailbox'

    $failCount = @($results | Where-Object { $_.Status -ne 'OK' }).Count
    if ($failCount -gt 0) {
        Write-Status "$failCount of $($results.Count) mailboxes didn't finish cleanly - just re-run the script, GYB backups are incremental so it'll pick up where it left off" Warn
    } else {
        Write-Status "All $($results.Count) mailboxes backed up successfully" Success
    }
    Write-Status "Full log: $logFile" Info
}



# ---------------------------------------------------------------------------
# Personal Gmail accounts (restore targets)
# ---------------------------------------------------------------------------
# Personal @gmail.com accounts can't use a service account. GYB signs in to each one in a
# browser instead, using an OAuth "Desktop app" client from a Cloud project you own. The
# client lives in gyb-personal\client_secrets.json and each account's sign-in in
# gyb-personal\<address>.cfg; GYB reads both from that folder via --config-folder.

function Get-PersonalDir { Join-Path $InstallDir 'gyb-personal' }

function Write-Utf8NoBom {
    # GYB is Python and reads these files without expecting a byte-order mark, which
    # Windows PowerShell's Set-Content -Encoding UTF8 would add.
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-PersonalAccounts {
    # Gmail addresses that have a saved GYB sign-in.
    param([string]$PersonalDir)
    if (-not (Test-Path $PersonalDir)) { return @() }
    return @(Get-ChildItem -Path $PersonalDir -Filter '*.cfg' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like '*@*.cfg' } | ForEach-Object { $_.BaseName } | Sort-Object)
}

function Get-PersonalClient {
    # The OAuth client GYB uses for personal sign-ins, or $null if it isn't set up yet.
    param([string]$PersonalDir)
    $file = Join-Path $PersonalDir 'client_secrets.json'
    if (-not (Test-Path $file)) { return $null }
    try {
        $json = Get-Content $file -Raw | ConvertFrom-Json
        if ($json.installed.client_id -and $json.installed.client_secret) {
            return [PSCustomObject]@{
                ClientId     = $json.installed.client_id
                ClientSecret = $json.installed.client_secret
                ProjectId    = $json.installed.project_id
            }
        }
    } catch {}
    return $null
}

function Test-OAuthClient {
    # Same trick GYB uses: send a deliberately invalid sign-in code. "invalid_grant" means
    # Google recognised the client ID and secret; "invalid_client" means one of them is wrong.
    # Returns $true, $false, or $null when Google couldn't be reached to tell.
    param([string]$ClientId, [string]$ClientSecret)
    $body = @{
        client_id     = $ClientId
        client_secret = $ClientSecret
        code          = 'ThisIsAnInvalidCodeOnlyBeingUsedToTestIfClientAndSecretAreValid'
        redirect_uri  = 'urn:ietf:wg:oauth:2.0:oob'
        grant_type    = 'authorization_code'
    }
    try {
        Invoke-RestMethod -Uri 'https://oauth2.googleapis.com/token' -Method Post -Body $body -ErrorAction Stop | Out-Null
        return $true
    } catch {
        $text = Get-HttpErrorBody -ErrorRecord $_
        if (-not $text) { return $null }
        try { $err = ($text | ConvertFrom-Json).error } catch { return $null }
        if ($err -eq 'invalid_grant') { return $true }
        if ($err -in @('invalid_client', 'unauthorized_client')) { return $false }
        return $null
    }
}

function Get-KnownProjectIds {
    # Cloud projects already used for Workspace service accounts - good candidates to hold the
    # personal sign-in client too, since their Gmail API is already on.
    $ids = @()
    foreach ($p in (Get-DomainProfiles -DomainsRoot (Join-Path $InstallDir 'gyb-domains'))) {
        $key = Test-ServiceAccountKeyFile -Path $p.KeyFile
        if ($key -and $key.project_id) { $ids += $key.project_id }
    }
    return @($ids | Sort-Object -Unique)
}

function Invoke-PersonalClientSetup {
    # One-time browser walkthrough that creates the OAuth "Desktop app" client personal Gmail
    # sign-ins go through, then writes client_secrets.json in the format GYB expects.
    param([string]$PersonalDir)

    Write-Host ''
    Write-Status '=== One-time setup: let GYB sign in to personal Gmail accounts ===' Info
    Write-Host '  Use the Google account that owns your Cloud project for these steps (not the Gmail'
    Write-Host '  accounts you are restoring into).'
    Write-Host ''

    # Which Cloud project holds the client
    $known = @(Get-KnownProjectIds)
    $projectId = $null
    if ($known.Count -gt 0) {
        Write-Status 'Cloud projects already used for Workspace backups:' Info
        for ($i = 0; $i -lt $known.Count; $i++) { Write-Host ('  {0,3}) {1}' -f ($i + 1), $known[$i]) }
        Write-Host '    O) Another project (type its ID)'
        $pick = (Read-Host 'Which project should hold the Gmail sign-in client? [1]').Trim()
        if (-not $pick) { $pick = '1' }
        if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $known.Count) { $projectId = $known[[int]$pick - 1] }
    }
    while (-not $projectId) {
        $typed = (Read-Host '  Cloud project ID (e.g. gyb-sa-516623)').Trim().ToLowerInvariant()
        if ($typed -match '^[a-z][a-z0-9-]{4,28}[a-z0-9]$') { $projectId = $typed }
        else { Write-Status "That doesn't look like a project ID - it's the lowercase ID shown in the console's project picker" Warn }
    }
    Write-Status "Project: $projectId" Success

    Write-Status 'Step 1: Enable the Gmail API (skip if it already says API Enabled)' Info
    $url = "https://console.cloud.google.com/apis/library/gmail.googleapis.com?project=$projectId"
    Write-Host "  Opening: $url"; Start-Process $url
    Read-Host '  Press Enter when done' | Out-Null

    Write-Status 'Step 2: Enable the Google Drive API (used only to check free storage before restoring)' Info
    $url = "https://console.cloud.google.com/apis/library/drive.googleapis.com?project=$projectId"
    Write-Host "  Opening: $url"; Start-Process $url
    Read-Host '  Press Enter when done' | Out-Null

    Write-Status 'Step 3: Set up the sign-in screen (Google Auth Platform)' Info
    $url = "https://console.cloud.google.com/auth/overview?project=$projectId"
    Write-Host "  Opening: $url"
    Write-Host '  - If it shows "Get started": App name GYB, your email as support email, Audience'
    Write-Host '    EXTERNAL, your email as contact, agree, Create.'
    Write-Host '  - If it is already set up, open Audience and make sure User type is External'
    Write-Host '    (personal Gmail accounts can''t sign in to an Internal app). Leave it in Testing.'
    Start-Process $url
    Read-Host '  Press Enter when done' | Out-Null

    Write-Status 'Step 4: Create the sign-in client' Info
    $url = "https://console.cloud.google.com/auth/clients/create?project=$projectId"
    Write-Host "  Opening: $url"
    Write-Host '  - Application type: Desktop app. Name: GYB. Click Create.'
    Write-Host '  - Download the JSON into the folder you ran this from, or keep the window open to'
    Write-Host '    copy the Client ID and Client secret.'
    Start-Process $url
    Read-Host '  Press Enter when done' | Out-Null

    # Prefer a downloaded client_secret_*.json in the current or script folder.
    $clientId = $null; $clientSecret = $null
    $searchDirs = @($ScriptFolder, (Get-Location).Path) | Where-Object { $_ } | Select-Object -Unique
    foreach ($dir in $searchDirs) {
        foreach ($f in (Get-ChildItem -Path $dir -Filter 'client_secret*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
            try { $j = Get-Content $f.FullName -Raw | ConvertFrom-Json } catch { continue }
            if (-not $j.installed.client_id) { continue }
            $use = Read-Host "  Found $($f.Name) - use it? (y/n)"
            if ($use -eq 'y') { $clientId = $j.installed.client_id; $clientSecret = $j.installed.client_secret; break }
        }
        if ($clientId) { break }
    }

    while ($true) {
        if (-not $clientId) {
            $clientId = (Read-Host '  Client ID').Trim()
            $clientSecret = (Read-Host '  Client secret').Trim()
        }
        $valid = Test-OAuthClient -ClientId $clientId -ClientSecret $clientSecret
        if ($valid -eq $true) { Write-Status 'Google accepted the sign-in client ID and secret' Success; break }
        if ($null -eq $valid) { Write-Status "Couldn't confirm the sign-in client with Google - continuing anyway" Warn; break }
        Write-Status 'Google rejected that client ID or secret - check for extra spaces and try again' Error
        $clientId = $null; $clientSecret = $null
    }

    New-Item -ItemType Directory -Path $PersonalDir -Force | Out-Null
    $data = [ordered]@{
        installed = [ordered]@{
            auth_provider_x509_cert_url = 'https://www.googleapis.com/oauth2/v1/certs'
            auth_uri                    = 'https://accounts.google.com/o/oauth2/auth'
            client_id                   = $clientId
            client_secret               = $clientSecret
            project_id                  = $projectId
            redirect_uris               = @('urn:ietf:wg:oauth:2.0:oob', 'http://localhost')
            token_uri                   = 'https://accounts.google.com/o/oauth2/token'
        }
    }
    Write-Utf8NoBom -Path (Join-Path $PersonalDir 'client_secrets.json') -Text ($data | ConvertTo-Json -Depth 4)
    Write-Status "Sign-in client saved for project $projectId" Success
}

function Test-PersonalSignIn {
    # Checks a saved Gmail sign-in by asking Google for a fresh access token. Returns
    # @{ State = 'Valid' | 'Expired' | 'Missing' | 'Unknown'; Token = <access token or $null> }.
    # Expired is common: sign-ins through a project in Testing mode lapse after about a week.
    param([string]$PersonalDir, [string]$Email)
    $cfg = Join-Path $PersonalDir "$Email.cfg"
    if (-not (Test-Path $cfg)) { return @{ State = 'Missing'; Token = $null } }
    try { $data = Get-Content $cfg -Raw | ConvertFrom-Json } catch { return @{ State = 'Expired'; Token = $null } }
    if (-not $data.refresh_token) { return @{ State = 'Expired'; Token = $null } }

    $clientId = "$($data.client_id)"
    if ($clientId -and $clientId -notmatch '\.apps\.googleusercontent\.com$') { $clientId += '.apps.googleusercontent.com' }
    $body = @{
        client_id     = $clientId
        client_secret = $data.client_secret
        refresh_token = $data.refresh_token
        grant_type    = 'refresh_token'
    }
    try {
        $resp = Invoke-RestMethod -Uri 'https://oauth2.googleapis.com/token' -Method Post -Body $body -ErrorAction Stop
        return @{ State = 'Valid'; Token = $resp.access_token; Scope = "$($resp.scope)" }
    } catch {
        $text = Get-HttpErrorBody -ErrorRecord $_
        if ($text) {
            try { $err = ($text | ConvertFrom-Json).error } catch { $err = $null }
            if ($err -in @('invalid_grant', 'invalid_client', 'unauthorized_client')) { return @{ State = 'Expired'; Token = $null } }
        }
        return @{ State = 'Unknown'; Token = $null }
    }
}

function Get-GmailStorage {
    # Free storage for a Gmail account via the Drive API (Gmail, Drive and Photos share it).
    # Returns @{ Limit; Usage } in bytes (Limit $null = no limit reported), or $null if the
    # check isn't possible (Drive API off, quota permission not granted, offline).
    param([string]$AccessToken)
    if (-not $AccessToken) { return $null }
    try {
        $about = Invoke-RestMethod -Uri 'https://www.googleapis.com/drive/v3/about?fields=storageQuota' `
            -Headers @{ Authorization = "Bearer $AccessToken" } -ErrorAction Stop
        $limit = if ($about.storageQuota.limit) { [int64]$about.storageQuota.limit } else { $null }
        return @{ Limit = $limit; Usage = [int64]$about.storageQuota.usage }
    } catch { return $null }
}

function Test-PersonalScope {
    # Whether a sign-in's granted permissions (Google returns them with every token refresh)
    # allow backups or restores. Restore-only sign-ins (gmail.insert) can't back up.
    # An empty scope string means Google didn't say, so it's given the benefit of the doubt.
    param([string]$Scope, [ValidateSet('Backup', 'Restore')][string]$Need)
    if (-not $Scope) { return $true }
    $full = $Scope -match 'mail\.google\.com/|gmail\.modify'
    if ($Need -eq 'Backup') { return ($full -or $Scope -match 'gmail\.readonly') }
    return ($full -or $Scope -match 'gmail\.insert')
}

function Confirm-PersonalAccess {
    # Makes sure each Gmail address has a working sign-in with the permission needed, signing
    # in new, expired or under-permissioned accounts now so the long runs afterwards can go
    # unattended. Returns @{ Tokens = @{address = access token}; Failed = @(addresses) }.
    param([string]$GybExe, [string]$PersonalDir, [string[]]$Emails, [ValidateSet('Backup', 'Restore')][string]$Need)
    $tokens = @{}
    $failed = @()
    foreach ($t in $Emails) {
        $check = Test-PersonalSignIn -PersonalDir $PersonalDir -Email $t
        $needSignIn = $false
        $renewing = $false
        switch ($check.State) {
            'Valid' {
                if (Test-PersonalScope -Scope $check.Scope -Need $Need) {
                    Write-Status "$t is signed in" Success; $tokens[$t] = $check.Token
                } else {
                    Write-Status "$t is signed in for restores only - signing in again with backup permission" Warn
                    $needSignIn = $true; $renewing = $true
                }
            }
            'Unknown' { Write-Status "Couldn't confirm $t's sign-in with Google - continuing" Warn }
            'Expired' {
                Write-Status "$t's sign-in has expired - signing in again" Warn
                $needSignIn = $true; $renewing = $true
            }
            'Missing' { $needSignIn = $true }
        }
        if ($needSignIn) {
            $cfg = Join-Path $PersonalDir "$t.cfg"
            if (Test-Path $cfg) { Move-Item -Path $cfg -Destination "$cfg.old" -Force }
            if (-not (Get-PersonalClient -PersonalDir $PersonalDir)) { Invoke-PersonalClientSetup -PersonalDir $PersonalDir }
            if (Invoke-PersonalSignIn -GybExe $GybExe -PersonalDir $PersonalDir -Email $t -AlreadyTestUser:$renewing) {
                $tokens[$t] = (Test-PersonalSignIn -PersonalDir $PersonalDir -Email $t).Token
            } else {
                $failed += $t
            }
        }
    }
    return @{ Tokens = $tokens; Failed = $failed }
}

function Invoke-PersonalSignIn {
    # Adds the account as a test user, then hands the console to GYB for its permissions
    # menu and browser sign-in. GYB writes <address>.cfg when it succeeds.
    # -AlreadyTestUser skips the test-user step when an expired sign-in is being renewed.
    param([string]$GybExe, [string]$PersonalDir, [string]$Email, [switch]$AlreadyTestUser)

    $client = Get-PersonalClient -PersonalDir $PersonalDir
    Write-Host ''
    Write-Status "Signing in $Email" Info

    if (-not $AlreadyTestUser) {
        $url = "https://console.cloud.google.com/auth/audience?project=$($client.ProjectId)"
        Write-Host '  First add it as a test user (the sign-in client is in Testing mode):'
        Write-Host "  Opening: $url"
        Write-Host "  - Under Test users click + Add users, enter $Email, Save."
        Start-Process $url
        Read-Host '  Press Enter when done' | Out-Null
    }

    $menuKeys = 'type 0 Enter, 5 Enter, 7 Enter'
    Write-Host ''
    Write-Host '  Next comes GYB''s permission menu. Here''s what happens:'
    Write-Host '    1) Press Enter below to open the menu. GYB clears the screen when it opens;'
    Write-Host "       the keys stay in this window's title bar."
    Write-Host "    2) In the menu, $menuKeys."
    Write-Host '         0 = Gmail Backup And Restore (one sign-in covers both)'
    Write-Host '         5 = turns OFF Groups Restore (personal accounts don''t have it)'
    Write-Host '         7 = Continue (6, Storage Quota, stays on - it powers the free-space check)'
    Write-Host "    3) A browser opens. Sign in as $Email, click Continue on 'Google hasn't"
    Write-Host "       verified this app', tick every permission box, and Continue."
    Read-Host '  Press Enter to open the menu' | Out-Null

    # GYB gets the console itself (Start-Process -NoNewWindow) so its menu and prompts reach
    # you. Calling it with & here would let PowerShell capture its output as this function's
    # return value, leaving GYB waiting on a menu you can't see. The quota action only reads
    # storage figures, so it's a safe thing to sign in with.
    $gybArgs = @('--email', $Email, '--config-folder', $PersonalDir, '--action', 'quota') | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }
    # GYB clears the screen when its menu opens, so the keys to press go in the title bar too.
    $oldTitle = $null
    try { $oldTitle = $Host.UI.RawUI.WindowTitle; $Host.UI.RawUI.WindowTitle = "GYB menu: $menuKeys" } catch { }
    try {
        Microsoft.PowerShell.Management\Start-Process -FilePath $GybExe -ArgumentList $gybArgs -NoNewWindow -Wait | Out-Null
    } finally {
        if ($null -ne $oldTitle) { try { $Host.UI.RawUI.WindowTitle = $oldTitle } catch { } }
    }
    Write-Host ''

    $check = Test-PersonalSignIn -PersonalDir $PersonalDir -Email $Email
    if ($check.State -eq 'Valid' -or ($check.State -eq 'Unknown' -and (Test-Path (Join-Path $PersonalDir "$Email.cfg")))) {
        Write-Status "$Email is signed in" Success
        return $true
    }
    Write-Status "$Email didn't finish signing in" Error
    return $false
}

function Format-Bytes {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N0} MB' -f ($Bytes / 1MB) }
    return '{0:N0} KB' -f ($Bytes / 1KB)
}

# ---------------------------------------------------------------------------
# Restore mode
# ---------------------------------------------------------------------------

function Find-GYBBackups {
    # Backups in the given folders: any GYB-GMail-Backup-* subfolder holding a msg-db.sqlite,
    # or a folder that is itself a backup. RestoredTo lists Gmail accounts GYB has restored it
    # into before (GYB keeps a <address>-restored.sqlite resume file per target account).
    param([string[]]$Roots)
    $found = @()
    $seen = @{}
    foreach ($root in $Roots) {
        if (-not $root -or -not (Test-Path $root)) { continue }
        $folders = @()
        if (Test-Path (Join-Path $root 'msg-db.sqlite')) { $folders += Get-Item $root }
        $folders += @(Get-ChildItem -Path $root -Directory -Filter 'GYB-GMail-Backup-*' -ErrorAction SilentlyContinue)
        foreach ($f in $folders) {
            $db = Join-Path $f.FullName 'msg-db.sqlite'
            if (-not (Test-Path $db)) { continue }
            if ($seen.ContainsKey($f.FullName)) { continue }
            $seen[$f.FullName] = $true
            $restoredTo = @(Get-ChildItem -Path $f.FullName -Filter '*-restored.sqlite' -File -ErrorAction SilentlyContinue |
                ForEach-Object { $_.Name -replace '-restored\.sqlite$', '' })
            $found += [PSCustomObject]@{
                Mailbox    = ($f.Name -replace '^GYB-GMail-Backup-', '')
                Folder     = $f.FullName
                Root       = (Split-Path $f.FullName -Parent)
                LastBackup = (Get-Item $db).LastWriteTime
                RestoredTo = $restoredTo
            }
        }
    }
    return @($found | Sort-Object Mailbox, Folder)
}

function Measure-GYBBackup {
    # Message count and total size of a backup's .eml files.
    param([string]$Folder)
    $count = 0; $bytes = [int64]0
    try {
        $dir = New-Object System.IO.DirectoryInfo($Folder)
        $skip = (Join-Path $Folder 'extracted') + [IO.Path]::DirectorySeparatorChar
        foreach ($file in $dir.EnumerateFiles('*.eml', [System.IO.SearchOption]::AllDirectories)) {
            if ($file.FullName.StartsWith($skip, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $count++; $bytes += $file.Length
        }
    } catch {}
    return @{ Count = $count; Bytes = $bytes }
}

function Get-RestoreSearchRoots {
    # Every folder backups have been saved to (remembered by backup runs), plus -BackupRoot.
    $roots = @()
    $file = Get-BackupRootsFile
    if (Test-Path $file) { $roots += @(Get-Content $file | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    # The default -BackupRoot only counts if it exists (or was passed), so a folder that was
    # never used doesn't show up as "can't reach".
    if ($BackupRootWasPassed -or (Test-Path $BackupRoot)) { $roots += $BackupRoot }
    return @($roots | Select-Object -Unique)
}

function Select-BackupsToRestore {
    # Numbered list of backups found in the known folders; "O" adds another folder to look in.
    param([string]$Purpose = 'restore')
    $roots = @(Get-RestoreSearchRoots)
    $warned = @{}
    while ($true) {
        foreach ($r in $roots) {
            if (-not (Test-Path $r) -and -not $warned.ContainsKey($r)) {
                Write-Status "Can't reach $r right now (disconnected drive?) - skipping it" Warn
                $warned[$r] = $true
            }
        }
        $backups = @(Find-GYBBackups -Roots $roots)

        if ($backups.Count -eq 0) {
            Write-Host ''
            Write-Status 'No GYB backups found in the folders used so far.' Warn
            $path = (Read-Host 'Folder that holds your GYB backups (Enter to cancel)').Trim().Trim('"')
            if (-not $path) { return @() }
            if (Test-Path $path) { $roots += $path } else { Write-Status "Can't find $path" Warn }
            continue
        }

        Write-Host ''
        Write-Status 'Backups found:' Info
        $width = [Math]::Max(10, ($backups | ForEach-Object { $_.Mailbox.Length } | Measure-Object -Maximum).Maximum)
        for ($i = 0; $i -lt $backups.Count; $i++) {
            $b = $backups[$i]
            Write-Host ("  {0,3}) {1,-$width}  backed up {2:yyyy-MM-dd}  {3}" -f ($i + 1), $b.Mailbox, $b.LastBackup, $b.Root)
            if ($b.RestoredTo.Count -gt 0) {
                Write-Host ("       {0,-$width}  already restored to: {1}" -f '', ($b.RestoredTo -join ', ')) -ForegroundColor DarkGray
            }
        }
        Write-Host '    O) Look in another folder'

        $sel = (Read-Host "Which backups to $($Purpose)? (e.g. 1,3 or 2-4 - Enter to cancel)").Trim()
        if (-not $sel) { return @() }
        if ($sel -match '^[oO]') {
            $path = (Read-Host '  Folder to look in').Trim().Trim('"')
            if ($path -and (Test-Path $path)) {
                $roots += $path
                if (@(Find-GYBBackups -Roots @($path)).Count -gt 0) { Add-BackupRoot -Root $path }
            } elseif ($path) {
                Write-Status "Can't find $path" Warn
            }
            continue
        }
        $picked = @(ConvertFrom-SelectionText -Text $sel -Max $backups.Count)
        if ($picked.Count -eq 0) { continue }
        return @($picked | ForEach-Object { $backups[$_ - 1] })
    }
}

function Resolve-RestoreTargetKind {
    # Decides how an address is restored into: 'Workspace' (a domain set up here, via its
    # service account) or 'Personal' (browser sign-in). gmail.com is always Personal. A
    # domain not set up here is asked about once per run; the answer is cached in $Cache.
    param([string]$Email, [string]$DomainsRoot, [string]$PersonalDir, [hashtable]$Cache)
    $domain = ConvertTo-DomainName $Email
    if ($domain -in @('gmail.com', 'googlemail.com')) { return 'Personal' }
    if ($Cache.ContainsKey($domain)) { return $Cache[$domain] }
    if (@(Get-DomainProfiles -DomainsRoot $DomainsRoot | Where-Object { $_.Name -eq $domain }).Count -gt 0) { $kind = 'Workspace' }
    elseif (Test-Path (Join-Path $PersonalDir "$Email.cfg")) { $kind = 'Personal' }
    else {
        Write-Host "     $domain isn't set up here yet. Is it:"
        Write-Host '       1) A Google Workspace domain - set it up now (service account, no sign-in needed)'
        Write-Host '       2) A personal Google account that uses its own address - sign in through a browser'
        $kind = $null
        while (-not $kind) {
            $a = (Read-Host '     Choose [1]').Trim()
            if (-not $a -or $a -eq '1') { $kind = 'Workspace' } elseif ($a -eq '2') { $kind = 'Personal' }
            else { Write-Status 'Enter 1 or 2' Warn }
        }
    }
    $Cache[$domain] = $kind
    return $kind
}

function Get-WorkspaceStorage {
    # Free storage for a Workspace user via the Drive API, impersonated through the domain's
    # service account with the drive.appdata scope (already part of the delegated scopes).
    # Needs the Drive API on in the key's project. Returns @{ Limit; Usage } or $null. With
    # pooled storage Google reports the organization's figures.
    param([object]$Key, [string]$Email)
    try {
        $token = Get-ServiceAccountToken -ClientEmail $Key.client_email -PrivateKeyPem $Key.private_key `
            -ImpersonateEmail $Email -Scope 'https://www.googleapis.com/auth/drive.appdata'
        return (Get-GmailStorage -AccessToken $token)
    } catch { return $null }
}

function Invoke-DriveApiStep {
    # Turning on the Drive API is what lets restores check a Workspace account's free space.
    param([string]$ProjectId)
    if (-not $ProjectId) { return }
    $url = "https://console.cloud.google.com/apis/library/drive.googleapis.com?project=$ProjectId"
    Write-Status "Enable the Google Drive API for project $ProjectId (used for the free-space check; skip if it already says API Enabled)" Info
    Write-Host "  Opening: $url"; Start-Process $url
    Read-Host '  Press Enter when done' | Out-Null
}

function Invoke-RestoreFlow {
    param([string]$GybExe)

    $personalDir = Get-PersonalDir
    New-Item -ItemType Directory -Path $personalDir -Force | Out-Null

    # 1. Which backups
    $chosen = @(Select-BackupsToRestore)
    if ($chosen.Count -eq 0) { Write-Status 'Nothing selected - no restores run' Warn; return }

    # 2. Which account (and optional label) for each backup
    $domainsRoot = Join-Path $InstallDir 'gyb-domains'
    $accounts = @(Get-PersonalAccounts -PersonalDir $personalDir)
    $workspaceDomains = @(Get-DomainProfiles -DomainsRoot $domainsRoot | ForEach-Object { $_.Name })
    Write-Host ''
    if ($accounts.Count -gt 0) {
        Write-Status 'Gmail accounts already signed in:' Info
        for ($i = 0; $i -lt $accounts.Count; $i++) { Write-Host ('  {0,3}) {1}' -f ($i + 1), $accounts[$i]) }
    }
    Write-Status 'For each backup, enter the account to restore into - a number from the list, or an address.' Info
    if ($workspaceDomains.Count -gt 0) {
        Write-Host "  Addresses in $($workspaceDomains -join ', ') restore through that domain's service account."
    }
    Write-Host '  Original labels (Inbox, Sent, your labels) are kept. A label you enter is added on top.'

    $pairs = @()
    $previous = $null
    $kindCache = @{}
    foreach ($b in $chosen) {
        Write-Host ''
        while ($true) {
            $prompt = if ($previous) { "  $($b.Mailbox) -> account [$previous]" } else { "  $($b.Mailbox) -> account" }
            $in = (Read-Host $prompt).Trim()
            if (-not $in -and $previous) { $target = $previous; break }
            if ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $accounts.Count) { $target = $accounts[[int]$in - 1]; break }
            if ($in -match '^[^@\s]+@[^@\s]+\.[^@\s]+$') { $target = $in.ToLowerInvariant(); break }
            Write-Status 'Enter a number from the list or a full email address' Warn
        }
        $kind = Resolve-RestoreTargetKind -Email $target -DomainsRoot $domainsRoot -PersonalDir $personalDir -Cache $kindCache
        $label = (Read-Host '     Label for restored mail (Enter for none)').Trim()
        $pairs += [PSCustomObject]@{ Backup = $b; Target = $target; Kind = $kind; ConfigDir = $null; Label = $label; Messages = 0; Bytes = [int64]0 }
        $previous = $target
    }

    # 3. Make sure every target account is signed in before any upload starts, so all the
    #    browser clicking happens now and the restores can run unattended afterwards.
    Write-Host ''
    Write-Status 'Checking access to each account' Info
    $tokens = @{}
    $workspaceKeys = @{}
    $failedTargets = @()

    # Workspace targets: make sure the domain has a working key, testing it against the
    # target mailbox itself. A key that isn't authorized there can be swapped on the spot.
    foreach ($domain in @($pairs | Where-Object { $_.Kind -eq 'Workspace' } | ForEach-Object { ConvertTo-DomainName $_.Target } | Select-Object -Unique)) {
        $domainProfile = Select-DomainProfile -DomainsRoot $domainsRoot -Domain $domain
        Write-Status "Domain: $domain$(if ($domainProfile.IsNew) { ' (new - setting it up)' })" Success
        $key = Get-DomainKeyReady -DomainProfile $domainProfile -DomainsRoot $domainsRoot
        if ($domainProfile.IsNew) { Invoke-DriveApiStep -ProjectId $key.project_id }
        $domainTargets = @($pairs | Where-Object { $_.Kind -eq 'Workspace' -and (ConvertTo-DomainName $_.Target) -eq $domain } | ForEach-Object { $_.Target } | Select-Object -Unique)
        foreach ($t in $domainTargets) {
            $ok = $false
            for ($try = 1; $try -le 2 -and -not $ok; $try++) {
                if ((Test-GYBAuth -GybExe $GybExe -TestEmail $t -ConfigFolder $domainProfile.Dir) -eq 0) { $ok = $true; break }
                Write-Status "The service account couldn't open $t" Error
                Write-Host '  Common causes: the address doesn''t exist, the key isn''t authorized in this domain, or delegation is still propagating.'
                if ($try -eq 1) {
                    $next = (Read-Host '  (R)etry, choose a different (K)ey for this domain, or (S)kip it? [R]').Trim()
                    if ($next -match '^[sSnN]') { break }
                    if ($next -match '^[kK]') { $key = Set-DomainKey -DomainProfile $domainProfile -DomainsRoot $domainsRoot }
                }
            }
            if ($ok) {
                Set-DomainKeyStatus -Dir $domainProfile.Dir -ClientEmail $key.client_email
                Write-Status "$t is reachable through $($key.client_email)" Success
                $workspaceKeys[$t] = $key
            } else {
                $failedTargets += $t
            }
        }
        foreach ($p in $pairs) { if ($domainTargets -contains $p.Target) { $p.ConfigDir = $domainProfile.Dir } }
    }

    # Personal targets: saved browser sign-ins, renewed or created as needed.
    $personalTargets = @($pairs | Where-Object { $_.Kind -eq 'Personal' } | ForEach-Object { $_.Target } | Select-Object -Unique)
    if ($personalTargets.Count -gt 0) {
        $access = Confirm-PersonalAccess -GybExe $GybExe -PersonalDir $personalDir -Emails $personalTargets -Need 'Restore'
        foreach ($k in $access.Tokens.Keys) { $tokens[$k] = $access.Tokens[$k] }
        $failedTargets += $access.Failed
    }
    if ($failedTargets.Count -gt 0) {
        Write-Status "Skipping restores into $($failedTargets -join ', ') - access couldn't be confirmed. Re-run to try again." Warn
        $script:GybExitCode = 1
        $pairs = @($pairs | Where-Object { $failedTargets -notcontains $_.Target })
        if ($pairs.Count -eq 0) { return }
    }

    # 4. Plan: sizes, free space, and a final yes/no before anything is uploaded
    Write-Host ''
    Write-Status 'Measuring backups...' Info
    foreach ($p in $pairs) {
        $m = Measure-GYBBackup -Folder $p.Backup.Folder
        $p.Messages = $m.Count; $p.Bytes = $m.Bytes
    }

    Write-Host ''
    Write-Status 'Restore plan:' Info
    foreach ($p in $pairs) {
        Write-Host ("  {0}  ->  {1}" -f $p.Backup.Mailbox, $p.Target)
        $labelText = if ($p.Label) { "label `"$($p.Label)`"" } else { 'no extra label' }
        $resume = if ($p.Backup.RestoredTo -contains $p.Target) { ' - restored here before, so GYB resumes and skips what''s already there' } else { '' }
        $noun = if ($p.Messages -eq 1) { 'message' } else { 'messages' }
        Write-Host ("      {0:N0} {1}, {2}, {3}{4}" -f $p.Messages, $noun, (Format-Bytes $p.Bytes), $labelText, $resume) -ForegroundColor DarkGray
    }
    Write-Host ''
    foreach ($t in @($pairs | ForEach-Object { $_.Target } | Select-Object -Unique)) {
        $needed = ($pairs | Where-Object { $_.Target -eq $t } | Measure-Object -Property Bytes -Sum).Sum
        $isWorkspace = $workspaceKeys.ContainsKey($t)
        $storage = if ($isWorkspace) { Get-WorkspaceStorage -Key $workspaceKeys[$t] -Email $t } else { Get-GmailStorage -AccessToken $tokens[$t] }
        if ($storage -and -not $storage.Limit) {
            Write-Status "$t reports no storage limit - needs up to $(Format-Bytes $needed)" Success
        } elseif ($storage) {
            $free = $storage.Limit - $storage.Usage
            $detail = "{0} free of {1}, needs up to {2}" -f (Format-Bytes $free), (Format-Bytes $storage.Limit), (Format-Bytes $needed)
            if ($needed -gt $free) { Write-Status "$t may not have enough space: $detail" Warn }
            else { Write-Status "$t has $detail" Success }
        } else {
            Write-Status "Couldn't check free space on $t - needs up to $(Format-Bytes $needed)" Info
            if ($isWorkspace -and $workspaceKeys[$t].project_id) {
                Write-Host "  To check it next time, turn on the Google Drive API for project $($workspaceKeys[$t].project_id):" -ForegroundColor DarkGray
                Write-Host "  https://console.cloud.google.com/apis/library/drive.googleapis.com?project=$($workspaceKeys[$t].project_id)" -ForegroundColor DarkGray
            }
        }
    }

    Write-Host ''
    $go = Read-Host 'Start the restore? (y/n)'
    if ($go -ne 'y') { Write-Status 'Cancelled - nothing was restored' Warn; return }

    # 5. Run the restores one after another
    $logFile = Join-Path $LogDir "gyb-restore-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
    $results = @()
    $i = 0
    foreach ($p in $pairs) {
        $i++
        Write-Host ''
        $labelNote = if ($p.Label) { " (label `"$($p.Label)`")" } else { '' }
        Write-Status "[$i/$($pairs.Count)] Restoring $($p.Backup.Mailbox) into $($p.Target)$labelNote" Info

        if ($p.Kind -eq 'Workspace') {
            $gybArgs = @('--email', $p.Target, '--service-account', '--config-folder', $p.ConfigDir, '--action', 'restore', '--local-folder', $p.Backup.Folder)
        } else {
            $gybArgs = @('--email', $p.Target, '--config-folder', $personalDir, '--action', 'restore', '--local-folder', $p.Backup.Folder)
        }
        if ($p.Label) { $gybArgs += @('--label-restored', $p.Label) }

        $start = Get-Date
        $run = Invoke-GYBWithRerun -GybExe $GybExe -Arguments $gybArgs -LogFile $logFile -What 'this restore'
        $exitCode = $run.ExitCode
        $elapsed = (Get-Date) - $start

        if ($exitCode -eq 0 -and $run.Skipped -gt 0) {
            if ($run.Retryable -gt 0) {
                Write-Status "Finished with some mail not restored ($($run.Text)) - run it again later; GYB resumes and only sends what's missing" Warn
            } else {
                Write-Status "Finished, but Google refused some messages ($($run.Text)) - a re-run won't change that; the originals are still in the backup folder as .eml files" Warn
            }
            Write-RefusalReasons -Reasons $run.Reasons -LogFile $logFile
            $status = 'PARTIAL'
            $script:GybExitCode = 1
        } elseif ($exitCode -eq 0) {
            Write-Status "Done in $([int]$elapsed.TotalMinutes)m $($elapsed.Seconds)s" Success
            $status = 'OK'
        } else {
            Write-Status "Failed (exit $exitCode) - see $logFile" Error
            $status = 'FAILED'
            $script:GybExitCode = 1
        }
        $results += [PSCustomObject]@{
            Item    = "$($p.Backup.Mailbox) -> $($p.Target)"
            Status  = $status
            Elapsed = $elapsed.ToString('hh\:mm\:ss')
        }
    }

    Write-RunSummary -Results $results -ItemHeader 'Restore'
    $failCount = @($results | Where-Object { $_.Status -ne 'OK' }).Count
    if ($failCount -gt 0) {
        Write-Status "$failCount of $($results.Count) restores didn't finish cleanly - re-run and pick the same backups and accounts; GYB resumes where it stopped" Warn
    } else {
        Write-Status "All $($results.Count) restores finished" Success
    }
    Write-Status "Full log: $logFile" Info
}


# ---------------------------------------------------------------------------
# Extract mode
# ---------------------------------------------------------------------------

# MIME reader compiled with Add-Type on first use (C# 5, so Windows PowerShell 5.1's
# built-in compiler can build it). Returns each attachment already decoded, with a
# Category of Media, Documents or Other.
$GybMimeSource = @'
using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

namespace EdgeTools
{
    public class GybAttachment
    {
        public string Category;     // Media, Documents or Other
        public string FileName;     // decoded original name, or null if the part had none
        public string ContentType;
        public byte[] Data;
    }

    // Minimal MIME reader for GYB's .eml files: walks every part (including attached
    // emails), and returns the attachments and inline media it finds, already decoded.
    // Kept to C# 5 so Windows PowerShell 5.1's built-in compiler can build it.
    public static class GybMime
    {
        static readonly Encoding Latin1 = Encoding.GetEncoding(28591);

        static readonly HashSet<string> MediaExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            ".jpg", ".jpeg", ".png", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".heif",
            ".mp4", ".mov", ".m4v", ".avi", ".mkv", ".wmv", ".webm", ".3gp" };

        static readonly HashSet<string> DocExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            ".pdf", ".doc", ".docx", ".docm", ".dot", ".dotx", ".xls", ".xlsx", ".xlsm", ".xlsb",
            ".xlt", ".xltx", ".csv", ".ppt", ".pptx", ".pptm", ".pps", ".ppsx", ".odt", ".ods",
            ".odp", ".odg", ".rtf", ".txt", ".pages", ".numbers", ".key", ".wpd", ".xps" };

        static readonly HashSet<string> SkipTypes = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "application/pkcs7-signature", "application/x-pkcs7-signature",
            "application/pgp-signature", "application/pgp-encrypted" };

        public static List<GybAttachment> Extract(byte[] raw)
        {
            List<GybAttachment> result = new List<GybAttachment>();
            string text = Latin1.GetString(raw);   // 1 char per byte, so binary survives
            Walk(text, 0, text.Length, result, 0);
            return result;
        }

        static void Walk(string s, int start, int end, List<GybAttachment> result, int depth)
        {
            if (depth > 25 || start >= end) return;
            int bodyStart;
            Dictionary<string, string> headers = ParseHeaders(s, start, end, out bodyStart);

            Dictionary<string, string> ctParams;
            string ctype = ParseParams(Get(headers, "content-type"), out ctParams).ToLowerInvariant();
            if (ctype.Length == 0 || ctype.IndexOf('/') < 0) ctype = "text/plain";

            if (ctype.StartsWith("multipart/"))
            {
                string boundary;
                if (!ctParams.TryGetValue("boundary", out boundary) || string.IsNullOrEmpty(boundary)) return;
                foreach (int[] range in SplitMultipart(s, bodyStart, end, boundary))
                    Walk(s, range[0], range[1], result, depth + 1);
                return;
            }
            if (ctype == "message/rfc822")
            {
                Walk(s, bodyStart, end, result, depth + 1);   // attachments of a forwarded email
                return;
            }
            if (SkipTypes.Contains(ctype)) return;

            Dictionary<string, string> dParams;
            string disp = ParseParams(Get(headers, "content-disposition"), out dParams).ToLowerInvariant();
            string fileName;
            if (!dParams.TryGetValue("filename", out fileName) || string.IsNullOrEmpty(fileName))
                ctParams.TryGetValue("name", out fileName);
            if (!string.IsNullOrEmpty(fileName)) fileName = DecodeWords(fileName).Trim();
            if (string.IsNullOrEmpty(fileName)) fileName = null;
            bool isAttachment = disp == "attachment" || fileName != null;

            string ext = "";
            if (fileName != null)
            {
                int dot = fileName.LastIndexOf('.');
                if (dot >= 0) ext = fileName.Substring(dot);
            }

            string category = null;
            if (MediaExt.Contains(ext)) category = "Media";
            else if (DocExt.Contains(ext)) category = "Documents";
            else if (ctype.StartsWith("image/") || ctype.StartsWith("video/")) category = "Media";
            else if (isAttachment && IsDocType(ctype)) category = "Documents";
            else if (isAttachment) category = "Other";
            if (category == null) return;

            Dictionary<string, string> unused;
            string cte = ParseParams(Get(headers, "content-transfer-encoding"), out unused).ToLowerInvariant();

            GybAttachment a = new GybAttachment();
            a.Category = category;
            a.FileName = fileName;
            a.ContentType = ctype;
            a.Data = DecodeBody(s, bodyStart, end, cte);
            result.Add(a);
        }

        static bool IsDocType(string t)
        {
            return t == "application/pdf" || t == "application/msword" || t == "application/rtf" ||
                   t == "text/rtf" || t == "text/csv" || t.StartsWith("application/vnd.ms-excel") ||
                   t.StartsWith("application/vnd.ms-powerpoint") || t.StartsWith("application/vnd.ms-word") ||
                   t.StartsWith("application/vnd.openxmlformats-officedocument.") ||
                   t.StartsWith("application/vnd.oasis.opendocument.");
        }

        public static string ExtensionFor(string contentType)
        {
            switch (contentType)
            {
                case "image/jpeg": case "image/jpg": case "image/pjpeg": return ".jpg";
                case "image/png": return ".png";
                case "image/gif": return ".gif";
                case "image/bmp": return ".bmp";
                case "image/tiff": return ".tif";
                case "image/webp": return ".webp";
                case "image/heic": return ".heic";
                case "image/heif": return ".heif";
                case "image/svg+xml": return ".svg";
                case "video/mp4": return ".mp4";
                case "video/quicktime": return ".mov";
                case "video/x-msvideo": return ".avi";
                case "video/webm": return ".webm";
                case "video/3gpp": return ".3gp";
                case "application/pdf": return ".pdf";
                default: return ".bin";
            }
        }

        static string Get(Dictionary<string, string> h, string name)
        {
            string v;
            return h.TryGetValue(name, out v) ? v : "";
        }

        static Dictionary<string, string> ParseHeaders(string s, int start, int end, out int bodyStart)
        {
            Dictionary<string, string> h = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            string lastName = null;
            int pos = start;
            bodyStart = end;
            while (pos < end)
            {
                int nl = s.IndexOf('\n', pos, end - pos);
                int lineEnd = nl < 0 ? end : nl;
                string line = s.Substring(pos, lineEnd - pos).TrimEnd('\r');
                if (line.Length == 0) { bodyStart = nl < 0 ? end : nl + 1; return h; }
                if ((line[0] == ' ' || line[0] == '\t') && lastName != null)
                {
                    h[lastName] = h[lastName] + " " + line.Trim();
                }
                else
                {
                    int colon = line.IndexOf(':');
                    if (colon > 0)
                    {
                        string name = line.Substring(0, colon).Trim();
                        if (!h.ContainsKey(name)) { h[name] = line.Substring(colon + 1).Trim(); lastName = name; }
                        else lastName = null;   // keep the first copy of a repeated header
                    }
                }
                if (nl < 0) break;
                pos = nl + 1;
            }
            return h;
        }

        static List<int[]> SplitMultipart(string s, int start, int end, string boundary)
        {
            List<int[]> parts = new List<int[]>();
            string delim = "--" + boundary;
            int partStart = -1;
            int pos = start;
            while (pos < end)
            {
                int idx = s.IndexOf(delim, pos, end - pos, StringComparison.Ordinal);
                if (idx < 0) break;
                if (idx != start && s[idx - 1] != '\n') { pos = idx + delim.Length; continue; }
                if (partStart >= 0)
                {
                    int partEnd = idx;
                    if (partEnd > partStart && s[partEnd - 1] == '\n') partEnd--;
                    if (partEnd > partStart && s[partEnd - 1] == '\r') partEnd--;
                    parts.Add(new int[] { partStart, partEnd });
                }
                int after = idx + delim.Length;
                if (after + 1 < end && s[after] == '-' && s[after + 1] == '-') return parts;   // closing delimiter
                int nl = s.IndexOf('\n', after, end - after);
                if (nl < 0) return parts;
                partStart = nl + 1;
                pos = partStart;
            }
            if (partStart >= 0 && partStart < end) parts.Add(new int[] { partStart, end });   // no closing delimiter
            return parts;
        }

        // Returns the main value (e.g. "image/png" or "attachment") and the parameters,
        // including RFC 2231 forms such as filename*=utf-8''... and filename*0*=...
        static string ParseParams(string value, out Dictionary<string, string> result)
        {
            result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(value)) return "";
            int semi = value.IndexOf(';');
            string main = (semi < 0 ? value : value.Substring(0, semi)).Trim();
            if (semi < 0) return main;

            List<string[]> raw = new List<string[]>();   // name, value
            int i = semi + 1;
            int n = value.Length;
            while (i < n)
            {
                while (i < n && (value[i] == ' ' || value[i] == '\t' || value[i] == ';')) i++;
                int eq = value.IndexOf('=', i);
                if (eq < 0) break;
                string name = value.Substring(i, eq - i).Trim();
                i = eq + 1;
                while (i < n && (value[i] == ' ' || value[i] == '\t')) i++;
                StringBuilder sb = new StringBuilder();
                if (i < n && value[i] == '"')
                {
                    i++;
                    while (i < n && value[i] != '"')
                    {
                        if (value[i] == '\\' && i + 1 < n) i++;
                        sb.Append(value[i]);
                        i++;
                    }
                    i++;   // closing quote
                    while (i < n && value[i] != ';') i++;
                }
                else
                {
                    while (i < n && value[i] != ';') { sb.Append(value[i]); i++; }
                }
                if (name.Length > 0) raw.Add(new string[] { name, sb.ToString().Trim() });
            }

            Dictionary<string, SortedDictionary<int, string[]>> pieces = new Dictionary<string, SortedDictionary<int, string[]>>(StringComparer.OrdinalIgnoreCase);
            Regex piece = new Regex(@"^(.+?)\*(\d+)(\*?)$");
            foreach (string[] p in raw)
            {
                Match m = piece.Match(p[0]);
                if (m.Success)
                {
                    string baseName = m.Groups[1].Value;
                    if (!pieces.ContainsKey(baseName)) pieces[baseName] = new SortedDictionary<int, string[]>();
                    pieces[baseName][int.Parse(m.Groups[2].Value)] = new string[] { p[1], m.Groups[3].Value };
                }
                else if (p[0].EndsWith("*"))
                {
                    result[p[0].TrimEnd('*')] = Decode2231(new List<string[]> { new string[] { p[1], "*" } });
                }
                else if (!result.ContainsKey(p[0]))
                {
                    result[p[0]] = FixRaw8Bit(p[1]);
                }
            }
            foreach (KeyValuePair<string, SortedDictionary<int, string[]>> kv in pieces)
                result[kv.Key] = Decode2231(new List<string[]>(kv.Value.Values));
            return main;
        }

        static string Decode2231(List<string[]> segments)
        {
            string charset = "utf-8";
            List<byte> bytes = new List<byte>();
            for (int k = 0; k < segments.Count; k++)
            {
                string v = segments[k][0];
                bool encoded = segments[k][1] == "*";
                if (k == 0 && encoded)
                {
                    int q1 = v.IndexOf('\'');
                    int q2 = q1 >= 0 ? v.IndexOf('\'', q1 + 1) : -1;
                    if (q1 >= 0 && q2 >= 0)
                    {
                        if (q1 > 0) charset = v.Substring(0, q1);
                        v = v.Substring(q2 + 1);
                    }
                }
                for (int j = 0; j < v.Length; j++)
                {
                    if (encoded && v[j] == '%' && j + 2 < v.Length && IsHex(v[j + 1]) && IsHex(v[j + 2]))
                    {
                        bytes.Add(Convert.ToByte(v.Substring(j + 1, 2), 16));
                        j += 2;
                    }
                    else bytes.Add((byte)(v[j] & 0xFF));
                }
            }
            return GetEncodingOrUtf8(charset).GetString(bytes.ToArray());
        }

        // Header text was read 1 byte per char; raw UTF-8 names (common) are repaired here.
        static string FixRaw8Bit(string v)
        {
            bool high = false;
            foreach (char c in v) { if (c > 127) { high = true; break; } }
            if (!high) return v;
            try
            {
                return new UTF8Encoding(false, true).GetString(Latin1.GetBytes(v));
            }
            catch { return v; }
        }

        static readonly Regex EncodedWord = new Regex(@"=\?([^?]+)\?([BbQq])\?([^?]*)\?=");
        static readonly Regex BetweenWords = new Regex(@"\?=\s+=\?");

        public static string DecodeWords(string v)
        {
            if (v.IndexOf("=?", StringComparison.Ordinal) < 0) return v;
            v = BetweenWords.Replace(v, "?==?");
            return EncodedWord.Replace(v, delegate (Match m)
            {
                try
                {
                    string charset = m.Groups[1].Value;
                    int star = charset.IndexOf('*');
                    if (star >= 0) charset = charset.Substring(0, star);
                    Encoding enc = GetEncodingOrUtf8(charset);
                    string payload = m.Groups[3].Value;
                    byte[] data;
                    if (m.Groups[2].Value.ToUpperInvariant() == "B")
                    {
                        data = DecodeBase64(payload, 0, payload.Length);
                    }
                    else
                    {
                        List<byte> b = new List<byte>();
                        for (int j = 0; j < payload.Length; j++)
                        {
                            char c = payload[j];
                            if (c == '_') b.Add(32);
                            else if (c == '=' && j + 2 < payload.Length && IsHex(payload[j + 1]) && IsHex(payload[j + 2]))
                            {
                                b.Add(Convert.ToByte(payload.Substring(j + 1, 2), 16));
                                j += 2;
                            }
                            else b.Add((byte)(c & 0xFF));
                        }
                        data = b.ToArray();
                    }
                    return enc.GetString(data);
                }
                catch { return m.Value; }
            });
        }

        static Encoding GetEncodingOrUtf8(string name)
        {
            try { return Encoding.GetEncoding(name.Trim().Trim('"')); }
            catch { return Encoding.UTF8; }
        }

        static bool IsHex(char c)
        {
            return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        }

        static byte[] DecodeBody(string s, int start, int end, string cte)
        {
            if (cte == "base64") return DecodeBase64(s, start, end);
            if (cte == "quoted-printable") return DecodeQuotedPrintable(s, start, end);
            return Latin1.GetBytes(s.Substring(start, end - start));
        }

        static byte[] DecodeBase64(string s, int start, int end)
        {
            char[] buf = new char[end - start];
            int len = 0;
            for (int j = start; j < end; j++)
            {
                char c = s[j];
                if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/')
                    buf[len++] = c;
                else if (c == '=') break;   // padding ends the data
            }
            if (len % 4 == 1) len--;        // a lone leftover char can't be decoded
            int pad = (4 - len % 4) % 4;
            char[] full = new char[len + pad];
            Array.Copy(buf, full, len);
            for (int j = 0; j < pad; j++) full[len + j] = '=';
            return Convert.FromBase64CharArray(full, 0, full.Length);
        }

        static byte[] DecodeQuotedPrintable(string s, int start, int end)
        {
            List<byte> b = new List<byte>(end - start);
            for (int j = start; j < end; j++)
            {
                char c = s[j];
                if (c == '=')
                {
                    if (j + 1 < end && s[j + 1] == '\n') { j += 1; continue; }
                    if (j + 2 < end && s[j + 1] == '\r' && s[j + 2] == '\n') { j += 2; continue; }
                    if (j + 2 < end && IsHex(s[j + 1]) && IsHex(s[j + 2]))
                    {
                        b.Add(Convert.ToByte(s.Substring(j + 1, 2), 16));
                        j += 2;
                        continue;
                    }
                }
                b.Add((byte)(c & 0xFF));
            }
            return b.ToArray();
        }
    }
}

'@

function Initialize-GybMime {
    if ('EdgeTools.GybMime' -as [type]) { return }
    Add-Type -TypeDefinition $GybMimeSource -ErrorAction Stop
}

# Letters that don't split into a plain letter + accent, spelled out instead. Written as
# character codes so the script stays plain ASCII (Windows PowerShell can misread other
# characters in a downloaded script).
$script:LetterSwaps = @{
    [char]0x00DF = 'ss'; [char]0x00E6 = 'ae'; [char]0x00C6 = 'AE'; [char]0x0153 = 'oe'; [char]0x0152 = 'OE'
    [char]0x00F8 = 'o';  [char]0x00D8 = 'O';  [char]0x0142 = 'l';  [char]0x0141 = 'L';  [char]0x0111 = 'd'
    [char]0x0110 = 'D';  [char]0x00F0 = 'd';  [char]0x00D0 = 'D';  [char]0x00FE = 'th'; [char]0x00DE = 'Th'
    [char]0x0131 = 'i'
}

function ConvertTo-SafeFileName {
    # Accented letters become their plain versions (e with accent -> e), then the same rule as
    # extract-gyb-media.sh applies (letters, digits, . _ - only), plus a length cap so long
    # names don't push Windows past its path limit.
    param([string]$Name)
    $Name = ($Name -split '[\\/]')[-1]
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $Name.ToCharArray()) {
        if ($script:LetterSwaps.ContainsKey($c)) { [void]$sb.Append($script:LetterSwaps[$c]) } else { [void]$sb.Append($c) }
    }
    $sb2 = New-Object System.Text.StringBuilder
    foreach ($c in $sb.ToString().Normalize([Text.NormalizationForm]::FormD).ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb2.Append($c) }
    }
    $Name = $sb2.ToString().Normalize([Text.NormalizationForm]::FormC)
    $Name = ($Name -replace '[^A-Za-z0-9._-]+', '_').Trim('_')
    # Nothing usable left before the extension (e.g. a name entirely in Chinese): use
    # "attachment" so the file isn't left as just ".pdf".
    if (-not $Name -or $Name.StartsWith('.')) { $Name = 'attachment' + $Name }
    $Name = $Name.ToLowerInvariant()
    if ($Name.Length -gt 120) {
        $dot = $Name.LastIndexOf('.')
        $ext = if ($dot -gt 0 -and ($Name.Length - $dot) -le 10) { $Name.Substring($dot) } else { '' }
        $Name = $Name.Substring(0, 120 - $ext.Length) + $ext
    }
    return $Name
}

function Invoke-AttachmentExtract {
    # Pulls the chosen categories of attachments out of one backup into
    # <backup>\extracted\media|documents|other. Returns counts for the summary.
    param([object]$Backup, [string[]]$Categories, [int]$MinMediaSize)

    $outRoot = Join-Path $Backup.Folder 'extracted'
    $folderFor = @{ Media = 'media'; Documents = 'documents'; Other = 'other' }
    $sep = [IO.Path]::DirectorySeparatorChar
    $skipPrefix = $outRoot + $sep
    $md5 = [System.Security.Cryptography.MD5]::Create()

    Write-Host '  Finding emails...' -NoNewline
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($f in [IO.Directory]::EnumerateFiles($Backup.Folder, '*.eml', [IO.SearchOption]::AllDirectories)) {
        if (-not $f.StartsWith($skipPrefix, [StringComparison]::OrdinalIgnoreCase)) { $files.Add($f) }
    }
    $total = $files.Count
    Write-Host ("`r  {0:N0} emails to scan" -f $total).PadRight(40)

    # What's already extracted, keyed by the hash in each name - it's unique per attachment and
    # never changes, so files saved under an older date or name format still count as done.
    $done = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($sub in $folderFor.Values) {
        $d = Join-Path $outRoot $sub
        if (-not (Test-Path -LiteralPath $d)) { continue }
        foreach ($f in [IO.Directory]::EnumerateFiles($d)) {
            $n = [IO.Path]::GetFileName($f)
            if ($n -match '^[^_]+_([0-9a-f]{10})_') { [void]$done.Add("$sub|$($matches[1])") }
        }
    }

    $stats = @{ Media = 0; Documents = 0; Other = 0; Existing = 0; Small = 0; Errors = 0 }
    $scanned = 0
    $baseLen = $Backup.Folder.TrimEnd('\', '/').Length + 1
    foreach ($file in $files) {
        $scanned++
        if ($scanned % 250 -eq 0) {
            $saved = $stats.Media + $stats.Documents + $stats.Other
            Write-Host ("`r  scanned {0:N0} of {1:N0} emails - {2:N0} saved" -f $scanned, $total, $saved).PadRight(70) -NoNewline
        }
        $rel = $file.Substring($baseLen)
        $parts = $rel -split '[\\/]'
        $prefix = 'unknown-date'
        if ($parts.Count -ge 4 -and $parts[0] -match '^\d{4}$') {
            $prefix = '{0}-{1}{2}' -f $parts[0], $parts[1].PadLeft(2, '0'), $parts[2].PadLeft(2, '0')
        }

        try { $found = [EdgeTools.GybMime]::Extract([IO.File]::ReadAllBytes($file)) }
        catch { $stats.Errors++; continue }

        # The index counts every attachment in the email, whatever was chosen, so a file
        # keeps the same name whether it was extracted under Media, Documents or All.
        $idx = 0
        foreach ($a in $found) {
            $idx++
            if ($Categories -notcontains $a.Category) { continue }
            if ($a.Category -eq 'Media' -and $a.Data.Length -lt $MinMediaSize) { $stats.Small++; continue }
            $name = if ($a.FileName) { $a.FileName } else { "attachment$idx" + [EdgeTools.GybMime]::ExtensionFor($a.ContentType) }
            $hash = ([BitConverter]::ToString($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes("$($rel)::$($idx)::$($name)"))) -replace '-', '').ToLowerInvariant().Substring(0, 10)
            $sub = $folderFor[$a.Category]
            $dir = Join-Path $outRoot $sub
            $key = "$sub|$hash"
            if ($done.Contains($key)) { $stats.Existing++; continue }
            $out = Join-Path $dir ("{0}_{1}_{2}" -f $prefix, $hash, (ConvertTo-SafeFileName $name))
            try {
                if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                [IO.File]::WriteAllBytes($out, $a.Data)
                [void]$done.Add($key)
                $stats[$a.Category]++
            } catch {
                $stats.Errors++
                if ($stats.Errors -le 5) { Write-Host ''; Write-Status "Couldn't write $out - $($_.Exception.Message)" Error }
            }
        }
    }
    $saved = $stats.Media + $stats.Documents + $stats.Other
    Write-Host ("`r  scanned {0:N0} of {1:N0} emails - {2:N0} saved" -f $scanned, $total, $saved).PadRight(70)
    return $stats
}

function Invoke-ExtractFlow {
    $chosen = @(Select-BackupsToRestore -Purpose 'extract from')
    if ($chosen.Count -eq 0) { Write-Status 'Nothing selected - nothing extracted' Warn; return }

    $type = $ExtractType
    if ($type -and $type -notmatch '^(media|documents|all)$') { throw "-ExtractType must be Media, Documents or All (got '$type')" }
    if (-not $type) {
        Write-Host ''
        Write-Status 'What should be extracted?' Info
        Write-Host '    1) Media - photos and videos'
        Write-Host '    2) Documents - PDF, Word, Excel, PowerPoint, OpenDocument, RTF, TXT, CSV'
        Write-Host '    3) All attachments - the above plus archives and everything else'
        while (-not $type) {
            switch ((Read-Host 'Choose [1]').Trim()) {
                ''  { $type = 'Media' }
                '1' { $type = 'Media' }
                '2' { $type = 'Documents' }
                '3' { $type = 'All' }
                default { Write-Status 'Enter 1, 2 or 3' Warn }
            }
        }
    }
    $categories = switch -Regex ($type) {
        '^media$'     { @('Media') }
        '^documents$' { @('Documents') }
        default       { @('Media', 'Documents', 'Other') }
    }

    try { Initialize-GybMime }
    catch { Write-Status "Couldn't build the email reader: $($_.Exception.Message)" Error; $script:GybExitCode = 1; return }

    $results = @()
    $i = 0
    foreach ($b in $chosen) {
        $i++
        Write-Host ''
        Write-Status "[$i/$($chosen.Count)] Extracting from $($b.Mailbox)" Info
        $start = Get-Date
        $st = Invoke-AttachmentExtract -Backup $b -Categories $categories -MinMediaSize $MinMediaSize
        $elapsed = (Get-Date) - $start
        $saved = $st.Media + $st.Documents + $st.Other
        $parts = @()
        if ($categories -contains 'Media')     { $parts += "$($st.Media) media" }
        if ($categories -contains 'Documents') { $parts += "$($st.Documents) documents" }
        if ($categories -contains 'Other')     { $parts += "$($st.Other) other" }
        Write-Status ("Saved {0} in {1}m {2}s" -f ($parts -join ', '), [int]$elapsed.TotalMinutes, $elapsed.Seconds) Success
        if ($st.Existing) { Write-Status "$($st.Existing) already extracted earlier - skipped" Info }
        if ($st.Small)    { Write-Status "$($st.Small) images/videos under $([math]::Round($MinMediaSize / 1KB)) KB skipped (logos, tracking pixels)" Info }
        if ($st.Errors)   { Write-Status "$($st.Errors) emails or files couldn't be read or written" Warn; $script:GybExitCode = 1 }
        if ($saved -or $st.Existing) { Write-Status "Files are in $(Join-Path $b.Folder 'extracted')" Info }
        $results += [PSCustomObject]@{ Item = $b.Mailbox; Status = $(if ($st.Errors) { 'PARTIAL' } else { 'OK' }); Elapsed = $elapsed.ToString('hh\:mm\:ss') }
    }
    if ($results.Count -gt 1) { Write-RunSummary -Results $results -ItemHeader 'Backup' }
}


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

function Initialize-GYB {
    # Finds, installs or updates GYB and returns the path to gyb.exe. Shared by both modes.
    $gybExe = Get-GYBExecutable -InstallDir $InstallDir
    if ($gybExe) {
        Set-GYBNoUpdateCheck -GybExe $gybExe
        $installedVersion = Get-GYBVersion -GybExe $gybExe
        $shownVersion = if ($installedVersion) { "$installedVersion" } else { '(version unknown)' }
        Write-Status "GYB $shownVersion installed ($(Split-Path $gybExe -Parent))" Success

        if (-not $SkipUpdateCheck) {
            try {
                $latestRelease = Get-LatestGYBRelease
                $latestVersion = $null
                try { $latestVersion = [version]($latestRelease.tag_name.TrimStart('v')) } catch {}

                if ($installedVersion -and $latestVersion -and $latestVersion -gt $installedVersion) {
                    Write-Status "GYB $latestVersion is available" Warn
                    $doUpdate = Read-Host '  Update now? (y/n)'
                    if ($doUpdate -eq 'y') {
                        $gybExe = Install-GYB -InstallDir $InstallDir -Release $latestRelease -TempDir $TempDir
                        Set-GYBNoUpdateCheck -GybExe $gybExe
                        Write-Status "GYB updated to $(Get-GYBVersion -GybExe $gybExe)" Success
                    }
                } elseif ($latestVersion) {
                    Write-Status 'GYB is up to date' Success
                }
            } catch {
                Write-Status "Couldn't reach GitHub to check for GYB updates - keeping the installed version" Warn
            }
        }
    } else {
        $gybExe = Install-GYB -InstallDir $InstallDir -TempDir $TempDir
        Set-GYBNoUpdateCheck -GybExe $gybExe
    }
    return $gybExe
}

function Resolve-RunMode {
    # -Mode wins; any backup-only parameter means Backup (keeps existing scheduled tasks and
    # shortcuts working unchanged); otherwise ask.
    if ($Mode) {
        switch -Regex ($Mode) {
            '^backup$'                 { return 'Backup' }
            '^(gmailbackup|gmail)$'    { return 'GmailBackup' }
            '^restore$'                { return 'Restore' }
            '^extract$'                { return 'Extract' }
        }
        throw "-Mode must be Backup, GmailBackup, Restore or Extract (got '$Mode')"
    }
    if ($BoundParamNames -contains 'ExtractType') { return 'Extract' }
    $backupOnly = @('Mailboxes', 'MailboxListPath', 'PullFromDirectory', 'Domain', 'SkipBackup', 'Reauthorize', 'DirectoryAdmin', 'TestMailbox')
    if (@($BoundParamNames | Where-Object { $backupOnly -contains $_ }).Count -gt 0) { return 'Backup' }

    Write-Host ''
    Write-Status 'What do you want to do?' Info
    Write-Host '    1) Back up Workspace mailboxes'
    Write-Host '    2) Back up personal Gmail accounts'
    Write-Host '    3) Restore backups into Gmail or Workspace accounts'
    Write-Host '    4) Extract attachments from backups'
    while ($true) {
        $choice = (Read-Host 'Choose [1]').Trim()
        if (-not $choice -or $choice -eq '1') { return 'Backup' }
        if ($choice -eq '2') { return 'GmailBackup' }
        if ($choice -eq '3') { return 'Restore' }
        if ($choice -eq '4') { return 'Extract' }
        Write-Status 'Enter 1, 2, 3 or 4' Warn
    }
}

function Invoke-GmailBackupFlow {
    # Backs up personal Gmail accounts through their saved browser sign-ins.
    param([string]$GybExe)

    $personalDir = Get-PersonalDir
    New-Item -ItemType Directory -Path $personalDir -Force | Out-Null
    $accounts = @(Get-PersonalAccounts -PersonalDir $personalDir)

    # 1. Which accounts: numbers from the signed-in list and/or typed addresses
    Write-Host ''
    if ($accounts.Count -gt 0) {
        Write-Status 'Gmail accounts already signed in:' Info
        for ($i = 0; $i -lt $accounts.Count; $i++) { Write-Host ('  {0,3}) {1}' -f ($i + 1), $accounts[$i]) }
        $prompt = 'Which accounts? (numbers like 1,3 and/or addresses, comma separated)'
    } else {
        $prompt = 'Gmail addresses to back up (comma separated)'
    }
    $targets = @()
    while ($targets.Count -eq 0) {
        $in = (Read-Host $prompt).Trim()
        if (-not $in) { Write-Status 'Nothing selected - no backups run' Warn; return }
        foreach ($part in $in -split ',') {
            $part = $part.Trim()
            if (-not $part) { continue }
            if ($part -match '^[^@\s]+@[^@\s]+\.[^@\s]+$') { $targets += $part.ToLowerInvariant() }
            elseif ($part -match '\d') { $targets += @(ConvertFrom-SelectionText -Text $part -Max $accounts.Count | ForEach-Object { $accounts[$_ - 1] }) }
            else { Write-Status "'$part' isn't a number from the list or an email address - skipped" Warn }
        }
        $targets = @($targets | Select-Object -Unique)
    }

    # 2. Sign-ins with backup permission, all up front
    Write-Host ''
    Write-Status 'Checking Gmail sign-ins' Info
    $access = Confirm-PersonalAccess -GybExe $GybExe -PersonalDir $personalDir -Emails $targets -Need 'Backup'
    if ($access.Failed.Count -gt 0) {
        Write-Status "Skipping $($access.Failed -join ', ') - sign-in didn't complete. Re-run to try again." Warn
        $script:GybExitCode = 1
        $targets = @($targets | Where-Object { $access.Failed -notcontains $_ })
        if ($targets.Count -eq 0) { return }
    }

    # 3. Where to save, then back up
    $destination = $BackupRoot
    if (-not $BackupRootWasPassed) {
        Write-Host ''
        $customRoot = Read-Host "Where should backups be saved? [$destination]"
        if (-not [string]::IsNullOrWhiteSpace($customRoot)) { $destination = $customRoot.Trim('"') }
    }
    Write-Status "Backups will be saved under: $destination" Info
    Invoke-GYBBackups -GybExe $GybExe -MailboxList $targets -BackupRoot $destination -ConfigFolder $personalDir -Personal
}

function Invoke-BackupFlow {
    param([string]$GybExe)

    # Phase 2: which Workspace domain, and its service account key
    $gybFolder = Split-Path $GybExe -Parent
    $domainsRoot = Join-Path $InstallDir 'gyb-domains'
    Move-LegacyGYBKey -GybFolder $gybFolder -DomainsRoot $domainsRoot

    $domainProfile = Select-DomainProfile -DomainsRoot $domainsRoot -Domain $Domain
    $configFolder = $domainProfile.Dir
    Write-Status "Domain: $($domainProfile.Name)" Success
    $saJson = Get-DomainKeyReady -DomainProfile $domainProfile -DomainsRoot $domainsRoot -Force:$Reauthorize

    if ($SkipBackup) {
        # No mailbox list needed for a setup-only run - test whatever address is given/typed.
        $setupTest = $TestMailbox
        if (-not $setupTest) {
            $setupTest = Read-Host "`nEnter one mailbox address to test the connection with"
        }
        $testResult = Test-GYBAuth -GybExe $GybExe -TestEmail $setupTest -ConfigFolder $configFolder
        if ($testResult -ne 0) {
            Write-Status "Test failed (exit code $testResult)." Error
            Write-Host '  Common causes: Client ID/scope mismatch, Gmail API not enabled yet, or delegation still propagating (wait 5-10 min).'
            $script:GybExitCode = 1; return
        }
        Set-DomainKeyStatus -Dir $configFolder -ClientEmail $saJson.client_email
        Write-Status "Service account confirmed working (tested against $setupTest)" Success
        Write-Status '-SkipBackup set - setup complete, no backups run' Info
        return
    }

    # Phase 3: gather mailboxes (may pull from -MailboxListPath, the Workspace directory, or typing).
    # A directory pull that fails because the key isn't authorized offers a key swap and retries.
    while ($true) {
        try {
            $mailboxList = @(Get-MailboxList -Mailboxes $Mailboxes -MailboxListPath $MailboxListPath `
                -PullFromDirectory:$PullFromDirectory -DirectoryAdmin $DirectoryAdmin `
                -ClientEmail $saJson.client_email -PrivateKeyPem $saJson.private_key -KeyFolder $configFolder -DomainName $domainProfile.Name)
            break
        } catch {
            if ("$($_.Exception.Message)" -notlike 'KEYMISMATCH:*') { throw }
            $swap = (Read-Host '  Choose a different key for this domain and try again? [Y/n]').Trim()
            if ($swap -match '^[nN]') { $script:GybExitCode = 1; return }
            $saJson = Set-DomainKey -DomainProfile $domainProfile -DomainsRoot $domainsRoot
            # Retry the same directory pull with the same admin, without asking again.
            $PullFromDirectory = $true
            $DirectoryAdmin = $script:LastDirectoryAdmin
        }
    }
    if ($script:DirectoryPullWorked) { Set-DomainKeyStatus -Dir $configFolder -ClientEmail $saJson.client_email }

    if ($mailboxList.Count -eq 0) {
        Write-Status 'No mailboxes selected - nothing to do' Warn
        return
    }

    # Confirm where backups get saved now that we know what's being backed up (skipped if
    # -BackupRoot was passed explicitly, so scheduled/automated runs stay non-interactive).
    $destination = $BackupRoot
    if (-not $BackupRootWasPassed) {
        Write-Host ''
        $customRoot = Read-Host "Where should backups be saved? [$destination]"
        if (-not [string]::IsNullOrWhiteSpace($customRoot)) { $destination = $customRoot.Trim('"') }
    }
    Write-Status "Backups will be saved under: $destination" Info

    # Phase 4: pre-flight auth check - reuses a mailbox from the list above instead of asking again
    $effectiveTest = if ($TestMailbox) { $TestMailbox } else { $mailboxList[0] }
    $attempt = 0
    do {
        $attempt++
        $testResult = Test-GYBAuth -GybExe $GybExe -TestEmail $effectiveTest -ConfigFolder $configFolder
        if ($testResult -ne 0 -and $attempt -eq 1) {
            Write-Status "Test failed (exit code $testResult)." Error
            Write-Host '  Common causes: Client ID/scope mismatch, Gmail API not enabled yet, or delegation still propagating (wait 5-10 min).'
            $retry = (Read-Host '  (R)etry, choose a different (K)ey, or (Q)uit? [R]').Trim()
            if ($retry -match '^[qQnN]') { $script:GybExitCode = 1; return }
            if ($retry -match '^[kK]') { $saJson = Set-DomainKey -DomainProfile $domainProfile -DomainsRoot $domainsRoot }
        }
    } while ($testResult -ne 0 -and $attempt -eq 1)

    if ($testResult -ne 0) {
        Write-Status "Still failing after retry (exit code $testResult) - fix the setup above and re-run." Error
        $script:GybExitCode = 1; return
    }
    Set-DomainKeyStatus -Dir $configFolder -ClientEmail $saJson.client_email
    Write-Status "Service account confirmed working (tested against $effectiveTest)" Success

    # Phase 5: run backups
    Invoke-GYBBackups -GybExe $GybExe -MailboxList $mailboxList -BackupRoot $destination -ConfigFolder $configFolder
}

function Invoke-GYBBackupMain {
    # The whole run lives in a function so its working variables stay local (nothing left
    # behind in the caller's session under "irm | iex"), and so every early stop is a plain
    # "return" instead of "exit". The result code goes in $script:GybExitCode.

    if ($PSVersionTable.PSVersion.Major -lt 5) {
        Write-Status "PowerShell 5.1 or newer is required (this is $($PSVersionTable.PSVersion))" Error
        $script:GybExitCode = 1; return
    }

    New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction SilentlyContinue | Out-Null
    $sessionLog = Join-Path $LogDir "gyb-session-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
    $transcriptStarted = $false
    try {
        Start-Transcript -Path $sessionLog -Append -ErrorAction Stop | Out-Null
        $transcriptStarted = $true
    } catch {
        Write-Status "Could not start session log: $($_.Exception.Message)" Warn
    }

    Write-Host "gyb-toolkit.ps1 v$ScriptVersion" -ForegroundColor DarkGray
    Write-Host ''
    if ($transcriptStarted) { Write-Status "Session log: $sessionLog" Info }
    Set-KeepAwake $true

    try {
        $gybExe = Initialize-GYB
        $runMode = Resolve-RunMode
        if ($runMode -eq 'Restore') {
            Invoke-RestoreFlow -GybExe $gybExe
        } elseif ($runMode -eq 'Extract') {
            Invoke-ExtractFlow
        } elseif ($runMode -eq 'GmailBackup') {
            Invoke-GmailBackupFlow -GybExe $gybExe
        } else {
            Invoke-BackupFlow -GybExe $gybExe
        }
    }
    catch {
        Write-Status "Fatal error: $($_.Exception.Message)" Error
        $script:GybExitCode = 1
    }
    finally {
        # Sleep stays blocked on purpose: Windows drops the block when this window closes.
        if ($transcriptStarted) { try { Stop-Transcript | Out-Null } catch {} }
    }
}

if ($Help) {
    Show-Usage
} else {
    Invoke-GYBBackupMain
}

# Only a saved .ps1 hands back a real exit code; remote runs just set $LASTEXITCODE so the
# console stays open.
if ($RunningAsFile) {
    exit $script:GybExitCode
} else {
    $global:LASTEXITCODE = $script:GybExitCode
}
