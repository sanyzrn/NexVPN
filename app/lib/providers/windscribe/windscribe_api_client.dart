import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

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
/// - static host allowlist (`windscribe.com`, `totallyacdn.com`), keeping API
///   and asset hosts separate
/// - optional dynamic API base domain discovery ONLY via strict-TLS DoH TXT
///   lookup of Windscribe's official `dynamic-api-host.windscribe.com` record
///   (matching `Windscribe/browser-extension-mv3/src/api/doh.ts`), strictly
///   validated as a public FQDN and cached in memory with a TTL
/// - remembers the last working base domain so subsequent calls avoid stalling
///   on a blocked primary domain
/// - no redirects (`followRedirects: false`, `maxRedirects: 0`)
/// - HTTPS only, strict system-CA TLS validation (never bypassed)
/// - bounded timeouts; non-idempotent POST calls only fail over on
///   pre-transmission errors (`connectionTimeout`,
///   `badCertificate`), never on `receiveTimeout`/`sendTimeout`
class WindscribeApiClient {
  WindscribeApiClient({
    Dio? dio,
    Dio? dohDio,
    this.logger,
    Future<String?> Function()? dynamicDomainResolver,
    DateTime Function()? now,
    bool enableDynamicDiscovery = WindscribeConstants.allowDynamicApiDiscovery,
  })  : _dio = _harden(dio ?? Dio()),
        _dohDio = _hardenDoh(dohDio ?? Dio()),
        _dynamicDomainResolver = dynamicDomainResolver,
        _now = now ?? DateTime.now,
        _enableDynamicDiscovery = enableDynamicDiscovery;

  final Dio _dio;
  final Dio _dohDio;
  final Future<String?> Function()? _dynamicDomainResolver;
  final DateTime Function() _now;
  final bool _enableDynamicDiscovery;
  RedactedLogger? logger;

  String? _workingBaseDomain;
  DateTime? _workingUntil;
  int _networkEpoch = 0;
  final _retryAfter = <String, DateTime>{};

  Never _rateLimited(String key, Headers headers) {
    final raw = headers['retry-after']?.first.trim() ?? '';
    final now = _now();
    DateTime until;
    try {
      final seconds = int.tryParse(raw);
      until = seconds == null ? HttpDate.parse(raw) :
          now.add(Duration(seconds: seconds.clamp(1, 86400)));
    } catch (_) {
      until = now.add(const Duration(seconds: 30));
    }
    _retryAfter[key] = until;
    throw const AppError(AppErrorCode.rateLimited);
  }
  String? _dynamicBaseDomain;
  DateTime? _dynamicExpiresAt;
  Future<String?>? _inFlightDiscovery;

  static final RegExp _domainLabelRe = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final RegExp _ipv4LiteralRe = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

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

  static Dio _hardenDoh(Dio dio) {
    dio.options.followRedirects = false;
    dio.options.maxRedirects = 0;
    dio.options.validateStatus = (status) => status != null && status < 600;
    dio.options.connectTimeout = const Duration(seconds: 3);
    dio.options.receiveTimeout = const Duration(seconds: 4);
    dio.options.sendTimeout = const Duration(seconds: 3);
    dio.options.responseType = ResponseType.json;
    return dio;
  }

  /// Extra verified Windscribe API/asset hostnames discovered via DoH TXT so
  /// the tunnel's `remote-dns` rules can route them cleanly through the proxy.
  List<String> get activeExtraApiDomains {
    final dyn = _freshDynamicBaseDomain();
    if (dyn == null || WindscribeConstants.baseDomains.contains(dyn)) {
      return const <String>[];
    }
    return <String>['api.$dyn', 'assets.$dyn'];
  }

  void resetWorkingDomain() {
    _networkEpoch++;
    _inFlightDiscovery = null;
    _dynamicBaseDomain = null;
    _dynamicExpiresAt = null;
    _workingBaseDomain = null;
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
  // Host allowlist, TXT validation, and DoH dynamic API discovery
  // ---------------------------------------------------------------------

  /// Strictly validates a base domain returned by the official DoH TXT record
  /// (`dynamic-api-host.windscribe.com`). Rejects IP literals, schemes, paths,
  /// ports, wildcards, whitespace, localhost, and malformed labels.
  static String? validateDynamicBaseDomain(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.isEmpty) return null;
    // DoH JSON TXT values are typically quoted, e.g. `"example.com"`.
    // Handle multi-chunk quoted strings cleanly by stripping quotes only when
    // balanced on chunks.
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      final unquoted = s.replaceAll('"', '').trim();
      s = unquoted;
    }
    s = s.toLowerCase();
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    if (s.isEmpty || s.length > 253) return null;
    if (s.contains('://') ||
        s.contains('/') ||
        s.contains(':') ||
        s.contains('*') ||
        s.contains(' ') ||
        s.contains('\t') ||
        s.contains('@') ||
        s.contains('?')) {
      return null;
    }
    if (_ipv4LiteralRe.hasMatch(s)) return null;
    if (s == 'localhost' ||
        s.endsWith('.localhost') ||
        s.endsWith('.local') ||
        s.endsWith('.internal') ||
        s.endsWith('.invalid') ||
        s.endsWith('.test') ||
        s.endsWith('.example')) {
      return null;
    }
    final labels = s.split('.');
    if (labels.length < 2) return null;
    for (final label in labels) {
      if (!_domainLabelRe.hasMatch(label)) return null;
    }
    // Reject bare `api.`/`assets.` prefixes so we always compose them cleanly.
    if (s.startsWith('api.') || s.startsWith('assets.')) return null;
    return s;
  }

  String? _freshDynamicBaseDomain() {
    final domain = _dynamicBaseDomain;
    final exp = _dynamicExpiresAt;
    if (domain == null || exp == null) return null;
    if (!_now().isBefore(exp)) {
      _dynamicBaseDomain = null;
      _dynamicExpiresAt = null;
      return null;
    }
    return domain;
  }

  bool _isApprovedStaticHost(String host, {required bool asset}) {
    final allow = asset ? WindscribeConstants.assetHosts : WindscribeConstants.apiHosts;
    return allow.contains(host);
  }

  /// Returns the ordered static approved hosts starting with [host]. Throws
  /// when [host] is not on the exact static allowlist (dynamic or user hosts
  /// are rejected here and handled only through validated DoH discovery).
  List<String> candidatesFor(String host, {required bool asset}) {
    final allow = asset ? WindscribeConstants.assetHosts : WindscribeConstants.apiHosts;
    if (!allow.contains(host)) {
      throw AppError(AppErrorCode.unknown, detail: 'host is not approved: $host');
    }
    return <String>[host, ...allow.where((h) => h != host)];
  }

  List<String> _orderedStaticHosts(String defaultHost, {required bool asset}) {
    final base = candidatesFor(defaultHost, asset: asset);
    final working = _workingBaseDomain;
    if (working == null) return base;
    final preferred = asset ? 'assets.$working' : 'api.$working';
    if (!base.contains(preferred)) return base;
    return <String>[preferred, ...base.where((h) => h != preferred)];
  }

  String _baseDomainOf(String host, {required bool asset}) {
    final prefix = asset ? 'assets.' : 'api.';
    return host.startsWith(prefix) ? host.substring(prefix.length) : host;
  }

  Future<String?> _discoverDynamicBaseDomain() async {
    if (!_enableDynamicDiscovery) return null;
    final cached = _freshDynamicBaseDomain();
    if (cached != null) return cached;
    final inFlight = _inFlightDiscovery;
    if (inFlight != null) return inFlight;

    final future = _runDynamicDiscovery(_networkEpoch);
    _inFlightDiscovery = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightDiscovery, future)) {
        _inFlightDiscovery = null;
      }
    }
  }

  Future<String?> _runDynamicDiscovery(int epoch) async {
    String? raw;
    if (_dynamicDomainResolver != null) {
      try {
        raw = await _dynamicDomainResolver();
      } catch (_) {
        raw = null;
      }
      if (epoch != _networkEpoch) return null;
      final valid = validateDynamicBaseDomain(raw);
      if (valid != null) {
        _dynamicBaseDomain = valid;
        _dynamicExpiresAt = _now().add(WindscribeConstants.dynamicDomainTtl);
        logger?.info('dynamic API domain discovered via TXT');
      }
      return valid;
    }

    // Query Windscribe's official `dynamic-api-host.windscribe.com` TXT record
    // across public strict-TLS DoH JSON endpoints with bounded parallel racing.
    final cancelToken = CancelToken();
    final completer = Completer<String?>();
    var remaining = WindscribeConstants.dohTxtEndpoints.length;

    void finish(String? value) {
      if (completer.isCompleted) return;
      if (value != null) {
        completer.complete(value);
        if (!cancelToken.isCancelled) cancelToken.cancel('resolved');
        return;
      }
      remaining--;
      if (remaining <= 0) {
        completer.complete(null);
      }
    }

    for (final endpoint in WindscribeConstants.dohTxtEndpoints) {
      unawaited(() async {
        try {
          final uri = Uri.parse(
            '$endpoint?name=${Uri.encodeQueryComponent(WindscribeConstants.dynamicApiTxtRecord)}&type=TXT',
          );
          if (uri.scheme != 'https') {
            finish(null);
            return;
          }
          final response = await _dohDio.get<dynamic>(
            uri.toString(),
            cancelToken: cancelToken,
            options: Options(headers: const <String, String>{'Accept': 'application/dns-json'}),
          );
          final status = response.statusCode ?? 0;
          if (status != 200 || response.redirects.isNotEmpty) {
            finish(null);
            return;
          }
          final map = _tryDecode(response.data);
          final answers = map?['Answer'];
          if (answers is List) {
            for (final ans in answers) {
              if (ans is! Map) continue;
              final type = (ans['type'] as num?)?.toInt();
              // DNS TXT record type is 16.
              if (type != 16 || map?['Status'] != 0) continue;
              final owner = ans['name']?.toString().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
              if (owner != WindscribeConstants.dynamicApiTxtRecord) continue;
              final valid = validateDynamicBaseDomain(ans['data']?.toString());
              if (valid != null) {
                finish(valid);
                return;
              }
            }
          }
          finish(null);
        } catch (_) {
          finish(null);
        }
      }());
    }

    final discovered = await completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () {
        if (!cancelToken.isCancelled) cancelToken.cancel('timeout');
        return null;
      },
    );
    if (epoch != _networkEpoch) return null;
    if (discovered != null) {
      _dynamicBaseDomain = discovered;
      _dynamicExpiresAt = _now().add(WindscribeConstants.dynamicDomainTtl);
      logger?.info('dynamic API domain discovered via DoH TXT');
    } else {
      logger?.warn('dynamic API DoH discovery unavailable');
    }
    return discovered;
  }

  /// True only for pre-transmission failures where retrying a POST on an
  /// alternate approved host cannot cause duplicate server-side execution.
  bool _isSafePreSendError(DioException err) {
    // A generic socket reset may arrive after the server processed a POST.
    return err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.badCertificate;
  }

  // ---------------------------------------------------------------------
  // Core request with allowlist, redirect rejection, and failover
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> _send({
    required String method,
    required String host,
    required String pathAndQuery,
    required bool asset,
    Map<String, dynamic>? body,
    String? bearer,
    required bool allowFailover,
    bool allowPreSendFailover = false,
  }) async {
    final epoch = _networkEpoch;
    final limitKey = asset ? 'assets' : 'api';
    final limit = _retryAfter[limitKey];
    if (limit != null && _now().isBefore(limit)) {
      throw const AppError(AppErrorCode.rateLimited);
    }
    if (_workingUntil != null && !_now().isBefore(_workingUntil!)) {
      _workingBaseDomain = null;
    }
    final staticHosts = _orderedStaticHosts(host, asset: asset);
    final attemptHosts = (allowFailover || allowPreSendFailover) ? staticHosts : <String>[staticHosts.first];
    final triedHosts = <String>{};
    DioException? lastTransportError;
    AppError? lastApiError;
    var allowDynamicAfterStatic = false;

    Future<(Map<String, dynamic>?, bool)> attemptHost(String candidate, {required bool isDynamic}) async {
      triedHosts.add(candidate);
      final uri = Uri.parse('https://$candidate/$pathAndQuery');
      if (uri.scheme != 'https') {
        throw const AppError(AppErrorCode.unknown, detail: 'request destination rejected');
      }
      if (!isDynamic && !_isApprovedStaticHost(uri.host, asset: asset)) {
        throw const AppError(AppErrorCode.unknown, detail: 'request destination rejected');
      }
      if (isDynamic && uri.host != candidate) {
        throw const AppError(AppErrorCode.unknown, detail: 'request destination rejected');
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
          options: Options(method: method, headers: headers, responseType: ResponseType.plain),
        );
        final status = response.statusCode ?? 0;
        if (status >= 300 && status < 400) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        if (response.redirects.isNotEmpty) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        if (status == 429) _rateLimited(limitKey, response.headers);
        if (status >= 500) {
          lastApiError = AppError(AppErrorCode.serverUnavailable, detail: 'HTTP $status');
          return (null, allowFailover);
        }
        final decoded = _tryDecode(response.data);
        if (decoded != null) {
          _throwIfApiError(decoded);
        }
        final map = decoded ?? _decodeBody(response.data);
        if (status >= 400) {
          throw AppError(AppErrorCode.unknown, detail: 'HTTP $status');
        }
        if (epoch == _networkEpoch) {
          _workingBaseDomain = _baseDomainOf(candidate, asset: asset);
          _workingUntil = _now().add(const Duration(minutes: 15));
        }
        return (map, true);
      } on DioException catch (err) {
        final status = err.response?.statusCode;
        if (status != null && status >= 300 && status < 400) {
          throw const AppError(AppErrorCode.unknown, detail: 'redirect rejected');
        }
        if (status == 429) _rateLimited(limitKey, err.response!.headers);
        if (err.response != null) {
          final statusCode = status ?? 0;
          if (statusCode >= 500) {
            lastApiError = AppError(AppErrorCode.serverUnavailable, detail: 'HTTP $statusCode');
            return (null, allowFailover);
          }
          final map = _tryDecode(err.response?.data);
          if (map != null) {
            try {
              _throwIfApiError(map);
            } on AppError {
              rethrow;
            }
          }
          lastApiError = AppError(AppErrorCode.unknown, detail: 'HTTP $statusCode');
          return (null, false);
        }
        lastTransportError = err;
        final canRetry = allowFailover || (allowPreSendFailover && _isSafePreSendError(err));
        return (null, canRetry);
      }
    }

    // If a validated DoH-discovered dynamic domain is currently the last
    // working base domain, try it first so restricted ISPs don't stall on
    // blocked static hosts on every single request.
    final freshDyn = _freshDynamicBaseDomain();
    if (_enableDynamicDiscovery &&
        (allowFailover || allowPreSendFailover) &&
        freshDyn != null &&
        _workingBaseDomain == freshDyn &&
        !WindscribeConstants.baseDomains.contains(freshDyn)) {
      final dynHost = asset ? 'assets.$freshDyn' : 'api.$freshDyn';
      final (map, shouldContinue) = await attemptHost(dynHost, isDynamic: true);
      if (map != null) return map;
      if (!shouldContinue) {
        if (lastApiError != null) throw lastApiError!;
        throw _mapDioError(lastTransportError);
      }
      _dynamicBaseDomain = null;
      _dynamicExpiresAt = null;
      _workingBaseDomain = null;
    }

    for (final candidate in attemptHosts) {
      final (map, shouldContinue) = await attemptHost(candidate, isDynamic: false);
      if (map != null) return map;
      if (!shouldContinue) {
        if (lastApiError != null) throw lastApiError!;
        throw _mapDioError(lastTransportError);
      }
      allowDynamicAfterStatic = true;
    }

    // All static hosts failed with transport/DNS/TLS errors: try the cached or
    // freshly discovered dynamic Windscribe API base domain (strict TLS).
    if (allowDynamicAfterStatic && (lastApiError == null || allowFailover) && _enableDynamicDiscovery) {
      final dynBase = await _discoverDynamicBaseDomain();
      if (dynBase != null) {
        final dynHost = asset ? 'assets.$dynBase' : 'api.$dynBase';
        if (!triedHosts.contains(dynHost)) {
          final (map, _) = await attemptHost(dynHost, isDynamic: true);
          if (map != null) return map;
          // Invalidate cached dynamic domain if it stopped working so a later
          // attempt can re-query the TXT record.
          _dynamicBaseDomain = null;
          _dynamicExpiresAt = null;
          if (_workingBaseDomain == dynBase) _workingBaseDomain = null;
        }
      }
    }

    if (lastApiError != null) throw lastApiError!;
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
    final rawMessage = map['errorMessage'] ??
        (map['error'] is Map ? (map['error'] as Map)['errorMessage'] : null) ??
        map['errorDescription'];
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
        final text = ('${err.message ?? ''} ${err.error ?? ''}').toLowerCase();
        if (text.contains('certificate') ||
            text.contains('handshake') ||
            text.contains('tls') ||
            text.contains('x509')) {
          return const AppError(AppErrorCode.tlsError);
        }
        if (text.contains('failed host lookup') ||
            text.contains('no such host') ||
            text.contains('name or service not known')) {
          return const AppError(AppErrorCode.dnsError);
        }
        if (text.contains('connection refused') ||
            text.contains('connection reset') ||
            text.contains('network is unreachable') ||
            text.contains('no route to host')) {
          return const AppError(AppErrorCode.tcpError);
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
      allowPreSendFailover: true,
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
      allowPreSendFailover: true,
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
