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

- Flutter 3.47.x (Dart >= 3.10), Go 1.26/1.27, Android SDK 36 + NDK, JDK 21
- Windows: Visual Studio 2022+ C++ tools, WinTUN `wintun.dll` next to `singbox-core.exe`

## Build and test

```bash
# Go core
cd core
go test ./...
go build -tags "with_gvisor" -o bin/singbox-core.exe ./cmd/singbox-core

# Flutter app
cd app
flutter pub get
flutter analyze
flutter test
flutter build windows --release
```

## Running the Windows core manually

`singbox-core.exe` reads the sing-box JSON config as the first line on
stdin, then accepts commands:

```
probe [host] [timeoutMs]
stop
```

It must run with Administrator rights so WinTUN can create the interface
and change routes. Start it from an elevated shell, or run NexVPN from an
elevated shell.

Output events are JSON lines on stdout (`status`, `probe`, `error`).

## Live verification checklist (Milestone 1 gate)

Automated tests cover config validation, `ProbeProxy` against a local HTTPS
CONNECT proxy (`ok` + `407`), and all Dart unit/widget tests. The following
items need a real Windscribe account and a live network, so they are **not
yet verified**:

1. [ ] Sign in with a real Windscribe account (no 2FA).
2. [ ] Sign in with 2FA enabled (code prompt appears and succeeds).
3. [ ] User-operated CAPTCHA slider appears when Windscribe requests it and solves the challenge.
4. [ ] Server list loads, Pro locations are locked for free accounts.
5. [ ] Connect on Windows (elevated): tunnel active, `ProbeProxy` reports `ok` with RTT.
6. [ ] External IP changes in a separate browser (through proxy).
7. [ ] DNS resolves through the tunnel; UDP/QUIC falls back to TCP.
8. [ ] Server switch works (connected -> switching -> connected).
9. [ ] Wrong proxy credentials fail cleanly (`407` recovery re-fetches credentials once).
10. [ ] Disconnect restores routes cleanly.
11. [ ] Same checks on Android with `ProxyVpnService`.
12. [ ] Sign out stops tunnel and clears stored session/credentials.
