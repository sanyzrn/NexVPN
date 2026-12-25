#!/usr/bin/env bash
# Builds the Android release APK. Generates the AARs first if they are missing.
# Usage: scripts/build_android.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBS="$ROOT/app/android/app/libs"

if [ ! -f "$LIBS/libbox.aar" ] || [ ! -f "$LIBS/nexvpn-core.aar" ]; then
    "$ROOT/scripts/build_core_android.sh"
fi

cd "$ROOT/app"
flutter pub get
flutter gen-l10n
flutter analyze
flutter build apk --release
echo "APK: $ROOT/app/build/app/outputs/flutter-apk/app-release.apk"
