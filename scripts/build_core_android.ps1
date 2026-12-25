# Builds the single Android AAR required by the Flutter Android app:
#   app/android/app/libs/nexvpn-core.aar
#     - io.nekohasekai.mobile.*  (in-memory sing-box VpnService core + probe)
#
# Running our own trimmed adapter.PlatformInterface wrapper instead of
# experimental/libbox ensures zero configuration.json snapshots are ever
# written to disk, drops gRPC/command.sock, and avoids -checklinkname=0.
#
# Requirements: Go, Android SDK (ANDROID_HOME), NDK 28.x, JDK 21.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build_core_android.ps1
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Libs = Join-Path $Root "app\android\app\libs"
New-Item -ItemType Directory -Force -Path $Libs | Out-Null

# Remove legacy split AAR and gomobile sources jars if present.
foreach ($stale in @("libbox.aar", "libbox-sources.jar", "nexvpn-core-sources.jar")) {
    $path = Join-Path $Libs $stale
    if (Test-Path $path) { Remove-Item $path -Force }
}

$GoPath = (go env GOPATH).Trim()
$GoBin = Join-Path $GoPath "bin"
if ($env:PATH -notlike "*$GoBin*") {
    $env:PATH = "$GoBin;$env:PATH"
}

if (-not $env:ANDROID_HOME -and $env:ANDROID_SDK_ROOT) {
    $env:ANDROID_HOME = $env:ANDROID_SDK_ROOT
}
if (-not $env:ANDROID_HOME) {
    throw "ANDROID_HOME is not set"
}
if (-not $env:ANDROID_NDK_HOME) {
    $ndkRoot = Join-Path $env:ANDROID_HOME "ndk"
    $latestNdk = Get-ChildItem $ndkRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
    if ($latestNdk) {
        $env:ANDROID_NDK_HOME = $latestNdk.FullName
    }
}
Write-Host "ANDROID_HOME=$env:ANDROID_HOME"
Write-Host "ANDROID_NDK_HOME=$env:ANDROID_NDK_HOME"

if (-not (Get-Command gomobile -ErrorAction SilentlyContinue)) {
    Write-Host "==> installing gomobile"
    $env:GOFLAGS = ""
    go install golang.org/x/mobile/cmd/gomobile@latest
    if ($LASTEXITCODE -ne 0) { throw "gomobile install failed" }
}
if (-not (Get-Command gobind -ErrorAction SilentlyContinue)) {
    Write-Host "==> installing gobind"
    $env:GOFLAGS = ""
    go install golang.org/x/mobile/cmd/gobind@latest
    if ($LASTEXITCODE -ne 0) { throw "gobind install failed" }
}

Push-Location (Join-Path $Root "core")
try {
    $env:GOFLAGS = ""
    Write-Host "==> ensuring golang.org/x/mobile/bind in core module"
    go get golang.org/x/mobile/bind@latest
    if ($LASTEXITCODE -ne 0) { throw "go get golang.org/x/mobile/bind failed" }

    Write-Host "==> gomobile bind nexvpn-core.aar (in-memory mobile package)"
    gomobile bind `
        -target=android `
        -androidapi 24 `
        -tags "with_gvisor" `
        -ldflags "-s -w" `
        -javapkg io.nekohasekai `
        -o (Join-Path $Libs "nexvpn-core.aar") `
        ./mobile
    if ($LASTEXITCODE -ne 0) { throw "gomobile bind nexvpn-core.aar failed" }
} finally {
    Pop-Location
}

$srcJar = Join-Path $Libs "nexvpn-core-sources.jar"
if (Test-Path $srcJar) { Remove-Item $srcJar -Force }
$item = Get-Item (Join-Path $Libs "nexvpn-core.aar")
$sizeMB = [math]::Round($item.Length / 1MB, 1)
$hash = (Get-FileHash $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "$hash  nexvpn-core.aar ($sizeMB MB)"
Write-Host "AAR written to $Libs"
