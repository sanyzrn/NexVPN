# Implementation Prompt: Independent Cross-Platform VPN Client (Flutter + Trimmed `sing-box`) — v1 Windscribe HTTPS Proxy

Use this prompt directly with an AI coding agent in an empty repository directory. The technical details below are a starting specification based on `SagerNet/sing-box` and `Windscribe/browser-extension-mv3`. Verify the pinned versions, API contracts, and permitted authentication flow against current upstream source before implementation; treat live service compatibility as unverified until demonstrated.

---

## 1. Role, Objective, and Hard Constraints

You are a senior cross-platform systems and Flutter engineer. Build a lightweight, independent, production-quality VPN client from scratch for **Android** and **Windows** using **Flutter** for the UI/application layer and a **trimmed `SagerNet/sing-box` Go core** for the networking/tunneling layer.

### Version 1 Scope (Strict)
- **Implement ONLY:** Windscribe HTTPS Proxy connectivity (equivalent to the HTTPS `CONNECT` proxy used by the official Windscribe browser extension).
- **Do NOT implement in v1:** Full Windscribe VPN (WireGuard, OpenVPN, IKEv2, Stealth, WStunnel), Firefox IP Protection (MASQUE/Guardian), or any other VPN provider.
- **Extensibility without overengineering:** Define clean, minimal interfaces (`VpnProvider`, `AuthSession`, `ServerNode`, `TunnelEngine`) so future providers and protocols can be added as new modules without refactoring the UI, state machine, or OS bridges. Do not add speculative plugin registries, rule editors, or unused protocol abstractions.

### Non-Negotiable Engineering Rules
1. **Prove real connectivity first:** Validate real Windscribe login, Base64 `ServerCredentials` decoding, and real tunneled HTTPS traffic through `sing-box` on **Windows and Android** (Milestone 1) *before* building secondary UI polish, Quick Settings Tile, system tray, or installers.
2. **No mocks or fake connectivity in production code:** All authentication, server listing, proxy credential retrieval, connectivity probing, and tunneling must execute against real Windscribe endpoints and a real `sing-box` core. Mocks are permitted **only** inside `test/`.
3. **No private services or third-party telemetry:** Do not integrate Firebase, Sentry, Crashlytics, Google Play Services, private proxy backends, or proprietary SDKs.
4. **License awareness:** `SagerNet/sing-box` is licensed under `GPL-3.0-or-later` (with a trademark/no-name-association clause). Include a `LICENSE` file (`GPL-3.0-or-later`) and `THIRD_PARTY_NOTICES.md` attributing `SagerNet/sing-box` and referencing Windscribe's MIT-licensed `browser-extension-mv3` API specification. Do not imply official affiliation with Windscribe or SagerNet.

---

## 2. Target Architecture & Repository Layout

Organize the repository as a clean monorepo separating the trimmed Go core, Flutter application, platform bridges, and packaging scripts:

```text
.
├── core/                           # Trimmed Go wrapper around SagerNet/sing-box v1.14.4
│   ├── go.mod
│   ├── go.sum
│   ├── cmd/
│   │   └── singbox-core/           # Windows standalone core binary (stdin-fed JSON config)
│   │       └── main.go
│   ├── mobile/                     # Android gomobile wrapper over libbox + ProbeProxy
│   │   └── mobile.go
│   └── internal/
│       └── runner/                 # Box lifecycle, ValidateConfig, ProbeProxy via outbound
├── app/                            # Flutter application (Android + Windows)
│   ├── pubspec.yaml
│   ├── l10n.yaml
│   ├── lib/
│   │   ├── main.dart
│   │   ├── app.dart                # Theme, MaterialApp, locale/RTL wiring
│   │   ├── l10n/
│   │   │   ├── app_en.arb          # English strings
│   │   │   └── app_fa.arb          # Persian strings (native RTL)
│   │   ├── core/
│   │   │   ├── domain/             # Minimal provider-agnostic interfaces
│   │   │   │   ├── vpn_provider.dart
│   │   │   │   ├── tunnel_engine.dart
│   │   │   │   ├── server_node.dart
│   │   │   │   ├── connection_state.dart
│   │   │   │   └── app_error.dart
│   │   │   ├── config/
│   │   │   │   └── singbox_config_builder.dart
│   │   │   ├── storage/
│   │   │   │   └── secure_credential_store.dart
│   │   │   └── logging/
│   │   │       └── redacted_logger.dart
│   │   ├── providers/
│   │   │   └── windscribe/         # Self-contained Windscribe HTTPS Proxy provider
│   │   │       ├── windscribe_constants.dart
│   │   │       ├── windscribe_api_client.dart
│   │   │       ├── windscribe_models.dart
│   │   │       ├── windscribe_provider.dart
│   │   │       └── windscribe_error_mapper.dart
│   │   ├── engine/
│   │   │   ├── android_tunnel_engine.dart
│   │   │   ├── windows_tunnel_engine.dart
│   │   │   └── tunnel_controller.dart   # Finite state machine, proxy probe, 407 recovery
│   │   ├── features/
│   │   │   ├── auth/               # Login, 2FA, Captcha slider modal
│   │   │   ├── home/               # Connection toggle, active node, quota, live status
│   │   │   ├── servers/            # Searchable server list, Best Location
│   │   │   └── settings/           # Theme, EN/FA language, redacted logs, logout
│   │   └── theme/
│   │       └── app_theme.dart      # Light & Dark Material 3 themes + bundled Vazirmatn font
│   ├── android/                    # Kotlin VpnService + libbox PlatformInterface + QS Tile
│   ├── windows/                    # C++ runner + Windows elevation/tray integration
│   ├── assets/fonts/               # Bundled Vazirmatn (.ttf) for Persian RTL
│   └── test/                       # Unit + Widget tests
├── installer/
│   └── windows/
│       └── installer.iss           # Inno Setup script (Milestone 4)
├── scripts/
│   ├── build_core_android.sh       # Builds Android AAR via gomobile (-tags "with_gvisor")
│   ├── build_core_windows.ps1      # Builds singbox-core.exe + verified wintun.dll
│   ├── build_android.sh            # Builds release APK & AAB
│   └── build_windows.ps1           # Builds Windows release + Inno Setup installer
└── .github/workflows/
    └── build.yml                   # Reproducible CI for core, tests, Android, Windows
```

---

## 3. Toolchains & Compatible Dependency Versions

Pin exact, mutually compatible toolchains and packages for reproducible builds:

| Component | Target Version | Notes |
| :--- | :--- | :--- |
| Flutter SDK | `3.50.x` (min `>=3.47.0`) | Dart SDK `>=3.10.0 <4.0.0` |
| Go Toolchain | `1.26.x` (or `1.27.x`) | Required by `sing-box` `v1.14.4` and `gomobile` |
| `SagerNet/sing-box` | `v1.14.4` (verified stable tag) | Pin exact tag in `core/go.mod` |
| Android SDK / NDK | `compileSdk 36`, `minSdk 24`, JDK 17/21 | Android 7.0+ (`VpnService` + QS Tile) |
| Windows Build Tools | Visual Studio 2022 (C++20), CMake `>=3.20` | Plus Inno Setup 6 for `.exe` installer |

### Minimal `app/pubspec.yaml` Dependencies
Keep dependencies lean and auditable:
- **State management:** `flutter_riverpod: ^3.4.0`
- **Networking (control plane):** `dio: ^5.11.0`
- **Crypto (MD5 / SHA-256):** `crypto: ^3.0.7`
- **Secure storage:** `flutter_secure_storage: ^11.2.0`
- **Non-sensitive prefs:** `shared_preferences: ^2.5.5`
- **Paths & metadata:** `path_provider: ^2.1.6`, `package_info_plus: ^10.2.2`
- **Desktop UX (Windows, Milestone 4):** `window_manager: ^0.5.0`, `tray_manager: ^0.5.3`
- **Localization:** `flutter_localizations` (SDK), `intl: any`
- **Dev/Test:** `flutter_test` (SDK), `flutter_lints: ^6.0.0`

### Minimal `sing-box` Go Build Tags
Compile `sing-box` with **only** the build tag required for v1 TUN + HTTPS `CONNECT` proxy:
- Build tags: `-tags "with_gvisor"`
- Explicitly **exclude** `with_quic`, `with_wireguard`, `with_clash_api`, `with_utls`, `with_acme`, `with_dhcp`, `with_tailscale`, `with_naive` in v1.

---

## 4. Verified Windscribe HTTPS Proxy API Specification (Hardened)

Implement the Windscribe provider in `app/lib/providers/windscribe/` based on the verified protocol in `Windscribe/browser-extension-mv3` (MIT), with explicit transport and domain-validation hardening.

### 4.1 Verified API Hosts and Failover (v1)
Use only explicitly verified Windscribe-operated API and asset hosts. Verify both domains against current official extension source before enabling them:
1. Primary: `windscribe.com`.
2. Static backup: `totallyacdn.com`, only if confirmed as an official endpoint for the requested API.

- Disable dynamic DNS-discovered API domains entirely in v1. Do not fetch, cache, enable, or send credentials/session tokens to DNS-discovered or user-entered API domains. A valid TLS certificate, DNS-over-HTTPS, hostname syntax check, or user confirmation alone does not establish Windscribe ownership. Revisit dynamic discovery only after a separately reviewed cryptographic trust mechanism exists.
- Build requests from a fixed, exact host allowlist (for example `api.windscribe.com` and explicitly verified backup API hosts). Keep API versus asset host permissions separate; never send authentication headers to asset hosts unless the verified contract requires them. Never use wildcard or suffix matching for credential destinations.
- Disable HTTP redirects (`followRedirects: false`, `maxRedirects: 0`); reject 3xx, non-HTTPS, unapproved destinations, malformed URLs, and TLS validation failures. Do not retry login or other non-idempotent operations automatically after ambiguous timeouts; respect rate limits and ask the user to retry safely.
- Use bounded timeouts and retry only eligible transient failures on verified hosts. Do not retry incorrect passwords, account restrictions, 2FA failures, or user cancellation. If no approved host works, report the failure honestly.

URL construction:
- API: `https://api.<verified-domain>/<path>`.
- Server list: `https://assets.<verified-domain>/<path>`.

### 4.2 Query String & Authentication Hashing
- Public client auth constants (verified from `Windscribe/browser-extension-mv3/src/utils/constants.ts`):
  - `CLIENT_AUTH_SECRET = "952b4412f002315aa50751032fcaab03"`
  - `SECRET_KEY_PSY_OP = "if_you_copy_this_you_might_die_a_painful_death"`
- Timestamp: `time = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString()`
- Client auth hash: `client_auth_hash = md5(CLIENT_AUTH_SECRET + time)` (lowercase hex).
- **Unauthenticated endpoints** (`POST AuthToken/login`, `POST Session`):
  - Query string: `?platform=chrome&time=<time>&client_auth_hash=<client_auth_hash>`
  - Header: `Content-Type: application/json` (verify exact acceptance in Milestone 1 live smoke test).
- **Authenticated endpoints** (`GET Session`, `DELETE Session`, `GET ServerCredentials`, `GET BestLocation`):
  - Query string: `?platform=chrome&time=<time>` (omit `client_auth_hash`)
  - Header: `Authorization: Bearer <session_auth_hash>`

### 4.3 Two-Step Login Flow (with 2FA & Captcha Support)
1. **Step 1 — Fetch Login Auth Token:**
   - `POST https://api.<domain>/AuthToken/login?platform=chrome&time=<t>&client_auth_hash=<h>`
   - JSON body: `{"username": "<username>", "password": "<password>"}`
   - Parse `data.token` (`secure_token`) and optional `data.captcha` (`background`, `slider`, `top`).
   - If `data.captcha` is present, support the provider's legitimate, user-operated challenge flow as part of Milestone 1; where the verified contract uses a slider, show it to the user and collect their actual interaction. Never automate, fabricate, or bypass a challenge. If the permitted sign-in flow cannot be demonstrated, stop and report the blocker.
2. **Step 2 — Create Session:**
   - Compute `secure_token_sig = sha256(secure_token + SECRET_KEY_PSY_OP)` (lowercase hex).
   - `POST https://api.<domain>/Session?platform=chrome&time=<t>&client_auth_hash=<h>`
   - JSON body:
     ```json
     {
       "username": "<username>",
       "password": "<password>",
       "session_type_id": 2,
       "secure_token": "<secure_token>",
       "secure_token_sig": "<secure_token_sig>",
       "2fa_code": "<optional_6_digit_code>",
       "captcha_solution": 123,
       "captcha_trail": [0, 2, 5]
     }
     ```
     *(Omit `2fa_code`, `captcha_solution`, and `captcha_trail` keys when null/empty.)*
   - **2FA Handling:** When `POST /Session` returns a 2FA-required or invalid-2FA error, keep username/password in transient memory only, reveal the 2FA code input step, and re-submit without re-typing credentials. Release references to the raw password immediately after success or cancellation; avoid claiming guaranteed zeroization of immutable Dart strings.
   - **Success response (`data`):** Persist `session_auth_hash` in secure storage; store `username`, `is_premium` (`0`/`1`), `status` (`1`=active, `2`=expired/out of data, `3`=banned), `traffic_used`, `traffic_max` (`-1` = unlimited), `loc_hash`, and `alc`.

### 4.4 Proxy Credentials, Server List, Best Location & Session Lifecycle
1. **Proxy Credentials (`GET /ServerCredentials`):**
   - Authenticated request (`Authorization: Bearer <session_auth_hash>`).
   - Response `data`: `{"username": "<base64>", "password": "<base64>"}`.
   - **CRITICAL:** Both `username` and `password` are **Base64-encoded** (verified in `authRequiredHandler.ts`: `atob(username)`, `atob(password)`). Base64-decode both values before passing them to `sing-box`.
2. **Server List (`GET assets.<domain>/serverlist/chrome/<isPro>/<locHash>`):**
   - Uses `assets.<domain>` (`useAssets = true`). Append `?alc=<comma_joined>` if `session.alc` is non-empty.
   - Parse `Location` $\rightarrow$ `DataCenter` (`id`, `city`, `nick`, `pro`, `health`) $\rightarrow$ `Host` (`hostname`, `weight`, `health`).
   - Filter out disabled locations (`status != 1`) or empty `hosts`. Mark `pro == 1` datacenters as locked for free accounts (`is_premium == 0` and not in `alc`).
   - **Host selection:** Use weighted selection favoring `health > 0` and higher `weight`, retaining sibling hosts in the same datacenter as automatic failover candidates.
   - **Proxy port:** `443` (HTTPS `CONNECT`).
3. **Best Location (`GET /BestLocation`):**
   - Authenticated request returning `{dc_id, server_id, hostname, city_name, location_name, country_code, short_name}`.
4. **Session Refresh (`GET /Session`) & Logout (`DELETE /Session`):**
   - Refresh session metadata on startup when `session_auth_hash` exists.
   - On logout: stop tunnel first, call `DELETE /Session` with `{"session_type_id": 2}` and Bearer header (best-effort), then wipe `session_auth_hash` and `ServerCredentials` from secure storage.

### 4.5 Verified API Error Codes to Map Explicitly
Map Windscribe `errorCode` values to typed `AppError` cases with localized English and Persian messages:
- `700`: Could not create user session.
- `701`: Session invalid — stop tunnel, clear stored session, redirect to login.
- `702`: Invalid username or password.
- `703`: Too many consecutive login failures (rate limited).
- `704`: Session expired — stop tunnel, clear stored session, redirect to login.
- `705`: Not available for this connection type.
- `706`: Account suspended.
- `707`: Suspicious network activity / IP temporarily blocked.
- `1337`: Missing auth hash.
- Any 2FA-required / invalid-2FA response from `POST /Session`: transition auth UI to 2FA entry state and surface the error safely.

---

## 5. `sing-box` Configuration & Cross-Platform Engine Integration

### 5.1 Verified `sing-box` `v1.14.4` Config Template (Windscribe HTTPS Proxy)
Generate this exact structure in `SingboxConfigBuilder` (verified against `SagerNet/sing-box` `v1.14.4` `option/simple.go` and `option/tun.go`):

```json
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "dns": {
    "servers": [
      {
        "tag": "remote-dns",
        "type": "https",
        "server": "1.1.1.1",
        "detour": "proxy"
      },
      {
        "tag": "local-dns",
        "type": "https",
        "server": "1.1.1.1",
        "detour": "direct"
      }
    ],
    "rules": [
      {
        "domain": [
          "api.windscribe.com",
          "assets.windscribe.com",
          "api.totallyacdn.com",
          "assets.totallyacdn.com"
        ],
        "server": "local-dns"
      }
    ],
    "final": "remote-dns",
    "strategy": "ipv4_only"
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": ["172.19.0.1/30"],
      "mtu": 1400,
      "auto_route": true,
      "strict_route": true,
      "stack": "gvisor"
    }
  ],
  "outbounds": [
    {
      "type": "http",
      "tag": "proxy",
      "server": "<selected_host.hostname>",
      "server_port": 443,
      "username": "<decoded_server_cred_username>",
      "password": "<decoded_server_cred_password>",
      "tls": {
        "enabled": true,
        "server_name": "<selected_host.hostname>",
        "insecure": false
      }
    },
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "rules": [
      {
        "action": "sniff"
      },
      {
        "protocol": "dns",
        "action": "hijack-dns"
      },
      {
        "network": "udp",
        "action": "reject"
      },
      {
        "ip_is_private": true,
        "outbound": "direct"
      },
      {
        "domain": [
          "api.windscribe.com",
          "assets.windscribe.com",
          "api.totallyacdn.com",
          "assets.totallyacdn.com"
        ],
        "outbound": "direct"
      }
    ],
    "final": "proxy",
    "auto_detect_interface": true
  }
}
```

**Important technical notes:**
- **Explicit UDP rejection after DNS hijack:** Standard HTTPS `CONNECT` proxies tunnel TCP only. Rejecting non-DNS UDP (`{"network": "udp", "action": "reject"}`) immediately forces browsers and apps to fall back from QUIC (UDP/443) to TCP/443 instead of stalling on UDP timeouts.
- **API bypass rule:** Use only the exact verified control-plane hostnames in `dns.rules` and `route.rules` as needed, and keep direct traffic exceptions as narrow as practical. Treat these exact domains as illustrative until verified against the current official source. Verify that resolving the selected proxy hostname does not create a DNS bootstrap loop. Do not add dynamic or user-supplied API domains.
- **Platform TUN difference:** On Android, `sing-box`'s `libbox` delegates interface creation and socket protection to `VpnService` (`PlatformInterface`), whereas on Windows `auto_detect_interface: true` and WinTUN handle routing directly. Validate both generated configs in unit tests via `ValidateConfig`.

### 5.2 Android Integration (`experimental/libbox` + Kotlin `VpnService`)
1. **Reuse `sing-box`'s official `experimental/libbox`:** Do **not** re-implement `sing-box`'s 30+ method `adapter.PlatformInterface` from scratch. Wrap `github.com/sagernet/sing-box/experimental/libbox` in `core/mobile/mobile.go` alongside your `ProbeProxy` helper and compile with `gomobile bind -target=android/arm64,android/arm,android/amd64 -tags "with_gvisor"` into `app/android/app/libs/libbox.aar`.
2. **Kotlin `ProxyVpnService` (`android/app/src/main/kotlin/.../ProxyVpnService.kt`):**
   - Extends `android.net.VpnService`, implements `libbox.PlatformInterface` (`openTun` via `VpnService.Builder`, `autoDetectInterfaceControl` calling `protect(fd)`), and excludes the app itself via `addDisallowedApplication(packageName)` so control-plane API calls bypass the TUN.
   - Runs as a Foreground Service with a persistent notification displaying the active server and a **Disconnect** action.
   - Requests `VpnService.prepare(context)` cleanly before starting.
   - *(Milestone 4)* Add Android Quick Settings `TileService`.
3. **Flutter Bridge:** MethodChannel + EventChannel (`start(configJson)`, `stop()`, `probeProxy(targetHost, timeoutMs)`, `getStatus()`, `stateEvents`, `logEvents`). Pass `configJson` **in memory only**—never write credentials to disk.

### 5.3 Windows Integration (`singbox-core.exe` + WinTUN)
1. **Go core binary (`core/cmd/singbox-core/main.go`):**
   - Reads the `sing-box` JSON configuration from **stdin** (never CLI args, never a plaintext file on disk).
   - Validates config, starts `sing-box` with WinTUN (`wintun.dll` bundled alongside the executable), supports an IPC/stdin command to run `ProbeProxy` directly through the active `"proxy"` outbound, emits structured JSON status/log events on `stdout`, and traps `SIGINT`/`SIGTERM`/stdin EOF to tear down WinTUN and restore routes cleanly.
2. **Pragmatic Elevation Path (Avoid v1 Overengineering):**
   - **Milestone 1 (Core Validation):** Spawn `singbox-core.exe` with Administrator elevation (UAC prompt or elevated dev shell) and verify real WinTUN + Windscribe HTTPS proxy connectivity end-to-end.
   - **Milestone 4 (Packaging):** Bundle `singbox-core.exe` and SHA-256-verified `wintun.dll` in the Inno Setup installer, optionally registering a minimal Windows Service (or elevated helper task) with ACL-restricted Named Pipe IPC (`\\.\pipe\<app_name>_core`) so day-to-day users do not see repeated UAC prompts.

---

## 6. Connection State Machine & True Proxy-Path Verification

Implement `TunnelController` with a strict finite state machine:
- States: `disconnected`, `connecting`, `connected`, `switching`, `disconnecting`, `error`.

### Critical: Why Verification MUST Run Through the Proxy Outbound
On Android, `ProxyVpnService` calls `addDisallowedApplication(packageName)` so the app's own API calls bypass the TUN. Consequently, **any `Dio` or `HttpClient` probe executed directly from Flutter on Android will bypass the VPN tunnel and hit the direct ISP network**, causing false-positive `connected` states even when the proxy is dead or returning HTTP `407`.

**Mandatory Verification Mechanism (Both Android & Windows):**
1. Implement `ProbeProxy(ctx, targetHost, timeout)` **inside `core/internal/runner`** using `sing-box` `v1.14.4`'s verified `box.Outbound().Outbound("proxy")` interface (`DialContext(ctx, "tcp", metadata)`).
2. Perform a real TLS handshake + lightweight HTTP `HEAD` request (e.g., to a neutral HTTPS connectivity check host such as `cp.cloudflare.com:443` or `connectivitycheck.gstatic.com:443`) **strictly over that `"proxy"` outbound**—without opening any local listening port.
3. Return structured probe results to Flutter: `ok` (with measured RTT), `proxy_auth_required` (HTTP `407`), `tls_error`, `timeout`, or `connect_failed`.
4. **State transitions:**
   - Transition `disconnected` $\rightarrow$ `connecting` $\rightarrow$ start `sing-box` $\rightarrow$ run `ProbeProxy`.
   - Transition to `connected` **only** if the platform tunnel is confirmed active and `ProbeProxy` succeeds. The outbound probe alone does not prove that other apps are correctly routed; test external IP and DNS from a separate app on both platforms. Otherwise stop the core cleanly and handle the failure:
     - On `proxy_auth_required` (`407`): automatically re-fetch `GET /ServerCredentials` once, update decoded credentials, restart, and re-probe.
     - On `timeout` / `connect_failed` / `tls_error`: fail over to the next host in the same `DataCenter` before surfacing an error.
- **Switching servers:** Transition `connected` $\rightarrow$ `switching`, cleanly stop the current `sing-box` instance, start with the new server config, run `ProbeProxy`, and transition to `connected` (or `error` with clean teardown on failure).

---

## 7. UI/UX, Themes, Localization (EN/FA) & RTL

Design a **minimal, calm, professional** Material 3 interface:
- **Themes:** **Light**, **Dark**, and **System** themes with a cohesive neutral slate palette and clear status colors (green = connected, amber = connecting/switching, red = error, neutral = disconnected). Maintain WCAG AA (`>=4.5:1`) contrast.
- **Localization & RTL:**
  - Full **English (`en`)** and **Persian (`fa`)** via `gen-l10n` (`app_en.arb`, `app_fa.arb`) with an in-app language switcher persisted in `SharedPreferences`.
  - Bundle **Vazirmatn** (`.ttf`) locally in `app/assets/fonts/` for offline Persian typography.
  - Use `EdgeInsetsDirectional`, `AlignmentDirectional`, `BorderRadiusDirectional`, and RTL-aware icons throughout. Wrap technical strings (hostnames, IPs, logs) in `Directionality(textDirection: TextDirection.ltr, ...)`.
- **4 Focused Screens:**
  1. **Sign In:** Username, password, error banner, inline 2FA step when required, Captcha slider modal when triggered by `AuthToken/login`.
  2. **Dashboard (Home):** Connect/Disconnect button, verified connection state + proxy probe RTT, active server card, Best Location quick action, compact account quota bar (`traffic_used / traffic_max` or `Unlimited`).
  3. **Server List:** Search bar, "Best Location" pinned at top, expandable Country $\rightarrow$ City/Datacenter list with health indicator and Free/Pro lock badges.
  4. **Settings:** Theme selector, Language selector (English / فارسی), Redacted Diagnostics Log viewer/export, Version/License info, Sign Out.
- **Windows Desktop Polish (Milestone 4):** Compact resizable window (`420x720`, min `380x600`) and system tray icon with Connect/Disconnect/Show/Quit menu.

---

## 8. Security, Privacy & Credential Protection

1. **Zero raw password persistence:** Keep the user's Windscribe account password only in transient memory during login/2FA and clear it immediately afterward.
2. **OS-backed secret storage:** Store `session_auth_hash` and `ServerCredentials` (`username`, `password`) strictly in `flutter_secure_storage` (Android Keystore; Windows Credential Manager / DPAPI).
3. **No secrets on disk or in logs:** Pass `sing-box` configs in memory (Android) or via stdin/ACL-protected Named Pipe (Windows). Implement `RedactedLogger` to scrub `Authorization: Bearer ...`, `session_auth_hash`, `secure_token`, `password`, and Basic auth tokens from all logs and exports.
4. **Hardened API transport:** `followRedirects: false`, strict TLS verification (`insecure: false`), exact official API hostname allowlist, no redirects and no dynamic API domains.
5. **Android manifest hardening:** Set `android:allowBackup="false"` and `android:fullBackupContent="false"`.

---

## 9. Testing, Reproducible Builds & Packaging

### Automated Tests (Must Pass in CI)
1. **Go Core Tests (`core/...`):**
   - `ValidateConfig` accepts a generated Windscribe HTTPS Proxy config JSON and rejects malformed configs.
   - `ProbeProxy` unit test against a local test HTTPS `CONNECT` server verifying `ok` on valid Basic auth and `proxy_auth_required` on HTTP `407`.
2. **Dart Unit Tests (`app/test/unit/`):**
   - `client_auth_hash` (MD5) and `secure_token_sig` (SHA-256) test vectors.
   - `ServerCredentials` Base64 decoding.
   - fixed approved-host failover, `followRedirects: false` enforcement, and rejection of unverified, redirected, or dynamic credential destinations.
   - Server list parsing, Pro filtering, and weighted host selection.
   - `SingboxConfigBuilder` validation (TLS enabled, port 443, decoded credentials, UDP reject rule after DNS hijack, API bypass rules).
   - `TunnelController` state machine (proxy probe pass/fail rollback, `407` refresh retry, server switch, disconnect).
   - `RedactedLogger` token/password scrubbing.
3. **Dart Widget Tests (`app/test/widget/`):**
   - Login, 2FA, and user-operated CAPTCHA rendering (when required), including cancellation and error handling.
   - Light/Dark theme switching and `en` (LTR) $\leftrightarrow$ `fa` (RTL) layout direction.

### Reproducible Build Scripts & Artifacts
- `scripts/build_core_android.sh`: Builds `app/android/app/libs/libbox.aar` with `-tags "with_gvisor"` + `.sha256`.
- `scripts/build_core_windows.ps1`: Builds `singbox-core.exe` (`-tags "with_gvisor"`, `-ldflags "-s -w"`) + SHA-256-verified `wintun.dll`.
- `scripts/build_android.sh`: Runs `flutter analyze`, `flutter test`, and builds release split APKs + AAB.
- `scripts/build_windows.ps1`: Runs `flutter test`, builds Windows release, bundles `singbox-core.exe` + `wintun.dll`, and compiles `installer/windows/installer.iss` via Inno Setup.
- `.github/workflows/build.yml`: Runs Go tests, `flutter analyze`, `flutter test`, and builds installable Android and Windows artifacts.

---

## 10. Phased Execution Order (Validate Real Connectivity First)

Execute in four strict vertical milestones. Do **not** proceed to the next milestone until the current milestone's tests and verification gate pass:

### Milestone 1 — Real Connectivity Vertical Slice (Highest Priority)
1. Initialize monorepo, `LICENSE` (`GPL-3.0-or-later`), `THIRD_PARTY_NOTICES.md`, `core/go.mod` (`sing-box v1.14.4`), and minimal `app/pubspec.yaml`.
2. Implement `core/` (`runner` with `ValidateConfig` + `ProbeProxy` via `box.Outbound().Outbound("proxy")`, `cmd/singbox-core` stdin runner, `mobile` wrapper around `experimental/libbox`) and pass `go test ./...`.
3. Implement `SingboxConfigBuilder`, `SecureCredentialStore`, `RedactedLogger`, and `app/lib/providers/windscribe/` (hardened API client with `followRedirects: false`, two-step login, 2FA, user-operated CAPTCHA when required, Base64 `ServerCredentials`, `serverlist/chrome`, `BestLocation`) with full unit tests.
4. Implement `TunnelController`, Android `ProxyVpnService`, Windows `singbox-core.exe` runner, and a **minimal functional UI** (Login + Server Picker + Connect/Disconnect + Probe Result).
5. **Gate:** Manually verify real Windscribe login (including 2FA and any user-operated CAPTCHA when required), `ProbeProxy` passing through the proxy (and failing cleanly if credentials are intentionally wrong), real external IP change from a separate app, DNS routing, server switch, and clean disconnect on **both Windows and Android**. If a live account/device is unavailable, deliver the minimal test builds and the exact checklist; pause at this gate and explicitly report what remains unverified. Never request that account credentials be committed or shared in logs.

### Milestone 2 — Resilience & Security Hardening
6. Add bounded automatic `407` credential refresh retry and datacenter host failover; confirm all login, CAPTCHA, and 2FA flows from Milestone 1 remain intact. Dynamic API discovery remains disabled.
7. Verify zero secrets on disk or in logs (`RedactedLogger` tests + Android `allowBackup="false"`).

### Milestone 3 — Minimal Polished UI, Themes & EN/FA RTL
8. Build the 4 clean Material 3 screens with Light/Dark/System themes, bundled Vazirmatn font, complete `app_en.arb` and `app_fa.arb` translations, and native RTL layout.
9. Pass all widget tests (`en` LTR and `fa` RTL).

### Milestone 4 — Platform Polish, Reproducible Builds & Packaging
10. Add Android Quick Settings `TileService`, Windows system tray + window management, optional Windows Service / Named Pipe helper, build scripts, `installer/windows/installer.iss`, `.github/workflows/build.yml`, and `README.md` (with real-account verification checklist).
11. Run `go test ./...`, `flutter analyze`, and `flutter test` with zero errors.
