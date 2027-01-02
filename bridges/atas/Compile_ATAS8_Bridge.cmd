@echo off
title Tredfolio ATAS 8 / ATAS X Read-Only Bridge Auto-Builder
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Compile_ATAS8_Bridge.ps1"
if errorlevel 1 pause
