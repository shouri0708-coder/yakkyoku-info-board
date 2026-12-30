@echo off
rem Fetch the latest pharmacy information and open the board.
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0update.ps1" -Open
if errorlevel 1 (
  echo.
  echo Update finished with errors. See the messages above.
  pause
)
