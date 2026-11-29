@echo off
rem No arguments: opens the GUI.  Headless: JimWasRecorderSync.cmd -SyncOnce | -TestConnection | -SetupKey
if "%~1"=="" (
  start "" wscript.exe "%~dp0Launch.vbs"
) else (
  powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0JimWasRecorderSync.ps1" %*
)
