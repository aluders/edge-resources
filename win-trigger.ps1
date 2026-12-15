# ==============================================================================
# trigger.ps1 - Edge Trigger
# ------------------------------------------------------------------------------
# Waits for a global hotkey, then sends a configurable key sequence to the
# foreground window at a fixed interval until toggled off.
#
# Usage:   irm trigger.vcc.net | iex
#
# Hotkeys (defaults, see CONFIG):
#   Ctrl+Alt+F9    Start / pause sending
#   Ctrl+Alt+F10   Quit
#
# Notes:
#   - Keys go to whatever window has focus when each send fires.
#   - Run non-elevated as usual. Windows blocks input from a non-elevated
#     process into an elevated window (UIPI) - run elevated only if the
#     target app is elevated.
#   - Key names: letters, digits, F1-F24, SPACE, ENTER, TAB, ESC, UP, DOWN,
#     LEFT, RIGHT, HOME, END, PGUP, PGDN, INS, DEL, BACKSPACE, plus any
#     System.Windows.Forms.Keys name. Combine with + (e.g. CTRL+SHIFT+S).
#
# Changelog:
#   1.1 - Configurable start delay ($StartDelaySeconds), minimum 1 second
#   1.0 - Initial release
# ==============================================================================

$ScriptVersion = '1.1'

# ---------------------------------- CONFIG ------------------------------------
$Sequence          = @('F5')         # Keys/chords sent each interval, in order (e.g. @('CTRL+S'), @('SPACE','W'))
$IntervalSeconds   = 60              # Time between sends (decimals OK, e.g. 2.5)
$KeyDelayMs        = 500             # Pause between items in $Sequence
$StartDelaySeconds = 2               # Wait after pressing start before the first send (minimum 1)
$ToggleHotkey      = 'CTRL+ALT+F9'   # Start / pause
$QuitHotkey        = 'CTRL+ALT+F10'  # Quit
# ------------------------------------------------------------------------------

function Write-Ok   ($m) { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Info ($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn ($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[x] $m" -ForegroundColor Red }

Add-Type -AssemblyName System.Windows.Forms

if (-not ('EdgeTrigger' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public static class EdgeTrigger {
    [StructLayout(LayoutKind.Sequential)]
    struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

    [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] static extern bool PeekMessage(out MSG msg, IntPtr hWnd, uint min, uint max, uint remove);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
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
}
'@
}

$KeyAlias = @{
    CTRL = 'ControlKey'; CONTROL = 'ControlKey'; ALT = 'Menu'; SHIFT = 'ShiftKey'; WIN = 'LWin'
    ENTER = 'Return'; ESC = 'Escape'; DEL = 'Delete'; INS = 'Insert'; PGUP = 'PageUp'
    PGDN = 'Next'; PAGEDOWN = 'Next'; BACKSPACE = 'Back'; BKSP = 'Back'; CAPSLOCK = 'Capital'
}
$ExtendedVk = @(0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x2D,0x2E,0x5B,0x5C,0x5D,0x6F,0x90)
$ModFlag    = @{ CTRL = 2; CONTROL = 2; ALT = 1; SHIFT = 4; WIN = 8 }

function ConvertTo-Vk([string]$Name) {
    $n = $Name.Trim().ToUpper()
    if ($KeyAlias.ContainsKey($n))   { $n = $KeyAlias[$n] }
    elseif ($n -match '^\d$')        { $n = "D$n" }
    try   { $vk = [uint32][System.Windows.Forms.Keys]$n } catch { $vk = 0 }
    if ($vk -lt 1 -or $vk -gt 0xFE) { throw "Unknown key '$Name'" }
    $vk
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
    foreach ($vk in $Vks) { [EdgeTrigger]::Key($vk, $false, $ExtendedVk -contains $vk); Start-Sleep -Milliseconds 15 }
    [array]::Reverse($Vks)
    foreach ($vk in $Vks) { [EdgeTrigger]::Key($vk, $true,  $ExtendedVk -contains $vk); Start-Sleep -Milliseconds 15 }
    [array]::Reverse($Vks)
}

function Send-Sequence {
    for ($i = 0; $i -lt $Chords.Count; $i++) {
        Send-Chord $Chords[$i]
        if ($i -lt $Chords.Count - 1) { Start-Sleep -Milliseconds $KeyDelayMs }
    }
}

# ---------------------------------- MAIN --------------------------------------
Write-Host ''
Write-Host "Edge Trigger v$ScriptVersion" -ForegroundColor White
Write-Host ('-' * 40)

try {
    $Chords = @($Sequence | ForEach-Object { ConvertTo-Chord $_ })
    $Toggle = ConvertTo-Hotkey $ToggleHotkey
    $Quit   = ConvertTo-Hotkey $QuitHotkey
} catch {
    Write-Err "Config error: $($_.Exception.Message)"
    return
}

if (-not [EdgeTrigger]::RegisterHotKey([IntPtr]::Zero, 1, $Toggle.Mods, $Toggle.Vk)) {
    Write-Err "Could not register $ToggleHotkey (already in use by another app?)"
    return
}
if (-not [EdgeTrigger]::RegisterHotKey([IntPtr]::Zero, 2, $Quit.Mods, $Quit.Vk)) {
    [void][EdgeTrigger]::UnregisterHotKey([IntPtr]::Zero, 1)
    Write-Err "Could not register $QuitHotkey (already in use by another app?)"
    return
}

if ($StartDelaySeconds -lt 1) {
    Write-Warn "StartDelaySeconds below minimum - using 1"
    $StartDelaySeconds = 1
}

Write-Info "Sequence : $($Sequence -join ', ')"
Write-Info "Interval : $IntervalSeconds s"
Write-Info "Delay    : $StartDelaySeconds s"
Write-Ok   "Ready - press $ToggleHotkey to start/pause, $QuitHotkey to quit"

$running = $false
$sent    = 0
$next    = [datetime]::MaxValue

try {
    while ($true) {
        $id = [EdgeTrigger]::WaitHotkey(50)

        if ($id -eq 2) { break }
        if ($id -eq 1) {
            $running = -not $running
            if ($running) {
                # Delay gives time to release the hotkey's modifiers and focus the target window
                $next = (Get-Date).AddSeconds($StartDelaySeconds)
                Write-Ok "Started - first send in $StartDelaySeconds s"
            } else {
                Write-Warn "Paused ($sent sent so far)"
            }
        }

        if ($running -and (Get-Date) -ge $next) {
            Send-Sequence
            $sent++
            Write-Info ("{0}  Sent #{1}" -f (Get-Date -Format 'HH:mm:ss'), $sent)
            $next = (Get-Date).AddSeconds($IntervalSeconds)
        }
    }
} finally {
    [void][EdgeTrigger]::UnregisterHotKey([IntPtr]::Zero, 1)
    [void][EdgeTrigger]::UnregisterHotKey([IntPtr]::Zero, 2)
    # Release modifiers in case Ctrl+C landed mid-chord
    foreach ($vk in 0x10, 0x11, 0x12) { [EdgeTrigger]::Key($vk, $true, $false) }
    Write-Ok "Stopped - $sent sent"
}
