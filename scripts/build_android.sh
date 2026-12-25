#!/usr/bin/env bash
# Builds the Android release APK. Generates the AARs first if they are missing.
# Usage: scripts/build_android.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBS="$ROOT/app/android/app/libs"

if [ ! -f "$LIBS/nexvpn-core.aar" ]; then
    bash "$ROOT/scripts/build_core_android.sh"
fi

cd "$ROOT/app"
flutter pub get
flutter gen-l10n
flutter analyze
defines=()
if [[ -n "${NEXVPN_UPDATE_PUBLIC_KEY:-}" ]]; then
    defines+=("--dart-define=NEXVPN_UPDATE_PUBLIC_KEY=$NEXVPN_UPDATE_PUBLIC_KEY")
fi
if [[ -n "${NEXVPN_UPDATE_CHANNEL:-}" ]]; then
    defines+=("--dart-define=NEXVPN_UPDATE_CHANNEL=$NEXVPN_UPDATE_CHANNEL")
fi
flutter build apk --release "${defines[@]}"
echo "APK: $ROOT/app/build/app/outputs/flutter-apk/app-release.apk"
