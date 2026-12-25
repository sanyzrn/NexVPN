#!/usr/bin/env bash
# Builds the single combined Android AAR required by the Flutter Android app:
#   app/android/app/libs/nexvpn-core.aar
#     - io.nekohasekai.libbox.*  (sing-box experimental/libbox VpnService core)
#     - io.nekohasekai.mobile.*  (NexVPN proxy-path probe & config helpers)
#
# Combining both packages into a single gomobile bind avoids duplicate go.Seq
# classes and duplicate libgojni.so runtimes inside the APK.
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

echo "==> gomobile bind combined nexvpn-core.aar (libbox + mobile)"
gomobile bind \
    -target=android \
    -androidapi 24 \
    -tags "with_gvisor" \
    -ldflags "-s -w -checklinkname=0" \
    -javapkg io.nekohasekai \
    -o "$LIBS/nexvpn-core.aar" \
    github.com/sagernet/sing-box/experimental/libbox \
    ./mobile

sha256sum "$LIBS/nexvpn-core.aar"
echo "AAR written to $LIBS"
