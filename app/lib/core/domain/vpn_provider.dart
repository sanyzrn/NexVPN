import 'server_node.dart';

/// Adapter key/value auth session persisted after login.
class AuthSession {
  const AuthSession({
    required this.username,
    required this.sessionAuthHash,
    required this.isPremium,
    required this.status,
    required this.trafficUsed,
    required this.trafficMax,
    required this.locHash,
    this.alc = const [],
  });

  final String username;
  final String sessionAuthHash;
  final bool isPremium;

  /// 1 = active, 2 = expired / out of data, 3 = banned.
  final int status;

  /// Bytes used in the current billing cycle.
  final int trafficUsed;

  /// Bytes allowed; -1 means unlimited.
  final int trafficMax;

  /// Hash of the preferred location for the server list request.
  final String locHash;

  /// Allow-list of locations unlocked for this account.
  final List<String> alc;

  bool get isUnlimited => trafficMax < 0;
  bool get isActive => status == 1;
}

/// Plain proxy credentials after Base64 decoding.
class ProxyCredentials {
  const ProxyCredentials({required this.username, required this.password});
  final String username;
  final String password;
}

class BestLocation {
  const BestLocation({
    required this.dcId,
    required this.serverId,
    required this.hostname,
    required this.cityName,
    required this.locationName,
    required this.countryCode,
    required this.shortName,
  });

  final int dcId;
  final int serverId;
  final String hostname;
  final String cityName;
  final String locationName;
  final String countryCode;
  final String shortName;
}

/// Captcha data returned by `AuthToken/login` when Windscribe asks for a
/// human check. The user completes it; the app never solves it for them.
class CaptchaChallenge {
  const CaptchaChallenge({this.background, this.slider, this.top, this.type});

  /// Base64 PNG of the background image.
  final String? background;

  /// Base64 PNG of the puzzle piece.
  final String? slider;

  /// Y offset of the puzzle piece in source-image pixels.
  final int? top;
  final String? type;
}

/// User-drag trail sent with the captcha solution. Both lists must have the
/// same length; coordinates are in displayed puzzle pixels.
class CaptchaTrail {
  const CaptchaTrail({required this.x, required this.y});
  final List<int> x;
  final List<int> y;

  Map<String, List<int>> toJson() => <String, List<int>>{'x': x, 'y': y};
}

/// State of a login attempt.
enum LoginOutcome { authenticated, requiresTwoFactor, requiresCaptcha }

class LoginResult {
  const LoginResult({
    required this.outcome,
    this.session,
    this.captcha,
    this.secureToken,
    this.error,
  });

  final LoginOutcome outcome;
  final AuthSession? session;
  final CaptchaChallenge? captcha;

  /// Login auth token kept in memory only between login steps.
  final String? secureToken;
  final Object? error;
}

/// Provider-agnostic VPN backend interface. v1 ships only Windscribe.
abstract class VpnProvider {
  /// Step 1: fetch the login auth token. Returns a captcha challenge when
  /// Windscribe asks for one; otherwise continues to session creation.
  Future<LoginResult> startLogin({required String username, required String password});

  /// Legacy session restore by hash; returns null when no session exists.
  Future<AuthSession?> restoreSession();

  /// Step 2 / retry: create the session. Pass [twoFactorCode] after a
  /// [LoginOutcome.requiresTwoFactor] result, and captcha fields after
  /// [LoginOutcome.requiresCaptcha].
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  });

  Future<AuthSession> refreshSession(AuthSession session);

  Future<List<ServerNode>> fetchServers(AuthSession session);

  Future<BestLocation?> fetchBestLocation(AuthSession session);

  Future<ProxyCredentials> fetchProxyCredentials(AuthSession session);

  Future<void> logout(AuthSession session);
}
