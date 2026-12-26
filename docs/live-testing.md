# Coordinated live test plan: Windscribe + Firefox IP Protection

This checklist is for manual testing with real accounts and real networks. The
automated unit/widget/Go tests use fakes or local fixtures; they do not prove
live provider APIs, live proxy tokens, Windows TUN behavior, or Android
`ProxyVpnService` behavior.

## 1. Builds to test

Build locally from the branch under test (`feat/firefox-ip-protection`):

| Platform | Command | Artifact |
| --- | --- | --- |
| Windows | `powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1` | `app\build\windows\x64\runner\Release\nexvpn.exe` + `singbox-core.exe` beside it |
| Android | `powershell -ExecutionPolicy Bypass -File scripts\build_android.ps1` | `app\build\app\outputs\flutter-apk\app-release.apk` |

Notes:

- The local Android APK is signed with the debug key unless
  `NEXVPN_KEYSTORE_PATH` and `NEXVPN_SIGNING_PASSWORD` are set. It is a test
  build, not a release artifact. Uninstall any older release build with a
  different signature before installing it.
- On Windows, run the app elevated (the core needs administrator rights to
  create the TUN adapter). Do not run two VPN clients that both try to own the
  default route during the same test window.
- Keep a second network path available (for example a phone hotspot) in case a
  test tunnel blocks normal connectivity.

## 2. Pre-flight safety checks (Windows)

Record the baseline before starting either provider so a bad TUN state can be
diagnosed and reversed without touching other VPN software:

```powershell
route print -4
ipconfig /all
Resolve-DnsName example.com
curl.exe -s https://api.ipify.org
```

1. [ ] Record existing VPN adapters/routes (for example another VPN's
       `198.18.0.0/15` adapter) and the default gateway.
2. [ ] Confirm normal browsing and DNS work with the VPN app closed.
3. [ ] Confirm the host has broad private routes (`10/8`, `100.64/10`,
       `172.16/12`, `192.168/16`) if applicable; the TUN allocator should pick
       a free private or shared /30, or stop before TUN creation when exhausted.
4. [ ] After every connect/disconnect, compare `route print -4` with the
       baseline. Other VPN adapters/routes must still exist and system DNS and
       default gateway must still work.

If the host is left in a broken state, stop the app, disable its TUN adapter
from an elevated shell only if the app failed to clean it up, and reboot if
needed. Do not reset the network stack or edit the other VPN's routes unless
you understand the impact on it.

## 3. Shared acceptance checks (run per provider)

For each provider, test on Windows first, then repeat the connection checks on
Android:

1. [ ] Sign in with a valid account, sign out, and sign back in.
2. [ ] Server list loads; account status/quota and locked/unlocked nodes are
       correct.
3. [ ] Manual connect succeeds; `ProbeProxy` reports `ok` with RTT.
4. [ ] External IP changes while connected (check in a separate browser or
       terminal, not only inside the app).
5. [ ] DNS resolves through the tunnel; traffic and DNS keep working when a
       connection is active.
6. [ ] Switch server while connected; state returns to connected.
7. [ ] Autopilot selects a reachable server and connects.
8. [ ] Auto-switch replaces a failed server (block or kill the active path, or
       wait for a failed health check).
9. [ ] Disconnect restores routes/connectivity; the other VPN's adapter is
       unchanged.
10. [ ] Sign out of the active account disconnects the tunnel and clears its stored
        session, proxy credentials, and cached servers.
11. [ ] Switch to the other provider and back: each provider keeps its own
        account state and credentials; no cross-provider overwrite.

## 4. Windscribe-specific checks

Use a real Windscribe account (one without 2FA and one with 2FA if possible):

1. [ ] Login without 2FA.
2. [ ] Login with 2FA: code prompt appears and verification succeeds.
3. [ ] If Windscribe returns a slider CAPTCHA, the puzzle renders, drag input is
       accepted, and `POST /Session` succeeds.
4. [ ] Free account: Pro locations are locked and cannot be connected.
5. [ ] Connect on port 443; test port mode 9443 if available.
6. [ ] Wrong/expired proxy credentials: connection fails cleanly and recovers
       with one credential refresh (`407` path), without leaking credentials.
7. [ ] Disconnect/sign-out clears `ws_*` secure storage entries.

## 5. Firefox IP Protection-specific checks

Use a real Firefox/Mozilla account where IP Protection is enabled. If a test
account is not subscribed or has no remaining quota, verify the corresponding
error/status instead of a connection.

1. [ ] Login with email/password and complete email 2FA. Confirm a session
       error does not silently fall through to TOTP.
2. [ ] Account states: active subscription connects; exhausted quota and
       no-subscription/suspended accounts show the correct clean error or
       status without starting a tunnel.
3. [ ] Server catalog loads from Remote Settings; best location is shown
       correctly.
4. [ ] Connect with default bearer port 2499 when the selected node supports it.
5. [ ] On a mixed-port catalog (some nodes on 443, some on 2499), connect each
       port type; proxies and probes must use that server's own port, not the
       global default.
6. [ ] Autopilot across mixed ports probes candidates on their own ports and
       selects the fastest reachable server.
7. [ ] Auto-switch across mixed ports finds a replacement on its own port and
       reloads the tunnel config on that port.
8. [ ] Expired/soon-expiring bearer JWT refreshes automatically; after a
       `407`, credentials are refreshed once and the connection recovers.
9. [ ] Long-session check: keep the app open past token expiry, then switch
       server and reconnect. OAuth token rotation must not require signing in
       again.
10. [ ] Sign out clears `ff_*` secure storage entries and cached server data.
11. [ ] Android `ProxyVpnService`: connect/disconnect/switch/autopilot/auto-switch
        and verify traffic uses the VPN interface and route cleanup is clean.

## 6. Coordination plan

Run the two providers in one session on the same Windows host and one Android
device to check isolation:

| Window | Platform | Provider | Focus |
| --- | --- | --- | --- |
| A | Windows | Windscribe | Login, CAPTCHA/2FA, connect 443/9443, 407 recovery, route restore |
| B | Windows | Firefox | Login/email 2FA, 2499 + 443 nodes, bearer refresh, mixed-port Autopilot/Auto-switch |
| C | Windows | Both, alternating | Provider switch A -> B -> A; sign-out isolation; other VPN adapter remains present |
| D | Android | Both, alternating | Same core checks through `ProxyVpnService` |

Coordination rules:

- Keep one tunnel per device. Switch providers without manual disconnect.
  Reject a staged change and confirm the old route, account and counters survive.
  Signing out of the inactive service must leave the live route untouched.
- Verify short taps do nothing, a hold acts once and cancellation works. Star
  a location, restart, and verify filtering and account isolation.
- Compare download/upload directions during transfers and idle periods. Check
  the Android notification while backgrounded. Verify a new session resets
  totals and a live handoff preserves them.
- Between windows, save a fresh route/IP/DNS capture and note any unexpected
  state before continuing.
- Record: timestamp, build SHA/commit, account type, selected server + port,
  result, and any error text (redact passwords, session tokens, bearer JWTs,
  and refresh tokens from screenshots and logs).
- If a test fails, capture app/core logs and the route table before retrying;
  do not change application code or routes during the live window unless a
  blocking defect is confirmed.

## 7. Known limits before live testing

- Android has an existing `ProxyVpnService` path, but live behavior depends on
  a device with a working VpnService permission and the rebuilt AAR.
- Live Firefox Guardian endpoints, account/subscription edge states, and real
  server catalogs are not exercised by the automated mocks.
- The Windows TUN address selection fix is covered by unit tests and a live
  host-route selection test, but a full elevated tunnel connect to each
  provider still needs manual confirmation.
