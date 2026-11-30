@echo off
rem Starts BoostDeck. BoostDeck.exe is built by build.ps1; without it the script runs in PowerShell.
if exist "%~dp0BoostDeck.exe" (
  start "" "%~dp0BoostDeck.exe"
) else (
  start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0BoostDeck.ps1"
)
