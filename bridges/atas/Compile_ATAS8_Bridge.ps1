$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

Write-Host '====================================================================' -ForegroundColor Cyan
Write-Host '  Tredfolio Read-Only Bridge for ATAS 8 / ATAS X - Auto-Compiler' -ForegroundColor White
Write-Host '  (100% Open-Source, Strictly Read-Only, Zero Order APIs)' -ForegroundColor Gray
Write-Host '====================================================================' -ForegroundColor Cyan
Write-Host ''

function Find-AtasDllDir([string]$rootPath) {
    if ([string]::IsNullOrWhiteSpace($rootPath)) { return $null }
    $clean = $rootPath.Trim().Trim('"')
    if (-not (Test-Path -LiteralPath $clean)) { return $null }
    if (Test-Path -LiteralPath (Join-Path $clean 'ATAS.Indicators.dll')) { return $clean }
    $found = Get-ChildItem -LiteralPath $clean -Filter 'ATAS.Indicators.dll' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.DirectoryName }
    return $null
}

# 1. Auto-locate ATAS X / ATAS 8 installation folder
$candidates = @(
    'C:\Program Files\ATAS X',
    'C:\Program Files (x86)\ATAS X',
    (Join-Path $env:LOCALAPPDATA 'ATAS X'),
    'C:\Program Files (x86)\ATAS Platform',
    'C:\Program Files\ATAS Platform',
    (Join-Path $env:LOCALAPPDATA 'ATAS Platform')
)

$atasDir = $null
foreach ($c in $candidates) {
    $hit = Find-AtasDllDir $c
    if ($hit) { $atasDir = $hit; break }
}

if (-not $atasDir) {
    Write-Host '[INFO] Standard ATAS X / ATAS 8 folder not found automatically.' -ForegroundColor Yellow
    $inputPath = Read-Host 'Please paste your ATAS installation folder path (e.g. C:\Program Files\ATAS X)'
    $atasDir = Find-AtasDllDir $inputPath
}

if (-not $atasDir) {
    Write-Host ''
    Write-Host '[ERROR] Could not find ATAS.Indicators.dll in that folder or its subfolders.' -ForegroundColor Red
    Write-Host 'Tip: Right-click your ATAS shortcut -> Open file location, then paste that path.' -ForegroundColor Yellow
    Read-Host 'Press Enter to exit'
    exit 1
}
Write-Host "[OK] Found ATAS DLL directory: $atasDir" -ForegroundColor Green

# 2. Verify dotnet SDK (distinguish Runtime-only from real SDK!)
$dotnetCmd = Get-Command dotnet -ErrorAction SilentlyContinue
$installedSdks = if ($dotnetCmd) { (& dotnet --list-sdks 2>$null | Out-String).Trim() } else { '' }
if (-not $dotnetCmd -or [string]::IsNullOrWhiteSpace($installedSdks)) {
    Write-Host ''
    Write-Host '[INFO] No .NET SDK compiler detected on this PC (only .NET Runtime is installed).' -ForegroundColor Yellow
    Write-Host '       GOOD NEWS: You do NOT need to compile anything!' -ForegroundColor Green
    Write-Host '       Simply use the prebuilt Tredfolio_ATASBridge.dll right in this folder:' -ForegroundColor White
    Write-Host '       1. Open ATAS X -> Indicators -> "Add custom indicator" -> pick Tredfolio_ATASBridge.dll' -ForegroundColor Cyan
    Write-Host '          (or copy it into %APPDATA%\ATAS X\Indicators\)' -ForegroundColor Cyan
    Write-Host '       2. Add "Tredfolio Read-Only Bridge (ATAS 8)" to any chart and select your account in Chart Trader.' -ForegroundColor Cyan
    Write-Host ''
    Write-Host '       (Only needed if you want to compile from source: install .NET 10 SDK from https://dotnet.microsoft.com/download)' -ForegroundColor Gray
    Read-Host 'Press Enter to exit'
    exit 0
}

# 3. Auto-detect runtime target (net10.0-windows vs net8.0-windows)
$hasNet10 = $installedSdks -match '(?m)^10\.'
$hasNet8  = $installedSdks -match '(?m)^8\.'
$runtimeCfg = Get-ChildItem -LiteralPath $atasDir -Filter '*.runtimeconfig.json' -ErrorAction SilentlyContinue | Select-Object -First 1
$atasWants10 = $false
if ($runtimeCfg) {
    $cfgText = Get-Content -LiteralPath $runtimeCfg.FullName -Raw -ErrorAction SilentlyContinue
    if ($cfgText -match '10\.0') { $atasWants10 = $true }
}

$tfmsToTry = @()
if ($atasWants10 -and $hasNet10) { $tfmsToTry += 'net10.0-windows' }
if ($hasNet8)  { $tfmsToTry += 'net8.0-windows' }
if ($hasNet10 -and ($tfmsToTry -notcontains 'net10.0-windows')) { $tfmsToTry += 'net10.0-windows' }
if ($tfmsToTry.Count -eq 0) { $tfmsToTry = @('net8.0-windows', 'net10.0-windows') }

$csproj = Join-Path $scriptDir 'Tredfolio_ATASBridge.csproj'
$builtDll = $null
$usedTfm = $null

foreach ($tfm in $tfmsToTry) {
    Write-Host ''
    Write-Host "[BUILD] Compiling Tredfolio_ATASBridge.dll ($tfm) ..." -ForegroundColor Cyan
    & dotnet build $csproj -c Release "-p:AtasInstallDir=$atasDir" "-p:AtasTargetFramework=$tfm" --nologo
    if ($LASTEXITCODE -eq 0) {
        $candidateDll = Join-Path $scriptDir "bin\Release\$tfm\Tredfolio_ATASBridge.dll"
        if (Test-Path -LiteralPath $candidateDll) {
            $builtDll = $candidateDll
            $usedTfm = $tfm
            break
        }
    }
}

if (-not $builtDll) {
    Write-Host ''
    Write-Host '[ERROR] Compilation failed. Please screenshot the error above and send it to support@tredfolio.com' -ForegroundColor Red
    Write-Host '        (we will fix compatibility for your exact ATAS X / ATAS 8 build right away!).' -ForegroundColor Yellow
    Read-Host 'Press Enter to exit'
    exit 1
}

Write-Host "[OK] Built successfully ($usedTfm): $builtDll" -ForegroundColor Green

# 4. Install compiled DLL into ATAS X and/or ATAS Classic Indicators folders
$targetDirs = @()
if (Test-Path (Join-Path $env:APPDATA 'ATAS X')) {
    $targetDirs += (Join-Path $env:APPDATA 'ATAS X\Indicators')
}
if (Test-Path (Join-Path $env:APPDATA 'ATAS')) {
    $targetDirs += (Join-Path $env:APPDATA 'ATAS\Indicators')
}
if (Test-Path (Join-Path $env:USERPROFILE 'Documents\ATAS')) {
    $targetDirs += (Join-Path $env:USERPROFILE 'Documents\ATAS\Indicators')
}
if ($targetDirs.Count -eq 0) {
    if ($atasDir -match 'ATAS X') {
        $targetDirs += (Join-Path $env:APPDATA 'ATAS X\Indicators')
    } else {
        $targetDirs += (Join-Path $env:APPDATA 'ATAS\Indicators')
    }
}

foreach ($td in ($targetDirs | Select-Object -Unique)) {
    New-Item -ItemType Directory -Force -Path $td | Out-Null
    $dest = Join-Path $td 'Tredfolio_ATASBridge.dll'
    Copy-Item -LiteralPath $builtDll -Destination $dest -Force
    Write-Host "[INSTALLED] $dest" -ForegroundColor Green
}

Write-Host ''
Write-Host '====================================================================' -ForegroundColor Green
Write-Host '  DONE! Next steps inside ATAS X / ATAS 8:' -ForegroundColor White
Write-Host '  1. Restart ATAS (or ATAS X will auto-reload the new indicator).' -ForegroundColor Gray
Write-Host '  2. Open any chart -> Indicators -> Custom ->' -ForegroundColor Gray
Write-Host '     add "Tredfolio Read-Only Bridge (ATAS 8)".' -ForegroundColor Gray
Write-Host '     (Or click "Add custom indicator" and pick Tredfolio_ATASBridge.dll)' -ForegroundColor Gray
Write-Host '  3. Open Tredfolio Desktop - orders, quotes & OHLC bars sync' -ForegroundColor Gray
Write-Host '     automatically via local BridgeInbox (100% read-only).' -ForegroundColor Gray
Write-Host '====================================================================' -ForegroundColor Green
Read-Host 'Press Enter to close'
