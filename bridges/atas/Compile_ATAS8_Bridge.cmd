@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
title Tredfolio ATAS 8 Read-Only Bridge Auto-Builder

echo ====================================================================
echo   Tredfolio Read-Only Bridge for ATAS 8 — 1-Click Auto-Compiler
echo   (100%% Open-Source, Strictly Read-Only, Zero Order APIs)
echo ====================================================================
echo.

REM 1. Locate local ATAS 8 installation directory
set "ATAS_DIR="
if exist "C:\Program Files (x86)\ATAS Platform\ATAS.Indicators.dll" set "ATAS_DIR=C:\Program Files (x86)\ATAS Platform"
if "!ATAS_DIR!"=="" if exist "C:\Program Files\ATAS Platform\ATAS.Indicators.dll" set "ATAS_DIR=C:\Program Files\ATAS Platform"
if "!ATAS_DIR!"=="" if exist "%LOCALAPPDATA%\ATAS Platform\ATAS.Indicators.dll" set "ATAS_DIR=%LOCALAPPDATA%\ATAS Platform"

if "!ATAS_DIR!"=="" (
    echo [INFO] Standard ATAS 8 install folder not found automatically.
    set /p ATAS_DIR=Please paste your ATAS installation folder path (containing ATAS.Indicators.dll): 
    set "ATAS_DIR=!ATAS_DIR:"=!"
)

if not exist "!ATAS_DIR!\ATAS.Indicators.dll" (
    echo.
    echo [ERROR] Could not find ATAS.Indicators.dll inside:
    echo         !ATAS_DIR!
    echo Please double-check your ATAS 8 installation path and re-run.
    pause
    exit /b 1
)
echo [OK] Found ATAS installation: !ATAS_DIR!

REM 2. Check dotnet SDK
where dotnet >nul 2>&1
if errorlevel 1 (
    echo.
    echo [ERROR] .NET SDK (dotnet) is not installed on this PC.
    echo Option A: Install free .NET 8/10 SDK from https://dotnet.microsoft.com/download and re-run this script.
    echo Option B: Open ATAS 8 Script Editor and paste Tredfolio_ATASBridge.cs directly.
    echo Option C: Email support@tredfolio.com with your ATAS version for a prebuilt DLL.
    pause
    exit /b 1
)

REM 3. Auto-detect .NET 8 vs .NET 10 runtime used by this ATAS 8 build
set "TFM=net8.0-windows"
if exist "!ATAS_DIR!\OFT.Platform.runtimeconfig.json" (
    findstr /C:"10.0" "!ATAS_DIR!\OFT.Platform.runtimeconfig.json" >nul 2>&1
    if not errorlevel 1 set "TFM=net10.0-windows"
)
echo [OK] Detected ATAS runtime target: !TFM!

REM 4. Compile strictly against the user's exact local ATAS 8 DLLs
echo.
echo [BUILD] Compiling Tredfolio_ATASBridge.dll ...
dotnet build "%~dp0Tredfolio_ATASBridge.csproj" -c Release -p:AtasInstallDir="!ATAS_DIR!" -p:AtasTargetFramework=!TFM!
if errorlevel 1 (
    if "!TFM!"=="net10.0-windows" (
        echo [RETRY] Retrying with net8.0-windows target...
        set "TFM=net8.0-windows"
        dotnet build "%~dp0Tredfolio_ATASBridge.csproj" -c Release -p:AtasInstallDir="!ATAS_DIR!" -p:AtasTargetFramework=!TFM!
    )
)
if errorlevel 1 (
    echo.
    echo [ERROR] Build failed. Please screenshot this window and send it to support@tredfolio.com
    echo         (we will patch compatibility for your exact ATAS build right away!).
    pause
    exit /b 1
)

set "BUILT_DLL=%~dp0bin\Release\!TFM!\Tredfolio_ATASBridge.dll"
if not exist "!BUILT_DLL!" (
    echo [ERROR] Compiled DLL not found at !BUILT_DLL!
    pause
    exit /b 1
)

REM 5. Copy compiled DLL into ATAS Indicators folder(s)
set "INSTALLED=0"
if exist "%USERPROFILE%\Documents\ATAS" (
    if not exist "%USERPROFILE%\Documents\ATAS\Indicators" mkdir "%USERPROFILE%\Documents\ATAS\Indicators"
    copy /Y "!BUILT_DLL!" "%USERPROFILE%\Documents\ATAS\Indicators\Tredfolio_ATASBridge.dll" >nul
    echo [OK] Installed to: %USERPROFILE%\Documents\ATAS\Indicators\Tredfolio_ATASBridge.dll
    set "INSTALLED=1"
)
if exist "%APPDATA%\ATAS" (
    if not exist "%APPDATA%\ATAS\Indicators" mkdir "%APPDATA%\ATAS\Indicators"
    copy /Y "!BUILT_DLL!" "%APPDATA%\ATAS\Indicators\Tredfolio_ATASBridge.dll" >nul
    echo [OK] Installed to: %APPDATA%\ATAS\Indicators\Tredfolio_ATASBridge.dll
    set "INSTALLED=1"
)
if "!INSTALLED!"=="0" (
    mkdir "%APPDATA%\ATAS\Indicators" 2>nul
    copy /Y "!BUILT_DLL!" "%APPDATA%\ATAS\Indicators\Tredfolio_ATASBridge.dll" >nul
    echo [OK] Installed to: %APPDATA%\ATAS\Indicators\Tredfolio_ATASBridge.dll
)

echo.
echo ====================================================================
echo   DONE! Next steps inside ATAS 8:
echo   1. Restart ATAS 8 (or click Refresh in Indicators).
echo   2. Open any chart -> Indicators -> Custom ->
echo      add "Tredfolio Read-Only Bridge (ATAS 8)".
echo   3. Open Tredfolio Desktop — orders, quotes & OHLC bars sync
echo      automatically via local BridgeInbox (100%% read-only).
echo ====================================================================
pause
