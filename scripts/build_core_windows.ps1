# Builds and tests the trimmed sing-box Windows core.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build_core_windows.ps1
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Push-Location (Join-Path $Root "core")
try {
    $env:CGO_ENABLED = "0"
    Write-Host "==> go test ./..."
    go test ./...
    if ($LASTEXITCODE -ne 0) { throw "go test failed" }
    New-Item -ItemType Directory -Force -Path bin | Out-Null
    Write-Host "==> go build singbox-core.exe"
    go build -tags "with_gvisor" -ldflags "-s -w" -o bin/singbox-core.exe ./cmd/singbox-core
    if ($LASTEXITCODE -ne 0) { throw "go build failed" }
    $hash = (Get-FileHash bin/singbox-core.exe -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Host "singbox-core.exe built"
    Write-Host "SHA256: $hash"
    Write-Host "Note: wintun.dll is embedded in the binary by sing-tun."
} finally {
    Pop-Location
}
