@echo off
title MMI - Installateur du modpack
powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0MMI-Interface.ps1" %* & exit /b
