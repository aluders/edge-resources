@echo off
REM ==============================================================
REM mesh-gpo.bat - Starts the MeshCentral agent deployment at boot
REM Edge Integrated - Edge Tools
REM
REM Usage:
REM   GPO Computer Startup script, no parameters
REM   (saved on the share as Deploy-MeshCentralAgent.bat)
REM
REM Notes:
REM   Only starts Deploy-MeshCentralAgent.ps1 as SYSTEM. That
REM   script checks for the agent and installs it if it is missing.
REM   Do not add -fullinstall here; the .ps1 does that.
REM
REM   1. Put this .bat, the .ps1 and the MeshAgent EXE on a share
REM      that Domain Computers can read and execute.
REM   2. Set DEPLOY_SCRIPT below to the .ps1 on that share.
REM   3. In the GPO: Computer Configuration, Policies, Windows
REM      Settings, Scripts, Startup, then add this .bat.
REM   4. Link the GPO to an OU of computers. Filter on Domain
REM      Computers.
REM   5. Reboot to test. gpupdate /force does not run startup
REM      scripts.
REM
REM   The full guide is in the notes of the .ps1.
REM
REM Changelog:
REM   1.0 - First numbered version. Standard header; the path to
REM         the .ps1 is now a setting at the top
REM ==============================================================

REM ---- CONFIG --------------------------------------------------
set "DEPLOY_SCRIPT=\\CONTOSO\NETLOGON\MeshCentral\Deploy-MeshCentralAgent.ps1"
REM --------------------------------------------------------------

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DEPLOY_SCRIPT%"
