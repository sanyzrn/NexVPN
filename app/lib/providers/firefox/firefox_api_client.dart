import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/domain/app_error.dart';
import '../../core/logging/redacted_logger.dart';
import 'firefox_constants.dart';
import 'firefox_crypto.dart';
import 'firefox_error_mapper.dart';
import 'firefox_models.dart';

/// Hardened HTTP client for Mozilla FxA, Guardian, and the VPN server list.
///
/// Hardening:
/// - fixed HTTPS endpoints only (no dynamic discovery)
/// - no redirects (`followRedirects: false`)
/// - strict system-CA TLS validation (Dio default, never bypassed)
/// - bounded timeouts
/// - tokens are sent only in Hawk Authorization / Bearer headers and never
///   included in URLs or error messages
class FirefoxApiClient {
  FirefoxApiClient({
    Dio? dio,
    RedactedLogger? logger,
    DateTime Function()? now,
    String? fxaBase,
    String? oauthBase,
    String? guardianBase,
    String? serverListUrl,
  })  : _dio = _harden(dio ?? Dio()),
        _logger = logger,
        _now = now ?? DateTime.now,
        _fxaBase = fxaBase ?? FirefoxConstants.fxaBase,
        _oauthBase = oauthBase ?? FirefoxConstants.oauthBase,
        _guardianBase = guardianBase ?? FirefoxConstants.guardianBase,
        _serverListUrl = serverListUrl ?? FirefoxConstants.serverListUrl;

  static const int _maxResponseChars = 2 * 1024 * 1024;

  final Dio _dio;
  final RedactedLogger? _logger;
  final DateTime Function() _now;
  final String _fxaBase;
  final String _oauthBase;
  final String _guardianBase;
  final String _serverListUrl;

  static Dio _harden(Dio dio) {
    dio.options.followRedirects = false;
    dio.options.maxRedirects = 0;
    dio.options.validateStatus = (status) => status != null && status < 600;
    dio.options.connectTimeout = const Duration(seconds: 6);
    dio.options.receiveTimeout = const Duration(seconds: 10);
    dio.options.sendTimeout = const Duration(seconds: 6);
    return dio;
  }

  // -------------------------------------------------------------------------
  // FxA authentication
  // -------------------------------------------------------------------------

  /// Signs in with email/password using FxA onepw authPW.
  ///
  /// Automatically retries once without `verificationMethod` on errno 107 and
  /// once with the server-provided email on errno 120 (email case).
  Future<FirefoxLoginResponse> login({
    required String email,
    required String password,
  }) async {
    final normalized = email.trim().toLowerCase();
    if (normalized.isEmpty || password.isEmpty) {
      throw const AppError(AppErrorCode.invalidCredentials);
    }
    final authPw = await FirefoxCrypto.deriveAuthPw(email: normalized, password: password);
    var loginEmail = normalized;
    var includeVerificationMethod = true;
    FirefoxHttpException? lastError;
    for (var attempt = 0; attempt < 4; attempt++) {
      final payload = <String, dynamic>{
        'email': loginEmail,
        'authPW': authPw,
        if (includeVerificationMethod) 'verificationMethod': 'email-2fa',
      };
      final response = await _sendRaw(
        'POST',
        Uri.parse('$_fxaBase/account/login'),
        payload: payload,
      );
      if (_success(response)) {
        final parsed = FirefoxLoginResponse.fromJson(
          _bodyMap(response),
          fallbackEmail: loginEmail,
        );
        if (parsed.sessionToken.isEmpty) {
          throw const AppError(AppErrorCode.sessionCreationFailed);
        }
        return parsed;
      }
      final ex = _exception(response);
      lastError = ex;
      if (ex.errno == 120) {
        final serverEmail = ex.email?.trim().toLowerCase();
        if (serverEmail != null && serverEmail.isNotEmpty && serverEmail != loginEmail) {
          loginEmail = serverEmail;
          continue;
        }
      }
      if (ex.errno == 107 && includeVerificationMethod) {
        includeVerificationMethod = false;
        continue;
      }
      throw ex;
    }
    throw lastError ?? const FirefoxHttpException(status: 400);
  }

  Future<void> verifyEmailCode({
    required String sessionToken,
    required String code,
  }) async {
    final response = await _sendHawk(
      'POST',
      Uri.parse('$_fxaBase/session/verify_code'),
      sessionToken: sessionToken,
      payload: <String, dynamic>{'code': code},
    );
    if (!_success(response)) throw _exception(response);
  }

  Future<void> verifyTotp({
    required String sessionToken,
    required String code,
  }) async {
    final response = await _sendHawk(
      'POST',
      Uri.parse('$_fxaBase/session/verify/totp'),
      sessionToken: sessionToken,
      payload: <String, dynamic>{'code': code},
    );
    if (!_success(response)) throw _exception(response);
    final body = _bodyMap(response);
    if (body['success'] == false) {
      throw const FirefoxHttpException(status: 400, twoFactorRejected: true);
    }
  }

  Future<FirefoxOAuthTokens> createOAuthTokens(String sessionToken) async {
    final response = await _sendHawk(
      'POST',
      Uri.parse('$_fxaBase/oauth/token'),
      sessionToken: sessionToken,
      payload: <String, dynamic>{
        'client_id': FirefoxConstants.clientId,
        'grant_type': 'fxa-credentials',
        'scope': FirefoxConstants.scope,
        'access_type': 'offline',
      },
    );
    if (!_success(response)) throw _exception(response);
    try {
      return FirefoxOAuthTokens.fromJson(_bodyMap(response));
    } on FormatException {
      throw const AppError(AppErrorCode.sessionCreationFailed);
    }
  }

  Future<FirefoxOAuthTokens> refreshOAuthTokens(String refreshToken) async {
    final response = await _sendRaw(
      'POST',
      Uri.parse('$_oauthBase/token'),
      payload: <String, dynamic>{
        'client_id': FirefoxConstants.clientId,
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
        'scope': FirefoxConstants.scope,
      },
    );
    if (!_success(response)) throw _exception(response);
    try {
      return FirefoxOAuthTokens.fromJson(_bodyMap(response), fallbackRefreshToken: refreshToken);
    } on FormatException {
      throw const AppError(AppErrorCode.sessionInvalid);
    }
  }

  /// Destroys the short-lived FxA session token after OAuth issuance. Best
  /// effort only; failures never affect the completed sign-in.
  Future<void> destroySessionBestEffort(String sessionToken) async {
    try {
      await _sendHawk(
        'POST',
        Uri.parse('$_fxaBase/session/destroy'),
        sessionToken: sessionToken,
        payload: const <String, dynamic>{},
      );
    } catch (_) {}
  }

  // -------------------------------------------------------------------------
  // Guardian (VPN account + ProxyPass token)
  // -------------------------------------------------------------------------

  Future<GuardianStatus> getGuardianStatus(String accessToken) async {
    final response = await _guardianRequest(
      'GET',
      '/api/v1/fpn/status',
      accessToken: accessToken,
    );
    if (response.statusCode == 404) throw _exception(response);
    if (!_success(response)) throw _exception(response);
    return GuardianStatus.fromJson(_bodyMap(response));
  }

  Future<void> activateGuardian(String accessToken) async {
    final response = await _guardianRequest(
      'POST',
      '/api/v1/fpn/activate',
      accessToken: accessToken,
      payload: const <String, dynamic>{},
    );
    if (!_success(response)) throw _exception(response);
  }

  Future<GuardianToken> getGuardianToken(String accessToken) async {
    final response = await _guardianRequest(
      'GET',
      '/api/v1/fpn/token',
      accessToken: accessToken,
    );
    if (!_success(response)) throw _exception(response);
    final token = (_bodyMap(response)['token'] ?? '').toString();
    if (token.isEmpty) {
      throw const AppError(AppErrorCode.serverUnavailable);
    }
    final unlimitedHeader = (_header(response, 'x-quota-unlimited') ?? '').toLowerCase();
    final unlimited = unlimitedHeader == 'true' || unlimitedHeader == '1';
    int? parseQuota(String name) {
      final raw = _header(response, name);
      if (raw == null || raw.isEmpty) return null;
      return int.tryParse(raw);
    }

    final limit = parseQuota('x-quota-limit');
    final remaining = parseQuota('x-quota-remaining');
    return GuardianToken(
      token: token,
      quota: FirefoxQuota(
        limitBytes: limit != null && limit >= 0 ? limit : null,
        remainingBytes: remaining != null && remaining >= 0 ? remaining : null,
        unlimited: unlimited,
        reset: _header(response, 'x-quota-reset'),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Remote Settings server list
  // -------------------------------------------------------------------------

  Future<FirefoxServerList> fetchServerList() async {
    final response = await _sendRaw('GET', Uri.parse(_serverListUrl));
    if (!_success(response)) throw _exception(response);
    final decoded = _decodeAny(response);
    if (decoded is! Map) throw const AppError(AppErrorCode.serverUnavailable);
    final list = FirefoxServerList.fromJson(Map<String, dynamic>.from(decoded));
    if (list.records.isEmpty) throw const AppError(AppErrorCode.serverUnavailable);
    return list;
  }

  // -------------------------------------------------------------------------
  // Low-level hardened request helpers
  // -------------------------------------------------------------------------

  Future<Response<dynamic>> _sendRaw(
    String method,
    Uri uri, {
    Map<String, dynamic>? payload,
    Map<String, String>? extraHeaders,
  }) =>
      _send(method, uri, bodyString: payload == null ? null : jsonEncode(payload), extraHeaders: extraHeaders);

  Future<Response<dynamic>> _send(
    String method,
    Uri uri, {
    String? bodyString,
    Map<String, String>? extraHeaders,
  }) async {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Accept-Encoding': 'identity',
      'User-Agent': FirefoxConstants.userAgent,
      if (bodyString != null) 'Content-Type': 'application/json',
      ...?extraHeaders,
    };
    try {
      final response = await _dio.request<dynamic>(
        uri.toString(),
        data: bodyString,
        options: Options(
          method: method,
          headers: headers,
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (status) => status != null && status < 600,
        ),
      );
      final data = response.data;
      if (data is String && data.length > _maxResponseChars) {
        throw const AppError(AppErrorCode.serverUnavailable);
      }
      return response;
    } on DioException catch (err) {
      switch (err.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          throw const AppError(AppErrorCode.timeout);
        case DioExceptionType.badCertificate:
          throw const AppError(AppErrorCode.tlsError);
        case DioExceptionType.connectionError:
          throw const AppError(AppErrorCode.network);
        default:
          throw const AppError(AppErrorCode.network);
      }
    }
  }

  Future<Response<dynamic>> _sendHawk(
    String method,
    Uri uri, {
    required String sessionToken,
    Map<String, dynamic>? payload,
  }) async {
    final credentials = FirefoxCrypto.deriveHawkCredentials(sessionToken);
    final bodyString = payload == null ? null : jsonEncode(payload);
    var ts = _now().toUtc().millisecondsSinceEpoch ~/ 1000;
    var nonce = FirefoxCrypto.generateNonce();
    Future<Response<dynamic>> attempt() => _send(
          method,
          uri,
          bodyString: bodyString,
          extraHeaders: <String, String>{
            'Authorization': FirefoxCrypto.hawkHeader(
              credentials: credentials,
              method: method,
              uri: uri,
              body: bodyString,
              ts: ts,
              nonce: nonce,
            ),
          },
        );
    var response = await attempt();
    if (!_success(response) && response.statusCode != 451) {
      final ex = _exception(response);
      if (ex.errno == 111 && ex.serverTime != null) {
        final rawTime = ex.serverTime!;
        ts = rawTime > 100000000000 ? (rawTime / 1000).floor() : rawTime.toInt();
        nonce = FirefoxCrypto.generateNonce();
        response = await attempt();
      }
    }
    return response;
  }

  Future<Response<dynamic>> _guardianRequest(
    String method,
    String path, {
    required String accessToken,
    Map<String, dynamic>? payload,
  }) async {
    final headers = <String, String>{
      'Authorization': 'Bearer $accessToken',
      'Cache-Control': 'max-age=0',
      'Pragma': 'no-cache',
    };
    var response = await _sendRaw(
      method,
      Uri.parse('$_guardianBase$path'),
      payload: payload,
      extraHeaders: headers,
    );
    // Region/CDN edge nodes may reject the normalized path with 451; retry
    // once with the doubled-slash variant used by the Firefox client.
    if (response.statusCode == 451) {
      response = await _sendRaw(
        method,
        Uri.parse('$_guardianBase/$path'),
        payload: payload,
        extraHeaders: headers,
      );
    }
    return response;
  }

  bool _success(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    return status >= 200 && status < 300;
  }

  dynamic _decodeAny(Response<dynamic> response) {
    final data = response.data;
    if (data is Map || data is List) return data;
    if (data is String && data.trim().isNotEmpty) {
      try {
        return jsonDecode(data);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Map<String, dynamic> _bodyMap(Response<dynamic> response) {
    final decoded = _decodeAny(response);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return const <String, dynamic>{};
  }

  String? _header(Response<dynamic> response, String name) {
    final lower = name.toLowerCase();
    for (final entry in response.headers.map.entries) {
      if (entry.key.toLowerCase() == lower && entry.value.isNotEmpty) {
        return entry.value.first.trim();
      }
    }
    return null;
  }

  FirefoxHttpException _exception(Response<dynamic> response) {
    final body = _bodyMap(response);
    final rawServerTime = body['serverTime'] ?? body['server_time'];
    final serverTime = rawServerTime is num
        ? rawServerTime
        : (rawServerTime == null ? null : num.tryParse(rawServerTime.toString()));
    return FirefoxHttpException(
      status: response.statusCode ?? 0,
      errno: (body['errno'] as num?)?.toInt() ?? int.tryParse('${body['errno'] ?? ''}'),
      email: body['email']?.toString(),
      serverTime: serverTime,
      retryAfter: _header(response, 'retry-after'),
    );
  }

  void logFailure(String context, Object error) {
    _logger?.warn('$context failed: ${RedactedLogger.redact(error.toString())}');
  }
}
