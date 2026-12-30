@echo off
rem Publish (or re-publish) the board to GitHub Pages. Keep this window open: the GitHub sign-in is interactive.
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0publish.ps1"
echo.
pause
