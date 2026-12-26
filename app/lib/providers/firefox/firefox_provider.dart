import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/config/singbox_config_builder.dart';
import '../../core/domain/app_error.dart';
import '../../core/domain/provider_metadata.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';
import '../../core/logging/redacted_logger.dart';
import '../../core/storage/secure_credential_store.dart';
import 'firefox_api_client.dart';
import 'firefox_config_builder.dart';
import 'firefox_constants.dart';
import 'firefox_error_mapper.dart';
import 'firefox_models.dart';

class _PendingLogin {
  const _PendingLogin({required this.email, required this.method});
  final String email;
  final String? method;
}

/// Firefox IP Protection provider backed by Mozilla FxA OAuth and Guardian.
///
/// Flow:
/// 1. FxA onepw login (password stays in transient memory only).
/// 2. Optional email-code / TOTP verification tied to the in-memory sessionToken.
/// 3. Hawk-signed OAuth token issuance (`fxa-credentials`, offline refresh token).
/// 4. Guardian status/activation and short-lived ProxyPass bearer JWT.
/// 5. HTTPS CONNECT tunnel with `Proxy-Authorization: Bearer <ProxyPass>`.
class FirefoxIpProtectionProvider implements VpnProvider {
  FirefoxIpProtectionProvider({
    required FirefoxApiClient client,
    required CredentialStore store,
    RedactedLogger? logger,
    DateTime Function()? now,
  })  : _client = client,
        _store = store,
        _logger = logger,
        _now = now ?? DateTime.now;

  final FirefoxApiClient _client;
  final CredentialStore _store;
  final RedactedLogger? _logger;
  final DateTime Function() _now;
  final FirefoxConfigBuilder _builder = FirefoxConfigBuilder();
  final Map<String, _PendingLogin> _pending = <String, _PendingLogin>{};

  // Serializes OAuth refresh and Guardian token issuance across restore,
  // background refresh, connect, latency and auto-switch callers. FxA refresh
  // tokens rotate on use, so two concurrent refreshes would race and one
  // could invalidate the other (and wrongly sign the user out).
  Future<void> _tokenTail = Future<void>.value();

  Future<T> _withTokenLock<T>(Future<T> Function() action) {
    final result = _tokenTail.then((_) => action());
    _tokenTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  VpnProviderId get providerId => VpnProviderId.firefoxIpProtection;

  @override
  ProviderMetadata get metadata => const ProviderMetadata(
        id: VpnProviderId.firefoxIpProtection,
        displayName: 'Firefox IP Protection',
        protocolName: 'Firefox VPN',
        supportsCaptcha: false,
        supportsPortSelection: false,
      );

  @override
  int get defaultPort => FirefoxConstants.defaultPort;

  @override
  List<int> candidatePorts({
    required ProxyPortMode portMode,
    int? workingPort,
    ServerNode? node,
  }) {
    final nodePort = node?.port ?? 0;
    if (nodePort == 0) return const <int>[FirefoxConstants.defaultPort];
    if (FirefoxConstants.supportedPorts.contains(nodePort)) return <int>[nodePort];
    return const <int>[];
  }

  @override
  String buildTunnelConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
  }) {
    _requirePortMatches(node, port);
    final token = credentials.bearerToken;
    if (token == null || token.trim().isEmpty) {
      throw const AppError(AppErrorCode.proxyAuthRequired, detail: 'missing bearer token');
    }
    return _builder.buildJson(
      hostname: node.hostname,
      bearerToken: token,
      port: port,
      siblingHostnames: siblingHostnames,
      extraRemoteDomains: extraRemoteDomains,
      tunAddress: tunAddress,
    );
  }

  @override
  String buildProbeConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
  }) {
    _requirePortMatches(node, port);
    final token = credentials.bearerToken;
    if (token == null || token.trim().isEmpty) {
      throw const AppError(AppErrorCode.proxyAuthRequired, detail: 'missing bearer token');
    }
    return _builder.buildProbeJson(
      hostname: node.hostname,
      bearerToken: token,
      port: port,
      siblingHostnames: siblingHostnames,
      extraRemoteDomains: extraRemoteDomains,
    );
  }

  void _requirePortMatches(ServerNode node, int port) {
    if (!FirefoxConstants.supportedPorts.contains(port)) {
      throw AppError(AppErrorCode.coreStartFailed, detail: 'unsupported Firefox port');
    }
    if (node.port > 0 && node.port != port) {
      throw AppError(AppErrorCode.coreStartFailed, detail: 'server port mismatch');
    }
  }

  @override
  List<String> get extraRemoteDomains => const <String>[];

  // -------------------------------------------------------------------------
  // Authentication
  // -------------------------------------------------------------------------

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    try {
      final response = await _client.login(email: username, password: password);
      final email = response.email.trim().toLowerCase();
      if (response.verified) {
        final session = await _completeFromSessionToken(
          sessionToken: response.sessionToken,
          email: email,
          loginUid: response.uid,
        );
        return LoginResult(outcome: LoginOutcome.authenticated, session: session);
      }
      final method = (response.verificationMethod ?? '').trim().isNotEmpty
          ? response.verificationMethod!.trim()
          : 'email-2fa';
      _rememberPending(response.sessionToken, _PendingLogin(email: email, method: method));
      if (twoFactorCode != null && twoFactorCode.trim().isNotEmpty) {
        return await _submitCode(
          sessionToken: response.sessionToken,
          email: email,
          method: method,
          code: twoFactorCode.trim(),
        );
      }
      _logger?.info('Firefox login requires verification ($method)');
      return LoginResult(
        outcome: LoginOutcome.requiresTwoFactor,
        secureToken: response.sessionToken,
      );
    } on FirefoxHttpException catch (err) {
      throw mapFirefoxError(err, credentialStep: true);
    }
  }

  @override
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) async {
    final token = secureToken?.trim() ?? '';
    if (token.isEmpty) {
      return startLogin(
        username: username,
        password: password,
        twoFactorCode: twoFactorCode,
      );
    }
    final pending = _pending[token];
    final email = pending?.email ?? username.trim().toLowerCase();
    final code = twoFactorCode?.trim() ?? '';
    if (code.isEmpty) {
      _logger?.info('Firefox verification code missing');
      return const LoginResult(outcome: LoginOutcome.requiresTwoFactor, secureToken: null);
    }
    return _submitCode(
      sessionToken: token,
      email: email,
      method: pending?.method,
      code: code,
    );
  }

  void _rememberPending(String token, _PendingLogin pending) {
    if (_pending.length >= 8) {
      _pending.remove(_pending.keys.first);
    }
    _pending[token] = pending;
  }

  Future<LoginResult> _submitCode({
    required String sessionToken,
    required String email,
    required String? method,
    required String code,
  }) async {
    try {
      if (method == 'totp-2fa') {
        await _client.verifyTotp(sessionToken: sessionToken, code: code);
      } else {
        try {
          await _client.verifyEmailCode(sessionToken: sessionToken, code: code);
        } on FirefoxHttpException catch (emailErr) {
          if (emailErr.status == 429 ||
              emailErr.status >= 500 ||
              emailErr.errno == 110 ||
              emailErr.errno == 108) {
            rethrow;
          }
          final codeRejected = emailErr.status == 400 ||
              emailErr.status == 401 ||
              emailErr.errno == 105 ||
              emailErr.errno == 121 ||
              emailErr.twoFactorRejected;
          if (!codeRejected) rethrow;
          // Accounts with an authenticator app can receive a TOTP prompt;
          // try that endpoint before reporting the code as invalid.
          await _client.verifyTotp(sessionToken: sessionToken, code: code);
        }
      }
    } on FirefoxHttpException catch (err) {
      if (err.status == 429) throw mapFirefoxError(err);
      if (err.errno == 110 || err.errno == 108) {
        _pending.remove(sessionToken);
        return const LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: null,
          error: AppError(AppErrorCode.sessionInvalid),
        );
      }
      final codeRejected = err.status == 400 ||
          err.status == 401 ||
          err.errno == 105 ||
          err.errno == 121 ||
          err.twoFactorRejected;
      if (codeRejected) {
        _logger?.warn('Firefox verification code rejected');
        return LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: sessionToken,
          error: const AppError(AppErrorCode.twoFactorInvalid),
        );
      }
      throw mapFirefoxError(err, twoFactorStep: true);
    }

    _pending.remove(sessionToken);
    final session = await _completeFromSessionToken(
      sessionToken: sessionToken,
      email: email,
    );
    _logger?.info('Firefox login ok');
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }

  Future<AuthSession> _completeFromSessionToken({
    required String sessionToken,
    required String email,
    String loginUid = '',
  }) async {
    try {
      final tokens = await _client.createOAuthTokens(sessionToken);
      unawaited(_client.destroySessionBestEffort(sessionToken));
      return await _buildInitialSession(email: email, tokens: tokens, loginUid: loginUid);
    } on FirefoxHttpException catch (err) {
      throw mapFirefoxError(err);
    }
  }

  Future<AuthSession> _buildInitialSession({
    required String email,
    required FirefoxOAuthTokens tokens,
    required String loginUid,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final expiresIn = tokens.expiresIn > 0 ? Duration(seconds: tokens.expiresIn) : FirefoxConstants.tokenValidityFallback;
    final base = AuthSession(
      providerId: providerId,
      username: normalizedEmail,
      sessionAuthHash: loginUid.isNotEmpty
          ? loginUid
          : sha256.convert(utf8.encode(normalizedEmail)).toString(),
      isPremium: false,
      status: 1,
      trafficUsed: 0,
      trafficMax: -1,
      locHash: '',
      alc: const <String>[],
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      accessTokenExpiresAt: _now().toUtc().add(expiresIn),
    );
    final statusRes = await _loadStatus(base, useStoredTokens: false);
    return _buildSessionFromStatus(statusRes.session, statusRes.status, useStoredTokens: false);
  }

  @override
  Future<AuthSession?> restoreSession() => _withTokenLock(() async {
        // Refuse inconsistent storage rather than silently restoring a
        // different account's cached metadata.
        final hash = await _store.readSessionAuthHash(provider: providerId);
        final cached = await _store.readCachedSession(provider: providerId);
        if (hash == null || cached == null || cached.sessionAuthHash != hash) {
          if (hash != null || cached != null) {
            await _store.clearAll(provider: providerId);
          }
          return null;
        }
        return _refreshSessionInternal(cached);
      });

  @override
  Future<AuthSession> refreshSession(AuthSession session) =>
      _withTokenLock(() => _refreshSessionInternal(session));

  Future<AuthSession> _refreshSessionInternal(AuthSession input) async {
    if (input.providerId != providerId) {
      throw const AppError(AppErrorCode.sessionInvalid);
    }
    final statusRes = await _loadStatus(input);
    return _buildSessionFromStatus(statusRes.session, statusRes.status);
  }

  Future<({AuthSession session, GuardianStatus status})> _loadStatus(
    AuthSession input, {
    bool useStoredTokens = true,
  }) async {
    var session = useStoredTokens ? await _preferStoredTokens(input) : input;
    var refreshed = false;
    var activated = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        if (session.accessToken == null || session.accessToken!.isEmpty || _needsRefresh(session)) {
          session = await _refreshOAuth(session);
        }
        final status = await _client.getGuardianStatus(session.accessToken!);
        return (session: session, status: status);
      } on FirefoxHttpException catch (err) {
        if (err.status == 401 && !refreshed) {
          refreshed = true;
          session = await _refreshOAuth(session);
          continue;
        }
        if ((err.status == 403 || err.status == 404) && !activated) {
          activated = true;
          try {
            await _activate(session);
          } on FirefoxHttpException catch (actErr) {
            if (actErr.status == 401 && !refreshed) {
              refreshed = true;
              session = await _refreshOAuth(session);
              continue;
            }
            throw mapFirefoxError(actErr);
          }
          continue;
        }
        throw mapFirefoxError(err);
      }
    }
    throw const AppError(AppErrorCode.notAvailable);
  }

  Future<({AuthSession session, GuardianToken? pass, bool quotaExceeded})> _loadToken(
    AuthSession input, {
    bool useStoredTokens = true,
  }) async {
    var session = useStoredTokens ? await _preferStoredTokens(input) : input;
    var refreshed = false;
    var activated = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        if (session.accessToken == null || session.accessToken!.isEmpty || _needsRefresh(session)) {
          session = await _refreshOAuth(session);
        }
        final pass = await _client.getGuardianToken(session.accessToken!);
        return (session: session, pass: pass, quotaExceeded: false);
      } on FirefoxHttpException catch (err) {
        if (err.status == 401 && !refreshed) {
          refreshed = true;
          session = await _refreshOAuth(session);
          continue;
        }
        if (err.status == 429) {
          return (session: session, pass: null, quotaExceeded: true);
        }
        if ((err.status == 403 || err.status == 404) && !activated) {
          activated = true;
          try {
            await _activate(session);
          } on FirefoxHttpException catch (actErr) {
            if (actErr.status == 401 && !refreshed) {
              refreshed = true;
              session = await _refreshOAuth(session);
              continue;
            }
            throw mapFirefoxError(actErr);
          }
          continue;
        }
        throw mapFirefoxError(err);
      }
    }
    throw const AppError(AppErrorCode.notAvailable);
  }

  Future<void> _activate(AuthSession session) async {
    final token = session.accessToken;
    if (token == null || token.isEmpty) {
      throw const AppError(AppErrorCode.sessionInvalid);
    }
    await _client.activateGuardian(token);
  }

  Future<AuthSession> _refreshOAuth(AuthSession session) async {
    final refresh = session.refreshToken;
    if (refresh == null || refresh.isEmpty) {
      throw const AppError(AppErrorCode.sessionInvalid);
    }
    try {
      final tokens = await _client.refreshOAuthTokens(refresh);
      final expiresIn = tokens.expiresIn > 0 ? Duration(seconds: tokens.expiresIn) : FirefoxConstants.tokenValidityFallback;
      final updated = session.copyWith(
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken ?? refresh,
        accessTokenExpiresAt: _now().toUtc().add(expiresIn),
      );
      // FxA rotates refresh tokens. Persist the new pair immediately (only if
      // this account is still cached) so a later transient failure or app
      // restart never replays an already-consumed refresh token.
      try {
        await _store.updateCachedSession(updated);
      } catch (_) {}
      return updated;
    } on FirefoxHttpException catch (err) {
      if (err.status == 400 || err.status == 401 || err.status == 403) {
        throw const AppError(AppErrorCode.sessionInvalid);
      }
      if (err.status == 410) {
        throw const AppError(AppErrorCode.sessionExpired);
      }
      throw mapFirefoxError(err);
    }
  }

  bool _needsRefresh(AuthSession session) {
    final expires = session.accessTokenExpiresAt;
    if (expires == null) return false;
    final threshold = expires.subtract(FirefoxConstants.tokenRefreshMargin);
    return !_now().toUtc().isBefore(threshold);
  }

  /// Prefer newer OAuth tokens persisted after a background rotation so a
  /// stale AuthState snapshot cannot replay a rotated-out refresh token.
  Future<AuthSession> _preferStoredTokens(AuthSession input) async {
    try {
      final stored = await _store.readCachedSession(provider: providerId);
      if (stored == null || stored.sessionAuthHash != input.sessionAuthHash) {
        return input;
      }
      final storedAccess = stored.accessToken;
      if (storedAccess == null || storedAccess.isEmpty) return input;
      if (storedAccess == input.accessToken &&
          stored.refreshToken == input.refreshToken &&
          stored.accessTokenExpiresAt == input.accessTokenExpiresAt) {
        return input;
      }
      return input.copyWith(
        accessToken: storedAccess,
        refreshToken: stored.refreshToken ?? input.refreshToken,
        accessTokenExpiresAt: stored.accessTokenExpiresAt ?? input.accessTokenExpiresAt,
      );
    } catch (_) {
      return input;
    }
  }

  Future<AuthSession> _buildSessionFromStatus(
    AuthSession session,
    GuardianStatus status, {
    bool useStoredTokens = true,
  }) async {
    ({AuthSession session, GuardianToken? pass, bool quotaExceeded}) loaded;
    try {
      loaded = await _loadToken(session, useStoredTokens: useStoredTokens);
    } on AppError catch (err) {
      if (err.code == AppErrorCode.sessionInvalid ||
          err.code == AppErrorCode.sessionExpired ||
          err.code == AppErrorCode.sessionCreationFailed ||
          err.code == AppErrorCode.notAvailable ||
          err.code == AppErrorCode.accountSuspended) {
        rethrow;
      }
      // Status verification already succeeded; token issuance is retried on
      // connect so a transient token-endpoint failure does not drop login.
      // Pick up any OAuth tokens rotated during _loadToken.
      session = await _preferStoredTokens(session);
      loaded = (session: session, pass: null, quotaExceeded: false);
    } on FirefoxHttpException catch (err) {
      throw mapFirefoxError(err);
    }

    var statusCode = 1;
    var trafficUsed = 0;
    var trafficMax = -1;
    if (loaded.quotaExceeded) {
      statusCode = 2;
      trafficMax = status.maxBytes > 0 ? status.maxBytes : 0;
      trafficUsed = trafficMax;
    } else if (loaded.pass != null) {
      final quota = loaded.pass!.quota;
      if (quota.unlimited) {
        trafficMax = -1;
        trafficUsed = 0;
      } else {
        final limit = (quota.limitBytes != null && quota.limitBytes! > 0)
            ? quota.limitBytes!
            : (status.maxBytes > 0 ? status.maxBytes : -1);
        trafficMax = limit;
        if (limit > 0 && quota.remainingBytes != null) {
          trafficUsed = (limit - quota.remainingBytes!).clamp(0, limit);
        }
        if (quota.remainingBytes != null && quota.remainingBytes! <= 0) {
          statusCode = 2;
        }
      }
    } else {
      trafficMax = status.maxBytes > 0 ? status.maxBytes : -1;
    }

    final current = loaded.session;
    final sessionHash = status.uid.trim().isNotEmpty
        ? status.uid.trim()
        : (current.sessionAuthHash.trim().isNotEmpty
            ? current.sessionAuthHash
            : sha256.convert(utf8.encode(current.username.toLowerCase())).toString());

    return current.copyWith(
      sessionAuthHash: sessionHash,
      isPremium: status.subscribed,
      status: statusCode,
      trafficUsed: trafficUsed,
      trafficMax: trafficMax,
      lastVerifiedAt: _now().toUtc(),
    );
  }

  // -------------------------------------------------------------------------
  // Servers and proxy credentials
  // -------------------------------------------------------------------------

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async {
    try {
      final list = await _client.fetchServerList();
      return list.toNodes(isPremium: session.isPremium);
    } on FirefoxHttpException catch (err) {
      throw mapFirefoxError(err);
    }
  }

  @override
  Future<BestLocation?> fetchBestLocation(AuthSession session) async {
    try {
      final list = await _client.fetchServerList();
      return list.bestLocation();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<ProxyCredentials> fetchProxyCredentials(AuthSession session) =>
      _withTokenLock(() => _fetchProxyCredentialsLocked(session));

  Future<ProxyCredentials> _fetchProxyCredentialsLocked(AuthSession session) async {
    if (session.providerId != providerId) {
      throw const AppError(AppErrorCode.sessionInvalid);
    }
    try {
      final loaded = await _loadToken(session);
      if (loaded.quotaExceeded) {
        throw const AppError(AppErrorCode.quotaExceeded);
      }
      final pass = loaded.pass;
      if (pass == null || pass.token.isEmpty) {
        throw const AppError(AppErrorCode.serverUnavailable);
      }
      final credentials = ProxyCredentials.bearer(pass.token);
      try {
        await _store.updateCachedSession(loaded.session);
      } catch (_) {}
      await _store.writeProxyCredentials(
        credentials,
        forSession: session.sessionAuthHash,
        provider: providerId,
      );
      return credentials;
    } on FirefoxHttpException catch (err) {
      throw mapFirefoxError(err);
    }
  }

  @override
  Future<void> logout(AuthSession session) async {
    _pending.clear();
    await _store.clearAll(provider: providerId);
    _logger?.info('signed out and cleared stored Firefox secrets');
  }
}
