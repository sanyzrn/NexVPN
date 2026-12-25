# Builds the Android release APK on Windows. Generates AARs first if missing.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build_android.ps1
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Libs = Join-Path $Root "app\android\app\libs"

if (-not (Test-Path (Join-Path $Libs "nexvpn-core.aar"))) {
    & (Join-Path $PSScriptRoot "build_core_android.ps1")
    if ($LASTEXITCODE -ne 0) { throw "core android build failed" }
}

Push-Location (Join-Path $Root "app")
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }
    flutter gen-l10n
    if ($LASTEXITCODE -ne 0) { throw "flutter gen-l10n failed" }
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed" }
    $BuildArgs = @("build", "apk", "--release")
    if ($env:NEXVPN_UPDATE_PUBLIC_KEY) {
        $BuildArgs += "--dart-define=NEXVPN_UPDATE_PUBLIC_KEY=$env:NEXVPN_UPDATE_PUBLIC_KEY"
    }
    if ($env:NEXVPN_UPDATE_CHANNEL) {
        $BuildArgs += "--dart-define=NEXVPN_UPDATE_CHANNEL=$env:NEXVPN_UPDATE_CHANNEL"
    }
    flutter @BuildArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed" }
} finally {
    Pop-Location
}

$Apk = Join-Path $Root "app\build\app\outputs\flutter-apk\app-release.apk"
Write-Host "APK: $Apk"
Get-FileHash $Apk -Algorithm SHA256 | ForEach-Object { "SHA256: $($_.Hash.ToLowerInvariant())" }
