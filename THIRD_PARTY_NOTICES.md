# Third-Party Notices

NexVPN is an independent, unofficial client. It is not affiliated with,
endorsed by, or associated with Windscribe, SagerNet, Mozilla or Firefox.

## SagerNet/sing-box

- Source: https://github.com/SagerNet/sing-box
- Version: v1.14.4 (pinned in `core/go.mod`)
- License: GPL-3.0-or-later (https://www.gnu.org/licenses/gpl-3.0.html)
- Usage: NexVPN's Go core links against sing-box and is distributed under
  the same license (`LICENSE`). sing-box's trademark and no-name-association
  terms are respected: NexVPN does not use the "sing-box" name or logo to
  imply endorsement.

## Windscribe browser-extension-mv3 (API specification only)

- Source: https://github.com/Windscribe/browser-extension-mv3
- License: MIT
- Usage: NexVPN's Windscribe HTTPS Proxy provider was written against the
  publicly documented request/response formats of Windscribe's browser
  extension (client authentication hash, two-step login, session API,
  server list, `ServerCredentials` Base64 encoding). No Windscribe code is
  bundled. The Windscribe name is used only to describe protocol
  compatibility.

## Firefox IP Protection protocol references

- Official Firefox source (Mozilla, MPL-2.0): FxA onepw/Hawk authentication,
  OAuth token scopes, Guardian VPN endpoints (`/api/v1/fpn/status`,
  `/api/v1/fpn/activate`, `/api/v1/fpn/token`), and the Mozilla Remote
  Settings `vpn-serverlist` collection. NexVPN implements the publicly
  documented HTTP/JSON protocol in its own Dart code; no Mozilla or Firefox
  source code or assets are bundled. Firefox and Mozilla are trademarks of
  the Mozilla Foundation; the names are used only to describe compatibility.
- `armanlife/arman-vpn-client` (GPL-3.0) and `Diercohen/foxhole-vpn` (MIT):
  studied as protocol-behavior references for FxA Hawk requests, 2FA flow,
  Guardian recovery, and server-list parsing. No source code from either
  project is copied or bundled.

## Fonts: Vazirmatn

- Source: https://github.com/rastikerdar/vazirmatn
- License: SIL Open Font License 1.1
- Usage: Bundled locally in `app/assets/fonts/` for Persian (RTL) text.

## Flutter and Dart packages

The Flutter app depends on open-source packages listed in
`app/pubspec.yaml` and its lockfile. Each package keeps its own license.
