@echo off
rem Register a Windows scheduled task that runs update.ps1 every day (07:30 / 12:30 / 17:30).
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0register-task.ps1"
pause
