@echo off
rem Remove the scheduled task created by register-task.ps1.
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0register-task.ps1" -Remove
pause
