/// Public client constants verified from
/// `Windscribe/browser-extension-mv3/src/utils/constants.ts`.
class WindscribeConstants {
  WindscribeConstants._();

  static const String clientAuthSecret = '952b4412f002315aa50751032fcaab03';
  static const String secretKeyPsyOp = 'if_you_copy_this_you_might_die_a_painful_death';
  static const String platform = 'chrome';
  static const int sessionTypeId = 2;
  static const int proxyPort = 443;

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

  /// Dynamic DNS-discovered API domains are disabled in v1.
  static const bool allowDynamicApiDiscovery = false;

  /// API error codes mapped to typed application errors.
  static const int errorSessionCreate = 700;
  static const int errorSessionInvalid = 701;
  static const int errorInvalidCredentials = 702;
  static const int errorRateLimited = 703;
  static const int errorSessionExpired = 704;
  static const int errorNotAvailable = 705;
  static const int errorAccountSuspended = 706;
  static const int errorIpBlocked = 707;
  static const int errorMissingAuthHash = 1337;
}
