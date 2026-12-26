import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../config/singbox_config_builder.dart';
import 'provider_metadata.dart';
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
    this.providerId = VpnProviderId.windscribe,
    this.accessToken,
    this.refreshToken,
    this.accessTokenExpiresAt,
  });

  final VpnProviderId providerId;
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

  /// OAuth tokens for providers that issue bearer credentials (Firefox).
  /// Never logged; persisted only by the provider-scoped secure store.
  final String? accessToken;
  final String? refreshToken;
  final DateTime? accessTokenExpiresAt;

  bool get isUnlimited => trafficMax < 0;
  bool get isActive => status == 1;

  /// Stable, non-PII account identifier used to scope local server caches
  /// without storing raw usernames in SharedPreferences.
  String get accountKey {
    final base = username.trim().toLowerCase().isNotEmpty
        ? 'u:${username.trim().toLowerCase()}'
        : 'h:$sessionAuthHash';
    final seed = providerId == VpnProviderId.windscribe
        ? base
        : '${providerId.storageId}:$base';
    return sha256.convert(utf8.encode(seed)).toString().substring(0, 24);
  }

  AuthSession copyWith({
    VpnProviderId? providerId,
    String? username,
    String? sessionAuthHash,
    bool? isPremium,
    int? status,
    int? trafficUsed,
    int? trafficMax,
    String? locHash,
    List<String>? alc,
    DateTime? lastVerifiedAt,
    String? accessToken,
    String? refreshToken,
    DateTime? accessTokenExpiresAt,
    bool clearAccessToken = false,
    bool clearRefreshToken = false,
  }) => AuthSession(
        providerId: providerId ?? this.providerId,
        username: username ?? this.username,
        sessionAuthHash: sessionAuthHash ?? this.sessionAuthHash,
        isPremium: isPremium ?? this.isPremium,
        status: status ?? this.status,
        trafficUsed: trafficUsed ?? this.trafficUsed,
        trafficMax: trafficMax ?? this.trafficMax,
        locHash: locHash ?? this.locHash,
        alc: alc ?? this.alc,
        lastVerifiedAt: lastVerifiedAt ?? this.lastVerifiedAt,
        accessToken: clearAccessToken ? null : (accessToken ?? this.accessToken),
        refreshToken: clearRefreshToken ? null : (refreshToken ?? this.refreshToken),
        accessTokenExpiresAt: clearAccessToken
            ? null
            : (accessTokenExpiresAt ?? this.accessTokenExpiresAt),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'provider': providerId.storageId,
        'username': username,
        'session_auth_hash': sessionAuthHash,
        'is_premium': isPremium,
        'status': status,
        'traffic_used': trafficUsed,
        'traffic_max': trafficMax,
        'loc_hash': locHash,
        'alc': alc,
        if (lastVerifiedAt != null) 'last_verified_ms': lastVerifiedAt!.millisecondsSinceEpoch,
        if (accessToken != null) 'access_token': accessToken,
        if (refreshToken != null) 'refresh_token': refreshToken,
        if (accessTokenExpiresAt != null)
          'access_token_expires_ms': accessTokenExpiresAt!.millisecondsSinceEpoch,
      };

  static AuthSession? fromJson(Map<String, dynamic> json) {
    final hash = (json['session_auth_hash'] ?? '').toString();
    if (hash.isEmpty) return null;
    final rawAlc = json['alc'];
    final alc = rawAlc is List
        ? rawAlc.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(growable: false)
        : const <String>[];
    final verifiedMs = (json['last_verified_ms'] as num?)?.toInt();
    final expiresMs = (json['access_token_expires_ms'] as num?)?.toInt();
    return AuthSession(
      providerId: VpnProviderId.fromStorage(json['provider']?.toString()),
      username: (json['username'] ?? '').toString(),
      sessionAuthHash: hash,
      isPremium: json['is_premium'] == true,
      status: (json['status'] as num?)?.toInt() ?? 1,
      trafficUsed: (json['traffic_used'] as num?)?.toInt() ?? 0,
      trafficMax: (json['traffic_max'] as num?)?.toInt() ?? -1,
      locHash: (json['loc_hash'] ?? '').toString(),
      alc: alc,
      lastVerifiedAt: verifiedMs != null ? DateTime.fromMillisecondsSinceEpoch(verifiedMs) : null,
      accessToken: json['access_token']?.toString(),
      refreshToken: json['refresh_token']?.toString(),
      accessTokenExpiresAt: expiresMs != null
          ? DateTime.fromMillisecondsSinceEpoch(expiresMs, isUtc: true)
          : null,
    );
  }
}

/// Plain proxy credentials after Base64 decoding, or a bearer token for
/// providers such as Firefox IP Protection.
class ProxyCredentials {
  const ProxyCredentials({required this.username, required this.password, this.bearerToken});
  const ProxyCredentials.bearer(String token)
      : username = '',
        password = '',
        bearerToken = token;
  final String username;
  final String password;
  final String? bearerToken;

  bool get isBearer => bearerToken != null && bearerToken!.isNotEmpty;
}

/// Returns true when [credentials] can still be used safely.
///
/// Basic proxy credentials stay valid until the provider rotates them. Bearer
/// tokens must be a well-formed JWT payload with an `exp` claim that is still
/// at least [margin] in the future; malformed or expired tokens force a fresh
/// fetch from the provider instead of probing or connecting with a dead token.
bool proxyCredentialsUsable(
  ProxyCredentials credentials, {
  DateTime? now,
  Duration margin = const Duration(seconds: 60),
}) {
  if (!credentials.isBearer) return true;
  final token = credentials.bearerToken!.trim();
  final parts = token.split('.');
  if (parts.length != 3) return false;
  try {
    final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
    final decoded = jsonDecode(payload);
    if (decoded is! Map) return false;
    final exp = (decoded['exp'] as num?)?.toInt();
    if (exp == null) return false;
    final nowSeconds = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    return exp > nowSeconds + margin.inSeconds;
  } catch (_) {
    return false;
  }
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

/// Provider-agnostic VPN backend interface.
abstract class VpnProvider {
  VpnProviderId get providerId;
  ProviderMetadata get metadata;

  /// Default proxy port used by this provider.
  int get defaultPort;

  /// Candidate proxy ports for a target server (node-aware for providers
  /// whose server list defines the port, such as Firefox IP Protection).
  List<int> candidatePorts({
    required ProxyPortMode portMode,
    int? workingPort,
    ServerNode? node,
  });

  /// Builds the full sing-box TUN config for [node]/[port].
  String buildTunnelConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
  });

  /// Builds the probe-only sing-box config (no TUN inbound).
  String buildProbeConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
  });

  /// Provider-specific control-plane domains that must resolve through the
  /// remote DNS while the tunnel is active.
  List<String> get extraRemoteDomains;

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
