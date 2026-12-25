# Builds the Flutter Windows release with the core next to the exe.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1 [-Installer]
param([switch]$Installer)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot

& (Join-Path $PSScriptRoot "build_core_windows.ps1")
if ($LASTEXITCODE -ne 0) { throw "core build failed" }

Push-Location (Join-Path $Root "app")
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }
    flutter gen-l10n
    if ($LASTEXITCODE -ne 0) { throw "flutter gen-l10n failed" }
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed" }
    flutter test
    if ($LASTEXITCODE -ne 0) { throw "flutter test failed" }
    $BuildArgs = @("build", "windows", "--release")
    if ($env:NEXVPN_UPDATE_PUBLIC_KEY) {
        $BuildArgs += "--dart-define=NEXVPN_UPDATE_PUBLIC_KEY=$env:NEXVPN_UPDATE_PUBLIC_KEY"
    }
    if ($env:NEXVPN_UPDATE_CHANNEL) {
        $BuildArgs += "--dart-define=NEXVPN_UPDATE_CHANNEL=$env:NEXVPN_UPDATE_CHANNEL"
    }
    flutter @BuildArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }
} finally {
    Pop-Location
}

$ReleaseDir = Join-Path $Root "app\build\windows\x64\runner\Release"
Copy-Item (Join-Path $Root "core\bin\singbox-core.exe") (Join-Path $ReleaseDir "singbox-core.exe") -Force
Write-Host "Copied singbox-core.exe to $ReleaseDir"

if ($Installer) {
    $Iscc = Get-Command "iscc" -ErrorAction SilentlyContinue
    if (-not $Iscc) {
        $candidates = @(
            "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
            "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\InnoSetup6\ISCC.exe"
        )
        $Iscc = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    } else {
        $Iscc = $Iscc.Source
    }
    if (-not $Iscc) { throw "Inno Setup 6 (ISCC.exe) not found; install it or build without -Installer" }
    & $Iscc (Join-Path $Root "installer\windows\installer.iss")
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }
    Write-Host "Installer written to dist\"
}
