@echo off
title MMI - Tests de l'interface
powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0test_interface.ps1"
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0test_setup.ps1"
echo.
pause
