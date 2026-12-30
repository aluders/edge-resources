# ==============================================================
# trigger.ps1 - Hotkey-started key and mouse sender
# Edge Integrated - Edge Tools
#
# Usage:
#   irm trigger.vcc.net | iex
#
# Notes:
#   Waits for a global hotkey, then sends a configurable key
#   sequence to the foreground window at a fixed interval until
#   toggled off.
#
#   Hotkeys (see CONFIG; taken from other apps while running):
#
#     $ToggleHotkey   Start / pause sending
#     $QuitHotkey     Quit
#
#   Keys go to whatever window has focus when each send fires.
#   Mouse hold clicks wherever the cursor is.
#
#   Run non-elevated as usual. Windows blocks input from a
#   non-elevated process into an elevated window (UIPI) - run
#   elevated only if the target app is elevated.
#
#   Key names: A-Z, 0-9, F1-F24, SPACE, ENTER, TAB, ESC, UP, DOWN,
#   LEFT, RIGHT, HOME, END, PGUP, PGDN, INS, DEL, BACKSPACE,
#   CAPSLOCK. Combine with + and CTRL/ALT/SHIFT/WIN (e.g.
#   CTRL+SHIFT+S).
#
#   Local / scheduled task (save this file locally first):
#
#     Trigger:  At log on (your account)
#     Security: "Run only when user is logged on" - required, a
#               background session can't see the desktop, hotkeys,
#               or send input
#     Action (no window - recommended on Windows 11):
#       Program:   conhost.exe
#       Arguments: --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\path\trigger.ps1"
#     Action (classic - Windows Terminal as default terminal only
#     minimizes, brief flash otherwise):
#       Program:   powershell.exe
#       Arguments: -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\path\trigger.ps1"
#
#   Hidden window means no status output. Set $QuitHotkey = '' /
#   $ToggleHotkey = '' as needed; with no quit key, stop it in
#   Task Manager or with Stop-ScheduledTask.
#
#   $PreventSleep blocks sleep for as long as the task runs,
#   unless $PreventSleepActiveOnly = $true (then only while
#   started, not idle/paused).
#
# Changelog:
#   2.2 - House style: standard header, DarkCyan bars with a Cyan
#         title. No change to what it does
#   2.1 - $AimMode: 'Move' sends relative mouse movement for games
#         that ignore cursor position
#   2.0 - Randomizer: interval, release gap and optional aim
#         jitter around a start/resume anchor; start delay now
#         $StartDelayMs (default 500 ms), 1 second minimum
#         removed; $PreventSleepActiveOnly to block sleep only
#         while started; $PauseOnMouseRelease pauses when the held
#         button is released by a physical click
#   1.9 - Event log (start/pause/resume/stop) with one live status
#         line instead of a line per cycle
#   1.8 - Blank $ToggleHotkey (auto-start, no pause) or
#         $QuitHotkey (no quit key) allowed
#   1.7 - Fix sleep prevention on PowerShell 5.1 (0x8... flags
#         read as negative Int32)
#   1.6 - Prevents sleep and display off from launch until quit
#         ($PreventSleep)
#   1.5 - Keyboard send now optional ($SendKeys, default off);
#         interval default 2 minutes
#   1.4 - Built-in key name table (fixes 'Unknown key' under irm |
#         iex)
#   1.3 - Defaults: SPACE sequence, mouse hold on, F9/F10 hotkeys
#   1.2 - Optional left mouse hold ($HoldLeftMouse), released each
#         interval while keys send
#   1.1 - Configurable start delay ($StartDelaySeconds), minimum 1
#         second
#   1.0 - Initial release
# ==============================================================

# ---- CONFIG --------------------------------------------------
$ScriptVersion          = '2.2'
$SendKeys               = $true           # Send $Sequence each interval
$Sequence               = @('SPACE')      # Keys/chords sent each interval, in order (e.g. @('CTRL+S'), @('SPACE','W'))
$IntervalSeconds        = 120             # Time between cycles (decimals OK, e.g. 2.5)
$KeyDelayMs             = 50              # Pause between items in $Sequence
$StartDelayMs           = 500             # Wait after pressing start before the first cycle
$HoldLeftMouse          = $true           # Hold left mouse; release it each interval while keys send
$PauseOnMouseRelease    = $true           # Pause if the held button gets released (e.g. a physical click)
$MouseReleaseMs         = 250             # Time the button stays up each interval (base value when randomized)
$Randomize              = $true           # Vary interval, release gap and (optionally) aim each cycle
$IntervalJitterPct      = 10              # Interval varies +/- up to this percent, weighted toward center
$ReleaseJitterMs        = 100             # Release gap varies +/- up to this (never under 50 ms)
$RandomizeAim           = $true           # Nudge cursor around the anchor each cycle (needs $Randomize + mouse)
$AimJitterPx            = 10              # Max offset from anchor per axis; anchor = cursor at start/resume
$AimMode                = 'Move'          # 'Position' = place cursor near anchor (desktop apps); 'Move' = relative movement (games)
$PreventSleep           = $true           # Keep system and display awake (see next setting for when)
$PreventSleepActiveOnly = $true           # $true = only while started; $false = from launch until quit
$ToggleHotkey           = 'F9'            # Start / pause ('' = start automatically, no pause)
$QuitHotkey             = ''              # Quit ('' = none; close window or end task to stop)
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
function Write-Ok   ($m) { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Info ($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn ($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[x] $m" -ForegroundColor Red }

function Write-Section {
    param([string]$Label)
    $bar = '=' * 60
    Write-Host ''
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

# Event log above a single status line that is rewritten in place
$statusLen = 0
function Clear-Status {
    if ($script:statusLen) {
        Write-Host ("`r" + (' ' * $script:statusLen) + "`r") -NoNewline
        $script:statusLen = 0
    }
}
function Write-Status([string]$Text) {
    $line = "[*] $Text"
    try { $max = [Console]::WindowWidth - 1; if ($line.Length -gt $max) { $line = $line.Substring(0, $max) } } catch {}
    $pad = [Math]::Max(0, $script:statusLen - $line.Length)
    Write-Host ("`r" + $line + (' ' * $pad)) -NoNewline -ForegroundColor Cyan
    $script:statusLen = $line.Length
}
function Write-Event([string]$Kind, [string]$Text) {
    Clear-Status
    $msg = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text
    switch ($Kind) { 'ok' { Write-Ok $msg } 'warn' { Write-Warn $msg } default { Write-Info $msg } }
}
function Format-Span([TimeSpan]$T) {
    if ($T.TotalHours -ge 1) { '{0}h {1:00}m' -f [int][Math]::Floor($T.TotalHours), $T.Minutes }
    else                     { '{0}m {1:00}s' -f $T.Minutes, $T.Seconds }
}

# ---- Native input --------------------------------------------
$NativeName = 'EdgeTrigger' + ($ScriptVersion -replace '\.')
if (-not ($NativeName -as [type])) {
    Add-Type -TypeDefinition (@'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public static class __NAME__ {
    [StructLayout(LayoutKind.Sequential)]
    struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

    [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] static extern bool PeekMessage(out MSG msg, IntPtr hWnd, uint min, uint max, uint remove);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
    [DllImport("kernel32.dll")] public static extern int SetThreadExecutionState(int flags);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    const uint WM_HOTKEY = 0x0312;

    // Returns the id of a pressed hotkey, or 0 if none arrived within ms
    public static int WaitHotkey(int ms) {
        int start = Environment.TickCount;
        MSG m;
        do {
            if (PeekMessage(out m, IntPtr.Zero, WM_HOTKEY, WM_HOTKEY, 1)) return (int)m.wParam;
            Thread.Sleep(10);
        } while (unchecked(Environment.TickCount - start) < ms);
        return 0;
    }

    public static void Key(uint vk, bool up, bool extended) {
        uint flags = (up ? 2u : 0u) | (extended ? 1u : 0u);
        keybd_event((byte)vk, (byte)MapVirtualKey(vk, 0), flags, UIntPtr.Zero);
    }

    public static void MoveBy(int dx, int dy) {
        mouse_event(0x0001, dx, dy, 0, UIntPtr.Zero);   // MOUSEEVENTF_MOVE, relative
    }

    public static void LeftMouse(bool up) {
        mouse_event(up ? 0x04u : 0x02u, 0, 0, 0, UIntPtr.Zero);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);

    public static int[] CursorPos() { POINT p; GetCursorPos(out p); return new int[] { p.X, p.Y }; }

    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    public static bool LeftDown() { return (GetAsyncKeyState(0x01) & 0x8000) != 0; }
}
'@ -replace '__NAME__', $NativeName)
}
$Native = $NativeName -as [type]

# ---- Keys and mouse ------------------------------------------
$KeyMap = @{
    CTRL = 0x11; CONTROL = 0x11; ALT = 0x12; SHIFT = 0x10; WIN = 0x5B
    SPACE = 0x20; ENTER = 0x0D; RETURN = 0x0D; TAB = 0x09; ESC = 0x1B; ESCAPE = 0x1B
    BACKSPACE = 0x08; BKSP = 0x08; CAPSLOCK = 0x14
    UP = 0x26; DOWN = 0x28; LEFT = 0x25; RIGHT = 0x27
    HOME = 0x24; END = 0x23; PGUP = 0x21; PAGEUP = 0x21; PGDN = 0x22; PAGEDOWN = 0x22
    INS = 0x2D; INSERT = 0x2D; DEL = 0x2E; DELETE = 0x2E
}
$ExtendedVk = @(0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x2D,0x2E,0x5B,0x5C,0x5D,0x6F,0x90)
$ModFlag    = @{ CTRL = 2; CONTROL = 2; ALT = 1; SHIFT = 4; WIN = 8 }

function ConvertTo-Vk([string]$Name) {
    $n = $Name.Trim().ToUpper()
    if ($KeyMap.ContainsKey($n))         { return [uint32]$KeyMap[$n] }
    if ($n -match '^[A-Z0-9]$')          { return [uint32][char]$n }              # A-Z = 0x41-0x5A, 0-9 = 0x30-0x39
    if ($n -match '^F([1-9]|1\d|2[0-4])$') { return [uint32](0x6F + [int]$Matches[1]) } # F1 = 0x70
    throw "Unknown key '$Name'"
}

function ConvertTo-Chord([string]$Spec) {
    , @($Spec -split '\+' | ForEach-Object { ConvertTo-Vk $_ })
}

function ConvertTo-Hotkey([string]$Spec) {
    $mods = 0x4000   # MOD_NOREPEAT
    $vk   = 0
    foreach ($part in ($Spec -split '\+')) {
        $p = $part.Trim().ToUpper()
        if ($ModFlag.ContainsKey($p)) { $mods = $mods -bor $ModFlag[$p] }
        else                          { $vk = ConvertTo-Vk $p }
    }
    if (-not $vk) { throw "Hotkey '$Spec' has no main key" }
    @{ Mods = [uint32]$mods; Vk = [uint32]$vk }
}

function Send-Chord($Vks) {
    foreach ($vk in $Vks) { $Native::Key($vk, $false, $ExtendedVk -contains $vk); Start-Sleep -Milliseconds 15 }
    [array]::Reverse($Vks)
    foreach ($vk in $Vks) { $Native::Key($vk, $true,  $ExtendedVk -contains $vk); Start-Sleep -Milliseconds 15 }
    [array]::Reverse($Vks)
}

function Set-Mouse([bool]$Down) {
    if ($script:mouseDown -eq $Down) { return }
    $Native::LeftMouse(-not $Down)
    $script:mouseDown = $Down
    if ($Down) { $script:pressedAt = Get-Date }
}

# Center-weighted random offset in -Range..+Range (sum of two uniforms)
$rng = New-Object System.Random
function Get-Jitter([double]$Range) { ($rng.NextDouble() + $rng.NextDouble() - 1) * $Range }

function Get-IntervalSeconds {
    if (-not $Randomize) { return $IntervalSeconds }
    [Math]::Max(0.1, $IntervalSeconds * (1 + (Get-Jitter ($IntervalJitterPct / 100))))
}

# Move mode: track our own net offset from the start/resume view so each cycle
# moves by the difference, and pause/quit can move back to center
$aimOffset = @(0, 0)
function Set-AimOffset([int]$X, [int]$Y) {
    $dx = $X - $script:aimOffset[0]
    $dy = $Y - $script:aimOffset[1]
    if ($dx -or $dy) { $Native::MoveBy($dx, $dy) }
    $script:aimOffset = @($X, $Y)
}

function Invoke-Cycle {
    if (-not $HoldLeftMouse) { Send-Sequence; return }
    Set-Mouse $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # Aim moves only while the button is up, always relative to the anchor so it never wanders
    if ($aimOn) {
        $ox = [int][Math]::Round((Get-Jitter $AimJitterPx))
        $oy = [int][Math]::Round((Get-Jitter $AimJitterPx))
        if ($AimMode -eq 'Move') { Set-AimOffset $ox $oy }
        else { [void]$Native::SetCursorPos($anchor[0] + $ox, $anchor[1] + $oy) }
    }
    if ($SendKeys) { Send-Sequence }
    $release   = if ($Randomize) { [Math]::Max(50, $MouseReleaseMs + (Get-Jitter $ReleaseJitterMs)) } else { $MouseReleaseMs }
    $remaining = [int]($release - $sw.ElapsedMilliseconds)
    if ($remaining -gt 0) { Start-Sleep -Milliseconds $remaining }
    Set-Mouse $true
}

function Send-Sequence {
    for ($i = 0; $i -lt $Chords.Count; $i++) {
        Send-Chord $Chords[$i]
        if ($i -lt $Chords.Count - 1) { Start-Sleep -Milliseconds $KeyDelayMs }
    }
}

# ---- Main ----------------------------------------------------
Write-Section "Edge Trigger v$ScriptVersion"

try {
    $Chords = if ($SendKeys) { @($Sequence | ForEach-Object { ConvertTo-Chord $_ }) } else { @() }
    $Toggle = if ($ToggleHotkey) { ConvertTo-Hotkey $ToggleHotkey }
    $Quit   = if ($QuitHotkey)   { ConvertTo-Hotkey $QuitHotkey }
    if ($AimMode -notin 'Position', 'Move') { throw "AimMode must be 'Position' or 'Move' (got '$AimMode')" }
} catch {
    Write-Err "Config error: $($_.Exception.Message)"
    return
}

if (-not $SendKeys -and -not $HoldLeftMouse) {
    Write-Err 'Nothing to do - set $SendKeys and/or $HoldLeftMouse to $true in CONFIG'
    return
}
if ($SendKeys -and $Chords.Count -eq 0) {
    Write-Err '$SendKeys is on but $Sequence is empty'
    return
}

if ($Toggle -and -not $Native::RegisterHotKey([IntPtr]::Zero, 1, $Toggle.Mods, $Toggle.Vk)) {
    Write-Err "Could not register $ToggleHotkey (already in use by another app?)"
    return
}
if ($Quit -and -not $Native::RegisterHotKey([IntPtr]::Zero, 2, $Quit.Mods, $Quit.Vk)) {
    [void]$Native::UnregisterHotKey([IntPtr]::Zero, 1)
    Write-Err "Could not register $QuitHotkey (already in use by another app?)"
    return
}

if ($SendKeys) { Write-Info "Keys     : $($Sequence -join ', ')" }
Write-Info "Interval : $IntervalSeconds s"
Write-Info "Delay    : $StartDelayMs ms"
if ($HoldLeftMouse) { Write-Info "Mouse    : hold left, release $MouseReleaseMs ms each interval" }
$aimOn  = $Randomize -and $RandomizeAim -and $HoldLeftMouse
$anchor = $null
if ($Randomize) {
    $randText = "interval +/-$IntervalJitterPct%"
    if ($HoldLeftMouse) { $randText += ", release +/-$ReleaseJitterMs ms" }
    if ($aimOn)         { $randText += ", aim +/-$AimJitterPx px ($AimMode)" }
    Write-Info "Random   : $randText"
}

# ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED to block, ES_CONTINUOUS alone to clear
function Set-SleepBlock([bool]$On) {
    if (-not $PreventSleep) { return }
    [void]$Native::SetThreadExecutionState($(if ($On) { 0x80000003 } else { 0x80000000 }))
}
if ($PreventSleep) {
    if ($PreventSleepActiveOnly) {
        Write-Info 'Sleep    : blocked while started'
    } else {
        Set-SleepBlock $true
        Write-Info 'Sleep    : blocked until quit'
    }
}

$running   = $false
$mouseDown = $false
$pressedAt = [datetime]::MinValue
$pauseNote = ''
$everRun   = $false
$autoStart = -not $Toggle
$sent      = 0
$last      = $null
$next      = [datetime]::MaxValue
$runClock  = New-Object Diagnostics.Stopwatch
$lastText  = ''
$quitText  = if ($Quit) { "$QuitHotkey to quit" } else { 'close window to quit' }

if ($Toggle) { Write-Ok "Ready - press $ToggleHotkey to start/pause, $quitText" }
else         { Write-Ok "Auto-start (no toggle hotkey) - $quitText" }

try {
    while ($true) {
        if ($autoStart) { $id = 1; $autoStart = $false }
        else            { $id = $Native::WaitHotkey(50) }

        # Held button found up outside our own release gap = someone clicked; treat as a pause.
        # 200 ms grace after each press lets the injected press register first.
        # Skipped with no toggle hotkey, since there'd be no way to resume.
        if ($id -eq 0 -and $running -and $Toggle -and $PauseOnMouseRelease -and $mouseDown -and
            ((Get-Date) - $pressedAt).TotalMilliseconds -gt 200 -and -not $Native::LeftDown()) {
            $id = 1
            $pauseNote = ' (mouse released)'
        }

        if ($id -eq 2) { break }
        if ($id -eq 1) {
            $running = -not $running
            if ($running) {
                # Delay gives time to release the hotkey and focus the target window
                $next = (Get-Date).AddMilliseconds([Math]::Max(0, $StartDelayMs))
                $runClock.Start()
                $evt = if ($everRun) { 'Resumed' } else { 'Started' }
                if ($aimOn -and $AimMode -eq 'Move') {
                    $aimOffset = @(0, 0)
                    $evt += ' - aim anchor = current view'
                } elseif ($aimOn) {
                    $anchor = $Native::CursorPos()
                    $evt += " - aim anchor $($anchor[0]),$($anchor[1])"
                }
                Write-Event 'ok' $evt
                if ($PreventSleepActiveOnly) { Set-SleepBlock $true }
                $everRun = $true
            } else {
                Set-Mouse $false
                if ($aimOn -and $AimMode -eq 'Move') { Set-AimOffset 0 0 }
                $runClock.Stop()
                if ($PreventSleepActiveOnly) { Set-SleepBlock $false }
                Write-Event 'warn' ("Paused  - {0} cycles, ran {1}{2}" -f $sent, (Format-Span $runClock.Elapsed), $pauseNote)
                $pauseNote = ''
            }
            $lastText = ''
        }

        if ($running -and (Get-Date) -ge $next) {
            Invoke-Cycle
            $sent++
            $last = Get-Date
            $next = $last.AddSeconds((Get-IntervalSeconds))
        }

        if ($everRun) {
            $text = if ($running) {
                "Running {0} | {1} cycles | last {2} | next {3}" -f (Format-Span $runClock.Elapsed), $sent,
                    $(if ($last) { $last.ToString('HH:mm:ss') } else { '--:--:--' }), $next.ToString('HH:mm:ss')
            } else {
                "Paused | {0} cycles | press {1} to resume" -f $sent, $ToggleHotkey
            }
            if ($text -ne $lastText) { Write-Status $text; $lastText = $text }
        }
    }
} finally {
    Clear-Status
    [void]$Native::UnregisterHotKey([IntPtr]::Zero, 1)
    [void]$Native::UnregisterHotKey([IntPtr]::Zero, 2)
    Set-Mouse $false
    if ($aimOn -and $AimMode -eq 'Move') { Set-AimOffset 0 0 }
    Set-SleepBlock $false
    # Release modifiers in case Ctrl+C landed mid-chord
    foreach ($vk in 0x10, 0x11, 0x12) { $Native::Key($vk, $true, $false) }
    Write-Event 'ok' ("Stopped - {0} cycles, ran {1}" -f $sent, (Format-Span $runClock.Elapsed))
}
