# ==============================================================
# encompass-print.ps1 - Encompass printer registry fix
# Edge Integrated - Edge Tools
#
# Usage:
#   irm encompass.vcc.net | iex
#
# Notes:
#   Grants "Everyone" Full Control on the
#   HKEY_CURRENT_CONFIG\Software\Encompass registry key, creating
#   the key first if it doesn't already exist. Fixes Encompass
#   printer issues caused by restrictive/missing permissions on
#   this key.
#
#   Must be run elevated. A restart of the machine is required
#   afterwards for the change to take effect.
#
#   Idempotent: safe to re-run. Detects if the key already exists
#   rather than recreating it, and simply reapplies the ACL either
#   way.
#
#   Uses the [Microsoft.Win32.Registry] .NET API directly against
#   HKEY_CURRENT_CONFIG rather than the HKCC: PSDrive, to avoid
#   PSDrive/provider issues with that hive.
#
#   Full Control for "Everyone" is broad by design for this key,
#   but worth revisiting if Encompass ever narrows its own
#   permission requirements.
#
# Changelog:
#   2.1 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[x] messages. The restart reminder no
#         longer shows when setting the permissions failed
#   2.0 - Registry access rewritten against
#         [Microsoft.Win32.Registry]::CurrentConfig directly (.NET
#         API) instead of the HKCC: PSDrive, per prior PSDrive
#         issues. Full Control ACE applied via RegistryAccessRule
#         / RegistrySecurity object (ContainerInherit,
#         ObjectInherit; no propagation flags). Added explicit
#         key-exists check before create
#   1.0 - Original version
# ==============================================================

# Child scope: keeps functions out of the caller's session, and lets
# 'return' end the script without closing the window.
& {

# ---- CONFIG --------------------------------------------------
$ScriptVersion = '2.1'
$RegKeyPath    = 'Software\Encompass'     # Relative to HKEY_CURRENT_CONFIG
$UserGroup     = 'Everyone'
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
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
    Write-Host $bar -ForegroundColor DarkCyan
    Write-Host $Label.ToUpper() -ForegroundColor Cyan
    Write-Host $bar -ForegroundColor DarkCyan
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- Main ----------------------------------------------------
Write-Section "Encompass Printer Registry Fix v$ScriptVersion"
if (-not (Test-IsAdmin)) {
    Write-Status 'fail' 'Administrator rights are needed. Launch PowerShell as Administrator and try again.'
    return
}

# Make sure the key exists
$configKey    = [Microsoft.Win32.Registry]::CurrentConfig
$encompassKey = $configKey.OpenSubKey($RegKeyPath, $true)
if ($null -eq $encompassKey) {
    try {
        $encompassKey = $configKey.CreateSubKey($RegKeyPath)
        Write-Status 'ok' 'Encompass key created'
    } catch {
        Write-Status 'fail' "Could not create the Encompass key: $($_.Exception.Message)"
        return
    }
} else {
    Write-Status 'info' 'Encompass key already exists'
}

# Apply the permissions
try {
    $acl = $encompassKey.GetAccessControl()
    # ContainerInherit + ObjectInherit applies it to subkeys and values
    $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
        $UserGroup,
        'FullControl',
        'ContainerInherit, ObjectInherit',
        'None',
        'Allow'
    )
    $acl.SetAccessRule($rule)
    $encompassKey.SetAccessControl($acl)
    Write-Status 'ok' "Full Control applied for $UserGroup"
} catch {
    Write-Status 'fail' "Could not apply the permissions: $($_.Exception.Message)"
    return
} finally {
    if ($encompassKey) { $encompassKey.Close() }
}

Write-Host ''
Write-Status 'warn' 'Done. Restart the computer for the change to take effect.'

}
