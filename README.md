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
stdin, automatically selects a collision-free IPv4 `/30` TUN address
checking live Windows network adapters (including WSL/Hyper-V/VPNs) and the
IPv4 routing table (`GetIpForwardTable`), and retries up to 5 candidate
subnets if WinTUN reports an address collision. After startup it accepts
commands:

```
probe [host] [timeoutMs]
probe_diag [host] [timeoutMs]
stop
```

`probe` performs an authoritative TLS + HTTP HEAD check strictly through the
`proxy` outbound, measuring cold `establish_ms`, `target_tls_ms`, `http_ms`,
and (when keep-alive is supported) a warm second HEAD `warm_rtt_ms`.
`probe_diag` adds per-phase timings (`dns_ms`, `tcp_ms`, `proxy_tls_ms`,
`proxy_auth_ms`).

It must run with Administrator rights so WinTUN can create the interface
and change routes. Start it from an elevated shell, or run NexVPN from an
elevated shell. Without elevation it prints
`{"event":"error","code":"admin_required",...}` and exits with code 2
(the app shows a clear "run as administrator" error; no UAC relaunch is
attempted yet).

Output events are JSON lines on stdout (`status`, `probe`, `error`).

## Android

The Flutter Android side uses a MethodChannel (`com.nexvpn/tunnel`:
`start`, `stop`, `probe` with optional `detailed` phase breakdown) and an
EventChannel (`com.nexvpn/tunnel_events`) for lifecycle/revocation updates:

- `app/android/app/src/main/kotlin/com/nexvpn/nexvpn/ProxyVpnService.kt`:
  `VpnService` + libbox v1.14.4 `CommandServer`, initializes `Libbox.setup()`
  in `noBackupFilesDir`, deletes libbox's transient `configuration.json`
  snapshot immediately after starting and on shutdown, monitors default
  network changes via `ConnectivityManager.NetworkCallback`, foreground
  notification, and excludes the app's own package from the tunnel so the
  core's proxy sockets and probe never loop back into the TUN.
- `MainActivity.kt` / `TunnelBridge.kt`: VPN consent, MethodChannel +
  EventChannel, and probe via the combined `nexvpn-core.aar` helper
  (`io.nekohasekai.mobile.Mobile.probeProxyJSON` / `probeProxyDetailedJSON`).
- Manifest: `allowBackup=false`, cleartext off, VPN service permission,
  foreground-service type `specialUse` (Android 14+).
- `scripts/build_core_android.ps1` (Windows) and `scripts/build_core_android.sh`
  (Linux/macOS) generate a **single combined**
  `app/android/app/libs/nexvpn-core.aar` containing both
  `io.nekohasekai.libbox.*` and `io.nekohasekai.mobile.*` (avoids duplicate
  `go.Seq` classes and duplicate `libgojni.so` runtimes). Passes
  `-checklinkname=0` for sing-box's `pidfd_android.go` linkname workaround.
- `scripts/build_android.ps1` / `scripts/build_android.sh` build the APK.

**Status:** Combined AAR (`nexvpn-core.aar`), Kotlin bridge, and release APK
(`app/build/app/outputs/flutter-apk/app-release.apk`) build cleanly. Live
Windscribe VPN tunnel connectivity on a physical Android device still requires
device-level verification.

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
