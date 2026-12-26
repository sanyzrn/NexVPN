import 'dart:convert';

import '../../core/domain/app_error.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';

/// Login auth token returned by `POST AuthToken/login`.
class AuthTokenResult {
  const AuthTokenResult({required this.secureToken, this.captcha});
  final String secureToken;
  final CaptchaChallenge? captcha;
}

/// Parses API JSON into domain models. Kept separate from networking so it
/// is easy to unit test.
class WindscribeModels {
  WindscribeModels._();

  static Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  static AuthTokenResult parseAuthToken(Map<String, dynamic> json) {
    final data = _asMap(json['data']);
    final token = (data['token'] ?? '').toString();
    if (token.isEmpty) {
      throw const AppError(AppErrorCode.unknown, detail: 'login response has no secure token');
    }
    final captchaJson = data['captcha'];
    CaptchaChallenge? captcha;
    if (captchaJson is Map) {
      final map = Map<String, dynamic>.from(captchaJson);
      captcha = CaptchaChallenge(
        background: map['background']?.toString(),
        slider: map['slider']?.toString(),
        top: (map['top'] as num?)?.toInt(),
      );
    }
    return AuthTokenResult(secureToken: token, captcha: captcha);
  }

  static AuthSession parseSession(Map<String, dynamic> json, {String? fallbackSessionHash}) {
    final data = _asMap(json['data']);
    final hash = (data['session_auth_hash'] ?? fallbackSessionHash ?? '').toString();
    if (hash.isEmpty || data['username'] is! String || (data['username'] as String).trim().isEmpty) {
      // Only a definitive provider error can revoke the cached account.
      throw const AppError(AppErrorCode.serverUnavailable, detail: 'incomplete session response');
    }
    final rawAlc = data['alc'];
    final alc = rawAlc is List
        ? rawAlc.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(growable: false)
        : const <String>[];
    return AuthSession(
      username: (data['username'] ?? '').toString(),
      sessionAuthHash: hash,
      isPremium: ((data['is_premium'] as num?)?.toInt() ?? 0) == 1,
      status: (data['status'] as num?)?.toInt() ?? 1,
      trafficUsed: (data['traffic_used'] as num?)?.toInt() ?? 0,
      trafficMax: (data['traffic_max'] as num?)?.toInt() ?? -1,
      locHash: (data['loc_hash'] ?? '').toString(),
      alc: alc,
    );
  }

  /// Decodes the Base64 `username` and `password` returned by
  /// `GET /ServerCredentials`.
  static ProxyCredentials parseProxyCredentials(Map<String, dynamic> json) {
    final data = _asMap(json['data']);
    final rawUser = (data['username'] ?? '').toString();
    final rawPass = (data['password'] ?? '').toString();
    if (rawUser.isEmpty || rawPass.isEmpty) {
      throw const AppError(AppErrorCode.serverUnavailable, detail: 'server credentials are empty');
    }
    return ProxyCredentials(
      username: decodeBase64(rawUser),
      password: decodeBase64(rawPass),
    );
  }

  static String decodeBase64(String value) {
    try {
      final normalized = base64.normalize(value.trim());
      return utf8.decode(base64.decode(normalized));
    } catch (_) {
      throw const AppError(AppErrorCode.unknown, detail: 'invalid base64 credential');
    }
  }

  static ServerList parseServerList(Map<String, dynamic> json) {
    final data = json['data'];
    final list = data is List ? data : (data is Map ? data['locations'] : null);
    if (list is! List) {
      throw const AppError(AppErrorCode.serverUnavailable, detail: 'server list response is malformed');
    }
    final locations = <ServerLocation>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(raw);
      final groups = (map['groups'] as List?) ?? const [];
      locations.add(ServerLocation(
        countryCode: (map['country_code'] ?? '').toString(),
        name: (map['name'] ?? '').toString(),
        shortName: (map['short_name'] ?? '').toString(),
        status: (map['status'] as num?)?.toInt() ?? 0,
        premiumOnly: ((map['premium_only'] as num?)?.toInt() ?? 0) == 1,
        dataCenters: groups
            .whereType<Map>()
            .map((g) => ServerDataCenter.fromJson(Map<String, dynamic>.from(g)))
            .toList(growable: false),
      ));
    }
    return ServerList(locations);
  }

  static BestLocation? parseBestLocation(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! Map) return null;
    final map = Map<String, dynamic>.from(data);
    final hostname = (map['hostname'] ?? '').toString();
    if (hostname.isEmpty) return null;
    return BestLocation(
      dcId: (map['dc_id'] as num?)?.toInt() ?? 0,
      serverId: (map['server_id'] as num?)?.toInt() ?? 0,
      hostname: hostname,
      cityName: (map['city_name'] ?? '').toString(),
      locationName: (map['location_name'] ?? '').toString(),
      countryCode: (map['country_code'] ?? '').toString(),
      shortName: (map['short_name'] ?? '').toString(),
    );
  }
}
