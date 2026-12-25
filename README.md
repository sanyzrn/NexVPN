# NexVPN

Independent VPN client for Windows and Android (Flutter UI + trimmed
`SagerNet/sing-box` Go core). Version 1 implements only the **Windscribe
HTTPS Proxy** mode (the HTTPS `CONNECT` proxy used by the official
Windscribe browser extension).

> Unofficial project. Not affiliated with Windscribe or SagerNet.
> Licensed under GPL-3.0-or-later. See `THIRD_PARTY_NOTICES.md`.

## Layout

```
core/     Trimmed Go core (sing-box v1.14.4): ValidateConfig, ProbeProxy, singbox-core.exe, gomobile wrapper
app/      Flutter app (Android + Windows)
scripts/  Reproducible build scripts
installer/ Windows installer script (Inno Setup)
```

## Requirements

- Flutter 3.47.x (Dart >= 3.10), Go 1.26/1.27, Android SDK 36 + NDK 28.x, JDK 21
- Windows: Visual Studio 2022+ C++ tools. **No separate `wintun.dll` is
  needed**: sing-tun embeds and extracts it inside `singbox-core.exe`.
- Android native build: `gomobile` (`scripts/build_core_android.sh` installs it).

## Build and test

```powershell
# Windows: core tests + exe, Flutter analyze/tests, release build, core copied beside exe
powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1
# Optional Inno Setup installer (needs Inno Setup 6, ISCC on PATH or default path)
powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1 -Installer
```

Manual steps equivalent:

```bash
cd core
go test ./...
go build -tags "with_gvisor" -ldflags "-s -w" -o bin/singbox-core.exe ./cmd/singbox-core

cd ../app
flutter pub get
flutter gen-l10n
flutter analyze
flutter test
flutter build windows --release
# then copy core/bin/singbox-core.exe next to app/build/windows/x64/runner/Release/nexvpn.exe
```

If `sum.golang.org` is blocked on your network, set `GOSUMDB=off` for Go
commands. `NEXVPN_CORE_PATH` can point to a custom `singbox-core.exe` at
runtime; otherwise the app looks next to the exe, then in `core/bin/`.

## Running the Windows core manually

`singbox-core.exe` reads the sing-box JSON config as the first line on
stdin, then accepts commands:

```
probe [host] [timeoutMs]
stop
```

It must run with Administrator rights so WinTUN can create the interface
and change routes. Start it from an elevated shell, or run NexVPN from an
elevated shell. Without elevation it prints
`{"event":"error","code":"admin_required",...}` and exits with code 2
(the app shows a clear "run as administrator" error; no UAC relaunch is
attempted yet).

Output events are JSON lines on stdout (`status`, `probe`, `error`).

## Android

The Flutter Android side is complete (MethodChannel `com.nexvpn/tunnel`:
`start`, `stop`, `probe`). Native pieces:

- `app/android/app/src/main/kotlin/com/nexvpn/nexvpn/ProxyVpnService.kt`:
  `VpnService` + libbox v1.14.4 `CommandServer`, foreground notification,
  excludes the app's own package from the tunnel so the core's proxy sockets
  and the Dart probe never loop back into the TUN.
- `MainActivity.kt` / `TunnelBridge.kt`: VPN consent, MethodChannel, probe via
  the `nexvpn-core.aar` helper (`ProbeProxyJSON`).
- Manifest: `allowBackup=false`, cleartext off, VPN service permission,
  foreground-service type `specialUse` (Android 14+).
- `scripts/build_core_android.sh` generates `app/android/app/libs/libbox.aar`
  and `nexvpn-core.aar` with gomobile; `scripts/build_android.sh` builds the
  APK.

**Status: unverified.** The AARs have not been generated and the Kotlin
bridge has not been compiled or run on a device in this environment. The
libbox v1.14.4 Java/Kotlin names used in `ProxyVpnService.kt` follow the
Go source (`experimental/libbox/platform.go`, `command_server.go`, `tun.go`);
adjust getter/iterator names if `gomobile bind` generates different ones.

## Windscribe API notes (verified against the live API)

- `POST /AuthToken/login?platform=chrome&time=..&client_auth_hash=md5(...)`
  with a fake account returned `success: 1`, `token`, `token_sig` and a
  `captcha` object (`background` + `slider` Base64 PNGs, `top`, `type`).
- `GET https://assets.windscribe.com/serverlist/chrome/0/0` returned real
  server data (`id`, `name`, `country_code`, `groups` with `hosts`).
- CAPTCHA contract follows the official extension (`CaptchaSlider.tsx`):
  the user drags the piece; `captcha_solution` is the piece X in
  source-image pixels; `captcha_trail` is `{x:[...], y:[...]}` of pointer
  samples in displayed pixels (max 50, equal length). The app never solves
  the challenge itself.

## Live verification checklist (Milestone 1 gate)

Automated tests cover config validation, `ProbeProxy` against a local HTTPS
CONNECT proxy (`ok` + `407` + timeout), URL/hash/signature vectors, API error
mapping, captcha drag flow, and all Flutter unit/widget tests. The following
items need a real Windscribe account, an elevated shell (Windows) and/or a
device (Android), so they are **not yet verified**:

1. [ ] Sign in with a real Windscribe account (no 2FA).
2. [ ] Sign in with 2FA enabled (code prompt appears and succeeds).
3. [ ] User-operated CAPTCHA puzzle appears when Windscribe requests it and is accepted by `POST /Session`.
4. [ ] Server list loads, Pro locations are locked for free accounts.
5. [ ] Connect on Windows (elevated): tunnel active, `ProbeProxy` reports `ok` with RTT.
6. [ ] External IP changes in a separate browser (through proxy).
7. [ ] DNS resolves through the tunnel; UDP/QUIC falls back to TCP.
8. [ ] Server switch works (connected -> switching -> connected).
9. [ ] Wrong proxy credentials fail cleanly (`407` recovery re-fetches credentials once).
10. [ ] Disconnect restores routes cleanly.
11. [ ] Same checks on Android with `ProxyVpnService` (build AARs + APK first).
12. [ ] Sign out stops tunnel and clears stored session/credentials.

## CI

`.github/workflows/build.yml` has a Windows job (core + Flutter + release
artifact) and an Android job (AARs + APK). The Android job is untested and
should be treated as unverified until run.
