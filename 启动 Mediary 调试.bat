@echo off
title Mediary Debug Launcher
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0debug-launcher.ps1" %*
if errorlevel 1 pause
