# Third-Party Notices

NexVPN is an independent, unofficial client. It is not affiliated with,
endorsed by, or associated with Windscribe or SagerNet.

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

## Fonts: Vazirmatn

- Source: https://github.com/rastikerdar/vazirmatn
- License: SIL Open Font License 1.1
- Usage: Bundled locally in `app/assets/fonts/` for Persian (RTL) text.

## Flutter and Dart packages

The Flutter app depends on open-source packages listed in
`app/pubspec.yaml` and its lockfile. Each package keeps its own license.
