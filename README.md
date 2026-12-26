# NexVPN

<img src="app/assets/icons/nexvpn_mark.png" width="112" alt="NexVPN ribbon logo">

Independent VPN client for Windows and Android (Flutter UI + trimmed
`SagerNet/sing-box` Go core) with two selectable providers:

- **Windscribe HTTPS Proxy** (the HTTPS `CONNECT` proxy used by the official
  Windscribe browser extension, ports 443/9443 with Basic proxy credentials).
- **Firefox IP Protection** (Mozilla FxA OAuth login, Guardian account
  activation/quota, Remote Settings server list, and HTTPS `CONNECT` on port
  2499/443 with a short-lived Guardian ProxyPass bearer JWT).

The provider architecture is extensible: each provider supplies its own
authentication/account lifecycle, server catalog, credential issuance, port
policy, and sing-box config builder while sharing the tunnel state machine,
latency probing, autopilot, cache, and platform engines.

> Unofficial project. Not affiliated with Windscribe, SagerNet, Mozilla or
> Firefox.
> Licensed under GPL-3.0-or-later. See `THIRD_PARTY_NOTICES.md`.

## Connection workflow

Use Accounts to sign in independently to each service. Servers combines unlocked
locations, with stars scoped to the account and service. Hold the ribbon on
Connect to start or stop. A pending attempt can be cancelled with a tap.
Fastest Switch compares fresh proxy RTT samples and rechecks the candidate
and live path before staging a change. RTT measures latency, not bandwidth.
Auto-switch remains a separate recovery policy for a failing path.

The chart and Android notification measure payload bytes through the active
proxy slot, including proxied DNS and active path checks. Direct LAN traffic,
preflight checks and TLS framing are outside this meter. Totals follow the
tunnel lifetime across verified reloads and may differ from provider billing.

## Visual identity

The ribbon artwork is shared across the in-app header, Windows application/installer
and tray, Android legacy/adaptive/themed launcher icons, Android splash and the
monochrome VPN notification icon. Brand colours sampled from the artwork are
gold `#FDC525`, amber `#FBB723`, orange `#F69021`, vermilion `#E94622`,
red `#CA1520` and deep red `#9A1221`. Light-mode controls use a darker
orange for contrast; green is reserved for positive connection/health indicators.
The checked-in raster and ICO assets can be regenerated from
`app/assets/icons/nexvpn_mark.svg` with `python scripts/generate_brand_assets.py`
(Inkscape and Pillow required). The HTML reference carries the same brand.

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
subnets if WinTUN reports an address collision. Only RFC 1918 and shared IPv4\nspace are eligible. Exhaustion stops startup. Windows also picks a fresh\nIPv6 ULA subnet checked against local adapters. After startup it accepts
commands:

```
probe [host] [timeoutMs]
probe_diag [host] [timeoutMs]
traffic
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
`start`, `stop`, `probe` with optional `detailed` phase breakdown,
`probeHosts` for zero-TUN latency sweeps) and an EventChannel
(`com.nexvpn/tunnel_events`) for lifecycle, TUN selection, network-change,
and revocation updates:

- `app/android/app/src/main/kotlin/com/nexvpn/nexvpn/ProxyVpnService.kt`:
  `VpnService` backed by NexVPN's in-memory `core/mobile` sing-box bridge
  (`adapter.PlatformInterface`). Configuration JSON and proxy credentials stay
  strictly in memory — no `configuration.json` snapshot is written to disk.
  It monitors the underlying non-VPN network via
  `ConnectivityManager.NetworkCallback`, waits for interface registration
  before signaling tunnel start, emits redacted lifecycle stage events,
  excludes the app's own package so proxy sockets and probes never loop back
  into the TUN, and uses a foreground notification.
- `MainActivity.kt` / `TunnelBridge.kt`: VPN consent, MethodChannel +
  EventChannel, and probe helpers via `nexvpn-core.aar`
  (`io.nekohasekai.mobile.Mobile`).
- Manifest: `allowBackup=false`, cleartext off, VPN service permission,
  foreground-service type `specialUse` (Android 14+).
- `scripts/build_core_android.ps1` (Windows) and `scripts/build_core_android.sh`
  (Linux/macOS) generate `app/android/app/libs/nexvpn-core.aar` from
  `core/mobile`.
- `scripts/build_android.ps1` / `scripts/build_android.sh` build the APK.

## Windscribe API & session resilience

- Uses Windscribe's official public primary/backup domains
  (`windscribe.com`, `totallyacdn.com`) keeping API and asset hosts separate.
- When static domains fail with transport/DNS/TLS errors, performs bounded
  strict-TLS DNS-over-HTTPS TXT discovery of
  `dynamic-api-host.windscribe.com` (verified from
  `Windscribe/browser-extension-mv3/src/api/doh.ts`), strictly validates the
  returned FQDN, and caches the working domain in memory with a TTL.
- Strict TLS validation is always enforced; redirects are rejected; non-idempotent
  POSTs only fail over on pre-transmission errors (`connectionError`,
  `connectionTimeout`, `badCertificate`).
- Valid sessions are persisted in OS secure storage (`FlutterSecureStorage`)
  and server catalogs are cached per account (`accountKey` SHA-256 prefix) so
  offline restarts, ISP switches, and failed refreshes never clear valid data.
  Genuine session invalidation/expiration (`701`/`704`), account suspension
  (`706`), and explicit sign-out clear stored secrets and account cache.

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

### Firefox IP Protection live checks

1. [ ] Sign in with a real Firefox account, including email 2FA, and sign out.
2. [ ] Verify active, exhausted-quota, and suspended/no-subscription account states.
3. [ ] Connect on default port 2499 and on a 443 node from a mixed-port catalog.
4. [ ] Confirm Autopilot probes mixed-port nodes on their own ports and picks a reachable server.
5. [ ] Confirm Auto-switch finds a mixed-port replacement and reloads on its port.
6. [ ] Verify bearer JWT refresh on expiry and single credential refresh after `407`.
7. [ ] Long session: keep the app open past token expiry, switch server, reconnect; FxA token rotation must persist.
8. [ ] Same checks on Android; sign out clears `ff_*` session, credentials, and cached servers.

See [`docs/live-testing.md`](docs/live-testing.md) for the coordinated
Windscribe + Firefox test plan, Windows TUN safety checks, and evidence rules.

## CI

The **NexVPN CI** check requires Go verification, Flutter analysis/tests,
Windows packaging and Android packaging. To enforce it, an administrator
can import [the branch ruleset](docs/main-ci.ruleset.json) in repository
Settings → Rules → Rulesets, or add this check to the existing main rule.
Only main is targeted. Tag and signing workflows remain separate.
Check that the rule is active before relying on merge enforcement.

## Signed test releases and in-app updates

Ordinary CI builds remain development artifacts. Do not distribute those APKs as
updates: their debug certificate is not the stable NexVPN release certificate.
The first stable-signed install may require uninstalling the old debug APK.

One-time setup, on the repository owner's Windows computer (JDK keytool, OpenSSL,
and authenticated GitHub CLI required):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\setup_release_signing.ps1
```

Use a strong dedicated password and retain it separately in a password manager.
The encrypted Android PKCS12 and encrypted Ed25519 update key are stored outside
the clone under `%LOCALAPPDATA%\NexVPN\Signing`; retain an offline copy of both.
Never commit or send these private keys or passwords. The setup script refuses to
replace an existing identity, uploads encrypted material to the `android-signing`
protected environment using stdin, and records only public verification values as
repository variables. The environment allows only `main` and requires owner review.

Run **Prepare signed NexVPN draft release** manually on main after review.
The workflow builds and tests both platforms without private keys, then the owner
approves signing. It verifies the Android certificate fingerprint and package/version,
creates an Ed25519-signed update manifest containing both asset sizes and SHA-256
digests, and creates a GitHub draft release. It never publishes it. Draft releases
are not accessible through the normal updater; manually publish only after testing
and review. A published prerelease in a public repository is publicly visible.

The Windows installer is not Authenticode-signed: the in-app updater authenticates
its bytes using the pinned update verification key and signed manifest. For a
first manually downloaded installer, verify the source and signature manifest
before running it. Do not disable SmartScreen or certificate checks.
