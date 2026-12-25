#!/usr/bin/env bash
# Builds the single Android AAR required by the Flutter Android app:
#   app/android/app/libs/nexvpn-core.aar
#     - io.nekohasekai.mobile.*  (in-memory sing-box VpnService core + probe)
#
# Running our own trimmed adapter.PlatformInterface wrapper instead of
# experimental/libbox ensures zero configuration.json snapshots are ever
# written to disk, drops gRPC/command.sock, and avoids -checklinkname=0.
#
# Requirements: Go, Android SDK (ANDROID_HOME), NDK 28.x, JDK 21.
# Usage: scripts/build_core_android.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBS="$ROOT/app/android/app/libs"
mkdir -p "$LIBS"
rm -f "$LIBS/libbox.aar" "$LIBS/libbox-sources.jar" "$LIBS/nexvpn-core-sources.jar"

export PATH="$(go env GOPATH)/bin:$PATH"

if ! command -v gomobile >/dev/null 2>&1; then
    echo "==> installing gomobile"
    GOFLAGS= go install golang.org/x/mobile/cmd/gomobile@latest
fi
if ! command -v gobind >/dev/null 2>&1; then
    echo "==> installing gobind"
    GOFLAGS= go install golang.org/x/mobile/cmd/gobind@latest
fi

cd "$ROOT/core"
go get golang.org/x/mobile/bind@latest

echo "==> gomobile bind nexvpn-core.aar (in-memory mobile package)"
gomobile bind \
    -target=android \
    -androidapi 24 \
    -tags "with_gvisor" \
    -ldflags "-s -w" \
    -javapkg io.nekohasekai \
    -o "$LIBS/nexvpn-core.aar" \
    ./mobile

rm -f "$LIBS/nexvpn-core-sources.jar"
sha256sum "$LIBS/nexvpn-core.aar"
echo "AAR written to $LIBS"
