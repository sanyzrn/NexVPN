/// Static endpoints and protocol constants for Firefox IP Protection.
///
/// All control-plane hosts are fixed (no dynamic discovery): Mozilla FxA for
/// authentication, Guardian for VPN account/pass issuance, and Mozilla Remote
/// Settings for the signed server list.
class FirefoxConstants {
  static const String clientId = '5882386c6d801776';
  static const String scope = 'profile https://identity.mozilla.com/apps/vpn';

  static const String fxaBase = 'https://api.accounts.firefox.com/v1';
  static const String oauthBase = 'https://oauth.accounts.firefox.com/v1';
  static const String guardianBase = 'https://vpn.mozilla.org';
  static const String serverListUrl =
      'https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/vpn-serverlist/records';

  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:151.0) Gecko/20100101 Firefox/151.0';

  static const int defaultPort = 2499;
  static const int fallbackPort = 443;
  static const List<int> supportedPorts = <int>[443, 2499];

  static const Duration tokenRefreshMargin = Duration(minutes: 2);
  static const Duration tokenValidityFallback = Duration(hours: 1);

  /// Control-plane hosts that must resolve through the proxied remote DNS
  /// while the tunnel is active.
  static const List<String> controlPlaneDomains = <String>[
    'api.accounts.firefox.com',
    'oauth.accounts.firefox.com',
    'profile.accounts.firefox.com',
    'accounts.firefox.com',
    'firefox.settings.services.mozilla.com',
    'vpn.mozilla.org',
    'vpn.mozilla.com',
  ];
}
