#!/usr/bin/env bash
# Builds the Android AARs required by the Flutter Android app:
#   app/android/app/libs/libbox.aar         sing-box experimental/libbox
#   app/android/app/libs/nexvpn-core.aar   NexVPN probe/validation helper
#
# Requirements: Go, Android SDK (ANDROID_HOME), NDK 28.x, JDK 21.
# Usage: scripts/build_core_android.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBS="$ROOT/app/android/app/libs"
mkdir -p "$LIBS"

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

# gomobile bind needs the x/mobile bind package available to the module.
go get golang.org/x/mobile/bind@latest

echo "==> gomobile bind libbox.aar"
gomobile bind \
    -target=android \
    -androidapi 24 \
    -tags "with_gvisor" \
    -ldflags "-s -w" \
    -javapkg io.nekohasekai \
    -o "$LIBS/libbox.aar" \
    github.com/sagernet/sing-box/experimental/libbox

echo "==> gomobile bind nexvpn-core.aar"
gomobile bind \
    -target=android \
    -androidapi 24 \
    -tags "with_gvisor" \
    -ldflags "-s -w" \
    -javapkg com.nexvpn \
    -o "$LIBS/nexvpn-core.aar" \
    ./mobile

sha256sum "$LIBS/libbox.aar" "$LIBS/nexvpn-core.aar"
echo "AARs written to $LIBS"
