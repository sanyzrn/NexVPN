/// Public client constants verified from
/// `Windscribe/browser-extension-mv3/src/utils/constants.ts` and
/// `Windscribe/browser-extension-mv3/src/api/doh.ts`.
class WindscribeConstants {
  WindscribeConstants._();

  static const String clientAuthSecret = '952b4412f002315aa50751032fcaab03';
  static const String secretKeyPsyOp = 'if_you_copy_this_you_might_die_a_painful_death';
  static const String platform = 'chrome';
  static const int sessionTypeId = 2;
  static const int proxyPort = 443;
  static const int altProxyPort = 9443;

  /// Verified HTTPS CONNECT proxy ports from Windscribe/browser-extension-mv3
  /// (`export type ProxyPort = 443 | 9443`).
  static const List<int> supportedProxyPorts = <int>[443, 9443];

  /// Primary and static backup base domains (official browser extension).
  static const List<String> baseDomains = <String>[
    'windscribe.com',
    'totallyacdn.com',
  ];

  /// Exact verified API hosts (primary first, then static backup).
  static const List<String> apiHosts = <String>[
    'api.windscribe.com',
    'api.totallyacdn.com',
  ];

  /// Exact verified asset hosts used for the server list endpoint.
  static const List<String> assetHosts = <String>[
    'assets.windscribe.com',
    'assets.totallyacdn.com',
  ];

  /// Official TXT record queried via strict-TLS DoH to discover Windscribe's
  /// active dynamic API base domain when static domains are blocked.
  /// (Source: `Windscribe/browser-extension-mv3/src/utils/constants.ts`.)
  static const String dynamicApiTxtRecord = 'dynamic-api-host.windscribe.com';

  /// Public strict-TLS DNS-over-HTTPS JSON endpoints used solely to resolve
  /// [dynamicApiTxtRecord].
  static const List<String> dohTxtEndpoints = <String>[
    'https://cloudflare-dns.com/dns-query',
    'https://1.1.1.1/dns-query',
    'https://1.0.0.1/dns-query',
    'https://dns.google/resolve',
    'https://8.8.8.8/resolve',
  ];

  static const bool allowDynamicApiDiscovery = true;
  static const Duration dynamicDomainTtl = Duration(minutes: 30);

  /// API error codes mapped to typed application errors.
  static const int errorSessionCreate = 700;
  static const int errorSessionInvalid = 701;
  static const int errorInvalidCredentials = 702;
  static const int errorRateLimited = 703;
  static const int errorSessionExpired = 704;
  static const int errorNotAvailable = 705;
  static const int errorAccountSuspended = 706;
  static const int errorIpBlocked = 707;
  static const int errorAuthTokenInvalid = 708;
  static const int errorMissingAuthHash = 1337;
  static const int errorTwoFactorRequired = 1340;
  static const int errorTwoFactorInvalid = 1341;
}
