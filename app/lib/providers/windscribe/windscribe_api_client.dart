import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../core/domain/app_error.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';
import '../../core/logging/redacted_logger.dart';
import 'windscribe_constants.dart';
import 'windscribe_error_mapper.dart';
import 'windscribe_models.dart';

/// Hardened Windscribe API client for the HTTPS proxy flow.
///
/// Hardening rules:
/// - exact host allowlist (API and asset hosts kept separate)
/// - no redirects (`followRedirects: false`, `maxRedirects: 0`)
/// - HTTPS only, strict TLS
/// - no dynamic DNS-discovered API domains
/// - bounded timeouts; failover only for approved hosts on idempotent GETs
class WindscribeApiClient {
  WindscribeApiClient({
    Dio? dio,
    this.logger,
  }) : _dio = _harden(dio ?? Dio());

  final Dio _dio;
  RedactedLogger? logger;

  static Dio _harden(Dio dio) {
    dio.options.followRedirects = false;
    dio.options.maxRedirects = 0;
    dio.options.validateStatus = (status) => status != null && status < 600;
    dio.options.connectTimeout = const Duration(seconds: 5);
    dio.options.receiveTimeout = const Duration(seconds: 8);
    dio.options.sendTimeout = const Duration(seconds: 5);
    dio.options.responseType = ResponseType.json;
    dio.options.headers.addAll(<String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    });
    return dio;
  }

  // ---------------------------------------------------------------------
  // Hashing helpers (public test vectors)
  // ---------------------------------------------------------------------

  static String clientAuthHash(String time, {String secret = WindscribeConstants.clientAuthSecret}) {
    return md5.convert(utf8.encode('$secret$time')).toString();
  }

  static String secureTokenSignature(String secureToken) {
    return sha256
        .convert(utf8.encode('$secureToken${WindscribeConstants.secretKeyPsyOp}'))
        .toString();
  }

  static String _time() => (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();

  String _unauthQuery(String path, {Map<String, String>? extra}) {
    final time = _time();
    final hash = clientAuthHash(time);
    final buffer = StringBuffer('$path?platform=${WindscribeConstants.platform}&time=$time&client_auth_hash=$hash');
    extra?.forEach((key, value) {
      if (value.isNotEmpty) {
        buffer.write('&$key=${Uri.encodeQueryComponent(value)}');
      }
    });
    return buffer.toString();
  }

  String _authQuery(String path) =>
      '$path?platform=${WindscribeConstants.platform}&time=${_time()}';

  // ---------------------------------------------------------------------
  // Core request with allowlist, redirect rejection, and failover
  // ---------------------------------------------------------------------

  bool _isAllowedHost(String host, {required bool asset}) {
    final allow = asset ? WindscribeConstants.assetHosts : WindscribeConstants.apiHosts;
    return allow.contains(host);
  }

  List<String> _candidates(String host, {required bool asset}) =>
      candidatesFor(host, asset: asset);

  /// Returns the ordered approved hosts starting with [host]. Throws when
  /// [host] is not on the exact allowlist (dynamic or user hosts rejected).
  List<String> candidatesFor(String host, {required bool asset}) {
    final allow = asset ? WindscribeConstants.assetHosts : WindscribeConstants.apiHosts;
    if (!allow.contains(host)) {
      throw AppError(AppErrorCode.unknown, detail: 'host is not approved: $host');
    }
    return <String>[host, ...allow.where((h) => h != host)];
  }

  Future<Map<String, dynamic>> _send({
    required String method,
    required String host,
    required String pathAndQuery,
    required bool asset,
    Map<String, dynamic>? body,
    String? bearer,
    required bool allowFailover,
  }) async {
    final candidates = _candidates(host, asset: asset);
    final attemptHosts = allowFailover ? candidates : <String>[candidates.first];
    DioException? lastTransportError;
    AppError? lastApiError;

    for (final candidate in attemptHosts) {
      final uri = Uri.parse('https://$candidate/$pathAndQuery');
      if (uri.scheme != 'https' || !_isAllowedHost(uri.host, asset: asset)) {
        throw AppError(AppErrorCode.unknown, detail: 'request destination rejected');
      }
      final headers = <String, dynamic>{
        'Content-Type': 'application/json',
        if (bearer != null && bearer.isNotEmpty) 'Authorization': 'Bearer $bearer',
      };
      final firstSegment = uri.pathSegments.isEmpty ? '' : '/${uri.pathSegments.first}';
      logger?.info('$method ${uri.host}$firstSegment');
      try {
        final response = await _dio.request<dynamic>(
          uri.toString(),
          data: body,
          options: Options(method: method, headers: headers),
        );
        final status = response.statusCode ?? 0;
        if (status >= 300 && status < 400) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        if (response.redirects.isNotEmpty) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        final map = _decodeBody(response.data);
        _throwIfApiError(map);
        if (status >= 400) {
          throw AppError(AppErrorCode.unknown, detail: 'HTTP $status');
        }
        return map;
      } on DioException catch (err) {
        final status = err.response?.statusCode;
        if (status != null && status >= 300 && status < 400) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        if (err.response != null) {
          final map = _tryDecode(err.response?.data);
          if (map != null) {
            try {
              _throwIfApiError(map);
            } on AppError {
              rethrow;
            }
          }
          lastApiError = AppError(AppErrorCode.unknown, detail: 'HTTP $status');
          break;
        }
        lastTransportError = err;
        // Only idempotent calls may fail over to the next approved host.
        if (!allowFailover) break;
      }
    }

    if (lastApiError != null) throw lastApiError;
    throw _mapDioError(lastTransportError);
  }

  Map<String, dynamic> _decodeBody(dynamic data) {
    final map = _tryDecode(data);
    if (map == null) {
      throw const AppError(AppErrorCode.unknown, detail: 'response is not JSON');
    }
    return map;
  }

  Map<String, dynamic>? _tryDecode(dynamic data) {
    if (data == null) return null;
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  void _throwIfApiError(Map<String, dynamic> map) {
    int? code;
    String? message;
    final rawCode = map['errorCode'] ?? (map['error'] is Map ? (map['error'] as Map)['errorCode'] : null);
    final rawMessage =
        map['errorMessage'] ?? (map['error'] is Map ? (map['error'] as Map)['errorMessage'] : null);
    if (rawCode is num) code = rawCode.toInt();
    if (rawCode is String) code = int.tryParse(rawCode);
    if (rawMessage != null) message = rawMessage.toString();
    if ((code != null && code != 0) || (message != null && message.isNotEmpty)) {
      logger?.warn('Windscribe error code=${code ?? '-'}');
      throw mapWindscribeError(code: code, message: message);
    }
  }

  AppError _mapDioError(DioException? err) {
    if (err == null) {
      return const AppError(AppErrorCode.network);
    }
    switch (err.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const AppError(AppErrorCode.timeout);
      case DioExceptionType.badCertificate:
        return const AppError(AppErrorCode.tlsError);
      case DioExceptionType.cancel:
        return const AppError(AppErrorCode.unknown, detail: 'request cancelled');
      case DioExceptionType.transformTimeout:
        return const AppError(AppErrorCode.timeout);
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        final text = (err.message ?? '').toLowerCase();
        if (text.contains('certificate') || text.contains('handshake') || text.contains('tls')) {
          return const AppError(AppErrorCode.tlsError);
        }
        return const AppError(AppErrorCode.network);
      case DioExceptionType.badResponse:
        return const AppError(AppErrorCode.unknown);
    }
  }

  // ---------------------------------------------------------------------
  // Endpoints
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> fetchLoginAuthToken({
    required String username,
    required String password,
  }) {
    return _send(
      method: 'POST',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _unauthQuery('AuthToken/login'),
      asset: false,
      body: <String, dynamic>{'username': username, 'password': password},
      allowFailover: false,
    );
  }

  Future<Map<String, dynamic>> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) {
    final body = <String, dynamic>{
      'username': username,
      'password': password,
      'session_type_id': WindscribeConstants.sessionTypeId,
    };
    if (secureToken != null && secureToken.isNotEmpty) {
      body['secure_token'] = secureToken;
      body['secure_token_sig'] = secureTokenSignature(secureToken);
    }
    if (twoFactorCode != null && twoFactorCode.isNotEmpty) {
      body['2fa_code'] = twoFactorCode;
    }
    if (captchaSolution != null) {
      body['captcha_solution'] = captchaSolution;
    }
    if (captchaTrail != null && captchaTrail.x.isNotEmpty && captchaTrail.x.length == captchaTrail.y.length) {
      body['captcha_trail'] = captchaTrail.toJson();
    }
    return _send(
      method: 'POST',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _unauthQuery('Session'),
      asset: false,
      body: body,
      allowFailover: false,
    );
  }

  Future<Map<String, dynamic>> getSession(String sessionAuthHash) {
    return _send(
      method: 'GET',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _authQuery('Session'),
      asset: false,
      bearer: sessionAuthHash,
      allowFailover: true,
    );
  }

  Future<void> deleteSession(String sessionAuthHash) async {
    await _send(
      method: 'DELETE',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _authQuery('Session'),
      asset: false,
      body: const <String, dynamic>{'session_type_id': WindscribeConstants.sessionTypeId},
      bearer: sessionAuthHash,
      allowFailover: false,
    );
  }

  Future<void> deleteSessionBestEffort(String sessionAuthHash) async {
    try {
      await deleteSession(sessionAuthHash);
    } catch (e) {
      logger?.warn('logout request failed (ignored)');
    }
  }

  Future<Map<String, dynamic>> getServerCredentials(String sessionAuthHash) {
    return _send(
      method: 'GET',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _authQuery('ServerCredentials'),
      asset: false,
      bearer: sessionAuthHash,
      allowFailover: true,
    );
  }

  Future<Map<String, dynamic>> getBestLocation(String sessionAuthHash) {
    return _send(
      method: 'GET',
      host: WindscribeConstants.apiHosts.first,
      pathAndQuery: _authQuery('BestLocation'),
      asset: false,
      bearer: sessionAuthHash,
      allowFailover: true,
    );
  }

  Future<Map<String, dynamic>> getServerList({
    required bool isPremium,
    required String locHash,
    List<String> alc = const <String>[],
  }) {
    final extra = <String, String>{};
    if (alc.isNotEmpty) {
      extra['alc'] = alc.join(',');
    }
    final path = _unauthQuery(
      'serverlist/chrome/${isPremium ? 1 : 0}/$locHash',
      extra: extra,
    );
    return _send(
      method: 'GET',
      host: WindscribeConstants.assetHosts.first,
      pathAndQuery: path,
      asset: true,
      allowFailover: true,
    );
  }

  /// Convenience helpers returning parsed models.
  Future<AuthTokenResult> loginToken({
    required String username,
    required String password,
  }) async {
    final json = await fetchLoginAuthToken(username: username, password: password);
    return WindscribeModels.parseAuthToken(json);
  }

  Future<ProxyCredentials> serverCredentials(String sessionAuthHash) async {
    final json = await getServerCredentials(sessionAuthHash);
    return WindscribeModels.parseProxyCredentials(json);
  }

  Future<ServerList> serverList({
    required bool isPremium,
    required String locHash,
    List<String> alc = const <String>[],
  }) async {
    final json = await getServerList(isPremium: isPremium, locHash: locHash, alc: alc);
    return WindscribeModels.parseServerList(json);
  }

  Future<BestLocation?> bestLocation(String sessionAuthHash) async {
    final json = await getBestLocation(sessionAuthHash);
    return WindscribeModels.parseBestLocation(json);
  }
}
