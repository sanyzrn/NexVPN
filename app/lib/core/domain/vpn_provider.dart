import 'dart:convert';

import 'package:crypto/crypto.dart';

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
    this.lastVerifiedAt,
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

  /// Timestamp of the last successful live verification against the provider API.
  final DateTime? lastVerifiedAt;

  bool get isUnlimited => trafficMax < 0;
  bool get isActive => status == 1;

  /// Stable, non-PII account identifier used to scope local server caches
  /// without storing raw usernames in SharedPreferences.
  String get accountKey {
    final seed = username.trim().toLowerCase().isNotEmpty
        ? 'u:${username.trim().toLowerCase()}'
        : 'h:$sessionAuthHash';
    return sha256.convert(utf8.encode(seed)).toString().substring(0, 24);
  }

  AuthSession copyWith({DateTime? lastVerifiedAt}) => AuthSession(
        username: username,
        sessionAuthHash: sessionAuthHash,
        isPremium: isPremium,
        status: status,
        trafficUsed: trafficUsed,
        trafficMax: trafficMax,
        locHash: locHash,
        alc: alc,
        lastVerifiedAt: lastVerifiedAt ?? this.lastVerifiedAt,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'username': username,
        'session_auth_hash': sessionAuthHash,
        'is_premium': isPremium,
        'status': status,
        'traffic_used': trafficUsed,
        'traffic_max': trafficMax,
        'loc_hash': locHash,
        'alc': alc,
        if (lastVerifiedAt != null) 'last_verified_ms': lastVerifiedAt!.millisecondsSinceEpoch,
      };

  static AuthSession? fromJson(Map<String, dynamic> json) {
    final hash = (json['session_auth_hash'] ?? '').toString();
    if (hash.isEmpty) return null;
    final rawAlc = json['alc'];
    final alc = rawAlc is List
        ? rawAlc.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(growable: false)
        : const <String>[];
    final verifiedMs = (json['last_verified_ms'] as num?)?.toInt();
    return AuthSession(
      username: (json['username'] ?? '').toString(),
      sessionAuthHash: hash,
      isPremium: json['is_premium'] == true,
      status: (json['status'] as num?)?.toInt() ?? 1,
      trafficUsed: (json['traffic_used'] as num?)?.toInt() ?? 0,
      trafficMax: (json['traffic_max'] as num?)?.toInt() ?? -1,
      locHash: (json['loc_hash'] ?? '').toString(),
      alc: alc,
      lastVerifiedAt: verifiedMs != null ? DateTime.fromMillisecondsSinceEpoch(verifiedMs) : null,
    );
  }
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
  /// Pass [twoFactorCode] when re-acquiring a fresh token after a 2FA prompt
  /// (e.g. error 1340/1341) or expired token (708).
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  });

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
