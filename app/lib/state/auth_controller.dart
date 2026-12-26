import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/app_error.dart';
import '../core/domain/vpn_provider.dart';
import 'latency_provider.dart';
import 'providers.dart';
import 'tunnel_provider.dart';

class AuthState {
  const AuthState({
    this.restoring = false,
    this.restoreFailed = false,
    this.sessionStale = false,
    this.busy = false,
    this.session,
    this.lastVerifiedAt,
    this.loginRevision = 0,
    this.stage,
    this.captcha,
    this.secureToken,
    this.error,
  });

  final bool restoring;

  /// True when a stored session exists, but restoring/refreshing it hit a
  /// transient error. Valid stored session data is NEVER cleared in this state.
  final bool restoreFailed;

  /// True when [session] was restored from secure local cache and has not yet
  /// been re-verified against the Windscribe API during this run.
  final bool sessionStale;
  final bool busy;
  final AuthSession? session;
  final DateTime? lastVerifiedAt;

  /// Incremented after every interactive sign-in so dependent providers (like
  /// `ServersNotifier`) force-refresh allowed servers without a circular read.
  final int loginRevision;

  /// Set when login needs a second user step.
  final LoginOutcome? stage;
  final CaptchaChallenge? captcha;
  final String? secureToken;
  final AppError? error;

  bool get requiresTwoFactor => stage == LoginOutcome.requiresTwoFactor;
  bool get requiresCaptcha => stage == LoginOutcome.requiresCaptcha;

  AuthState copyWith({
    bool? restoring,
    bool? restoreFailed,
    bool? sessionStale,
    bool? busy,
    AuthSession? session,
    DateTime? lastVerifiedAt,
    int? loginRevision,
    LoginOutcome? stage,
    CaptchaChallenge? captcha,
    String? secureToken,
    AppError? error,
    bool clearSession = false,
    bool clearStage = false,
    bool clearCaptcha = false,
    bool clearError = false,
    bool clearToken = false,
  }) {
    return AuthState(
      restoring: restoring ?? this.restoring,
      restoreFailed: restoreFailed ?? this.restoreFailed,
      sessionStale: sessionStale ?? this.sessionStale,
      busy: busy ?? this.busy,
      session: clearSession ? null : (session ?? this.session),
      lastVerifiedAt: clearSession ? null : (lastVerifiedAt ?? this.lastVerifiedAt),
      loginRevision: loginRevision ?? this.loginRevision,
      stage: clearStage ? null : (stage ?? this.stage),
      captcha: clearCaptcha ? null : (captcha ?? this.captcha),
      secureToken: clearToken ? null : (secureToken ?? this.secureToken),
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  AuthNotifier({this.secondary = false});
  final bool secondary;
  VpnProvider get _service => ref.read(secondary ? otherVpnProvider : vpnProviderProvider);

  // Transient login memory only. Cleared after success, cancel, or sign out.
  String? _pendingUsername;
  String? _pendingPassword;
  String? _pendingTwoFactorCode;
  bool _disposed = false;
  int? _refreshGen;
  bool get _refreshInFlight => _refreshGen == _authGen;
  int _authGen = 0;
  int _loginRevision = 0;
  DateTime? _lastAutoRefreshAttempt;
  Timer? _retryTimer;
  int _retryAttempt = 0;

  static const Duration _autoRefreshCooldown = Duration(seconds: 15);
  static const List<Duration> _retryBackoff = <Duration>[
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
  ];

  @override
  AuthState build() {
    _disposed = false;
    // Rebuild and restore scoped credentials whenever the active provider
    // changes. The increment makes any in-flight restore from the previous
    // provider stale.
    ref.watch(activeProviderIdProvider);
    _refreshGen = null;
    _lastAutoRefreshAttempt = null;
    ref.onDispose(() {
      _disposed = true;
      ++_authGen;
      _cancelRetry();
      _clearPending();
    });
    final gen = ++_authGen;
    Future.microtask(() => _restore(gen));
    return const AuthState(restoring: true);
  }

  void _set(AuthState next) {
    if (_disposed) return;
    state = next;
  }

  void _clearPending() {
    _pendingUsername = null;
    _pendingPassword = null;
    _pendingTwoFactorCode = null;
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _scheduleRetry() {
    if (_disposed) return;
    _cancelRetry();
    final idx = _retryAttempt.clamp(0, _retryBackoff.length - 1);
    final delay = _retryBackoff[idx];
    _retryAttempt = (_retryAttempt + 1).clamp(0, _retryBackoff.length - 1);
    _retryTimer = Timer(delay, () {
      if (_disposed) return;
      if (state.restoreFailed || state.sessionStale) {
        unawaited(refreshIfStale(force: true));
      }
    });
  }

  bool _isRevokedOrUnusable(AppErrorCode code) =>
      isSessionFatal(code) ||
      code == AppErrorCode.invalidCredentials ||
      code == AppErrorCode.accountSuspended;

  Future<void> _restore([int? expectedGen]) async {
    final gen = expectedGen ?? _authGen;
    if (_disposed || gen != _authGen) return;
    final provider = _service;
    final providerId = provider.providerId;
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    AuthSession? cached;
    try {
      final hash = await store.readSessionAuthHash(provider: providerId);
      if (_disposed || gen != _authGen) return;
      if (hash == null) {
        _cancelRetry();
        _set(const AuthState());
        return;
      }
      final stored = await store.readCachedSession(provider: providerId);
      if (_disposed || gen != _authGen) return;
      if (stored != null && stored.sessionAuthHash == hash) {
        cached = stored;
        // Surface the valid cached session immediately so the user can view
        // cached servers and connect even when the API is unreachable or slow.
        _set(AuthState(
          restoring: true,
          sessionStale: true,
          session: cached,
          lastVerifiedAt: cached.lastVerifiedAt,
        ));
      } else {
        _set(const AuthState(restoring: true));
      }

      _refreshGen = gen;
      final session = await provider.restoreSession();
      if (_refreshGen == gen) _refreshGen = null;
      if (_disposed || gen != _authGen) return;
      if (session == null) {
        _cancelRetry();
        _retryAttempt = 0;
        _set(const AuthState());
        return;
      }
      _cancelRetry();
      _retryAttempt = 0;
      final verified = session.copyWith(lastVerifiedAt: session.lastVerifiedAt ?? DateTime.now().toUtc());
      try {
        await store.writeCachedSession(verified);
      } catch (_) {}
      if (_disposed || gen != _authGen) return;
      logger.info('session restored');
      _set(AuthState(
        session: verified,
        lastVerifiedAt: verified.lastVerifiedAt,
      ));
    } on AppError catch (err) {
      if (_refreshGen == gen) _refreshGen = null;
      if (_disposed || gen != _authGen) return;
      if (_isRevokedOrUnusable(err.code)) {
        await _clearInvalidSession(err, accountKey: cached?.accountKey);
        return;
      }
      // Transient failure (offline, blocked API, DNS/TLS, timeout, 5xx):
      // preserve session hash, cached metadata, proxy credentials, and servers.
      logger.warn('session restore failed transiently (${err.code.name}); preserving cached session');
      _set(AuthState(
        restoreFailed: true,
        sessionStale: cached != null,
        session: cached,
        lastVerifiedAt: cached?.lastVerifiedAt,
        error: err,
      ));
      _scheduleRetry();
    } catch (_) {
      if (_refreshGen == gen) _refreshGen = null;
      if (_disposed || gen != _authGen) return;
      logger.warn('session restore failed transiently (network); preserving cached session');
      _set(AuthState(
        restoreFailed: true,
        sessionStale: cached != null,
        session: cached,
        lastVerifiedAt: cached?.lastVerifiedAt,
        error: const AppError(AppErrorCode.network),
      ));
      _scheduleRetry();
    }
  }

  Future<void> _clearInvalidSession(AppError err, {String? accountKey}) async {
    ++_authGen;
    _set(const AuthState(busy: true));
    _cancelRetry();
    _retryAttempt = 0;
    final store = ref.read(credentialStoreProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    final providerId = _service.providerId;
    logger.warn('clearing session due to ${err.code.name}');
    try {
      if (!secondary) {
        await ref.read(tunnelProvider.notifier).reset();
      } else {
        ref.read(tunnelProvider.notifier).cancelSecondary();
      }
    } catch (_) {}
    try {
      await store.clearAll(provider: providerId);
    } catch (_) {}
    if (accountKey != null && accountKey.isNotEmpty) {
      try {
        await cache.clearForAccount(accountKey);
      } catch (_) {}
    }
    try {
      ref.read((secondary ? otherLatencyProvider : latencyProvider).notifier).clear();
    } catch (_) {}
    _clearPending();
    _set(AuthState(error: err));
  }

  /// Called by the tunnel layer if credential renewal hits genuine session
  /// invalidation/expiration (701/704) or account suspension (706).
  Future<void> handleFatalSessionError(AppError err) async {
    if (!_isRevokedOrUnusable(err.code)) return;
    final current = state.session;
    if (current == null && !state.restoreFailed) return;
    await _clearInvalidSession(err, accountKey: current?.accountKey);
  }

  /// Non-destructively re-verifies the session when connectivity returns
  /// (e.g. tunnel connected, app resumed, or Android network changed).
  Future<void> refreshIfStale({bool force = false}) async {
    if (_disposed || _refreshInFlight || state.busy) return;
    if (!state.restoreFailed && !state.sessionStale && state.session != null && !force) {
      return;
    }
    final now = DateTime.now();
    if (!force &&
        _lastAutoRefreshAttempt != null &&
        now.difference(_lastAutoRefreshAttempt!) < _autoRefreshCooldown) {
      return;
    }
    _lastAutoRefreshAttempt = now;

    final gen = _authGen;
    final current = state.session;
    if (current == null) {
      // Legacy hash-only restore retry.
      if (state.restoreFailed) {
        await _restore();
      }
      return;
    }

    _refreshGen = gen;
    final provider = _service;
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    try {
      final refreshed = await provider.refreshSession(current);
      if (_disposed || gen != _authGen) return;
      final verified = refreshed.copyWith(lastVerifiedAt: refreshed.lastVerifiedAt ?? DateTime.now().toUtc());
      try {
        await store.writeCachedSession(verified);
      } catch (_) {}
      if (_disposed || gen != _authGen) return;
      _cancelRetry();
      _retryAttempt = 0;
      logger.info('session re-verified');
      _set(AuthState(
        session: verified,
        loginRevision: state.loginRevision,
        lastVerifiedAt: verified.lastVerifiedAt,
      ));
    } on AppError catch (err) {
      if (_disposed || gen != _authGen) return;
      if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
        await _clearInvalidSession(err, accountKey: current.accountKey);
        return;
      }
      logger.warn('background session refresh failed (${err.code.name}); keeping cached session');
      _set(state.copyWith(
        restoreFailed: true,
        sessionStale: true,
        error: err,
      ));
      _scheduleRetry();
    } catch (_) {
      if (_disposed || gen != _authGen) return;
      _set(state.copyWith(
        restoreFailed: true,
        sessionStale: true,
        error: const AppError(AppErrorCode.network),
      ));
      _scheduleRetry();
    } finally {
      if (_refreshGen == gen) _refreshGen = null;
    }
  }

  Future<void> retryRestore() => refreshIfStale(force: true);

  Future<void> signIn(String username, String password) async {
    if (state.busy) return;
    final gen = ++_authGen;
    _cancelRetry();
    _pendingUsername = username;
    _pendingPassword = password;
    _pendingTwoFactorCode = null;
    _set(state.copyWith(
      busy: true,
      clearError: true,
      clearStage: true,
      clearToken: true,
      clearCaptcha: true,
    ));
    final provider = _service;
    final logger = ref.read(loggerProvider);
    try {
      LoginResult result;
      try {
        result = await provider.startLogin(
          username: username,
          password: password,
        );
      } on AppError catch (err) {
        if (_disposed || gen != _authGen) return;
        if (err.code == AppErrorCode.authTokenInvalid) {
          logger.warn('login token rejected (708); retrying once with a fresh token');
          result = await provider.startLogin(
            username: username,
            password: password,
          );
        } else {
          rethrow;
        }
      }
      if (!_disposed && gen == _authGen) _applyLoginResult(result);
    } on AppError catch (err) {
      if (_disposed || gen != _authGen) return;
      _clearPending();
      _set(const AuthState().copyWith(error: err));
    } catch (_) {
      if (_disposed || gen != _authGen) return;
      _clearPending();
      _set(const AuthState().copyWith(error: const AppError(AppErrorCode.unknown)));
    }
  }

  Future<void> submitTwoFactor(String code) async {
    final gen = _authGen;
    final username = _pendingUsername;
    final password = _pendingPassword;
    if (username == null || password == null || state.busy) return;
    final cleanCode = code.trim();
    if (cleanCode.isEmpty) {
      _set(state.copyWith(error: const AppError(AppErrorCode.twoFactorRequired)));
      return;
    }
    _pendingTwoFactorCode = cleanCode;
    _set(state.copyWith(busy: true, clearError: true));
    final provider = _service;
    final logger = ref.read(loggerProvider);
    final existingToken = state.secureToken;
    try {
      LoginResult result;
      if (existingToken != null && existingToken.isNotEmpty) {
        try {
          result = await provider.createSession(
            username: username,
            password: password,
            secureToken: existingToken,
            twoFactorCode: cleanCode,
          );
        } on AppError catch (err) {
          if (_disposed || gen != _authGen) return;
          // A consumed/expired secure_token returns 708; obtain a brand-new
          // login token once (never loop if the retry also fails or asks for CAPTCHA).
          if (err.code == AppErrorCode.authTokenInvalid) {
            logger.warn('2FA submit hit ws=708; acquiring fresh login token once');
            result = await provider.startLogin(
              username: username,
              password: password,
              twoFactorCode: cleanCode,
            );
          } else {
            rethrow;
          }
        }
      } else {
        // Normal path after 1340/1341: fetch a fresh secure_token before POST /Session.
        result = await provider.startLogin(
          username: username,
          password: password,
          twoFactorCode: cleanCode,
        );
      }
      if (!_disposed && gen == _authGen) _applyLoginResult(result);
    } on AppError catch (err) {
      if (_disposed || gen != _authGen) return;
      _set(state.copyWith(
        busy: false,
        clearToken: err.code == AppErrorCode.authTokenInvalid ||
            err.code == AppErrorCode.captchaFailed ||
            err.code == AppErrorCode.twoFactorInvalid,
        clearCaptcha: true,
        error: err,
      ));
    } catch (_) {
      if (_disposed || gen != _authGen) return;
      _set(state.copyWith(
        busy: false,
        clearToken: true,
        error: const AppError(AppErrorCode.unknown),
      ));
    }
  }

  Future<void> submitCaptcha(int solution, CaptchaTrail trail) async {
    final gen = _authGen;
    final username = _pendingUsername;
    final password = _pendingPassword;
    if (username == null || password == null || state.busy) return;
    final pendingTwoFa = _pendingTwoFactorCode;
    final token = state.secureToken;
    _set(state.copyWith(busy: true, clearError: true));
    final provider = _service;
    final logger = ref.read(loggerProvider);
    try {
      LoginResult result;
      try {
        result = await provider.createSession(
          username: username,
          password: password,
          secureToken: token,
          twoFactorCode: pendingTwoFa,
          captchaSolution: solution,
          captchaTrail: trail,
        );
      } on AppError catch (err) {
        if (_disposed || gen != _authGen) return;
        if (err.code == AppErrorCode.authTokenInvalid ||
            err.code == AppErrorCode.captchaFailed) {
          logger.warn('captcha submit failed (${err.code.name}); requesting fresh token once');
          final retryResult = await provider.startLogin(
            username: username,
            password: password,
            twoFactorCode: pendingTwoFa,
          );
          if (_disposed || gen != _authGen) return;
          if (retryResult.outcome == LoginOutcome.requiresCaptcha) {
            _set(AuthState(
              stage: LoginOutcome.requiresCaptcha,
              captcha: retryResult.captcha,
              secureToken: retryResult.secureToken,
              error: err,
            ));
            return;
          }
          result = retryResult;
        } else {
          rethrow;
        }
      }
      if (!_disposed && gen == _authGen) _applyLoginResult(result);
    } on AppError catch (err) {
      if (_disposed || gen != _authGen) return;
      _set(state.copyWith(
        busy: false,
        clearToken: err.code == AppErrorCode.authTokenInvalid ||
            err.code == AppErrorCode.captchaFailed,
        clearCaptcha: err.code == AppErrorCode.authTokenInvalid ||
            err.code == AppErrorCode.captchaFailed,
        error: err,
      ));
    } catch (_) {
      if (_disposed || gen != _authGen) return;
      _set(state.copyWith(
        busy: false,
        clearToken: true,
        clearCaptcha: true,
        error: const AppError(AppErrorCode.captchaFailed),
      ));
    }
  }

  void cancelChallenge() {
    _authGen++;
    _clearPending();
    _set(const AuthState());
  }

  void _applyLoginResult(LoginResult result) {
    switch (result.outcome) {
      case LoginOutcome.authenticated:
        _authGen++;
        _loginRevision++;
        _cancelRetry();
        _retryAttempt = 0;
        _clearPending();
        final session = result.session;
        if (session != null) {
          unawaited(ref.read(credentialStoreProvider).writeCachedSession(session).catchError((_) {}));
        }
        _set(AuthState(
          session: session,
          lastVerifiedAt: session?.lastVerifiedAt ?? DateTime.now().toUtc(),
          loginRevision: _loginRevision,
        ));
        if (session != null) {
          unawaited(Future<void>.microtask(() => _postLoginRefresh(session)));
        }
        break;
      case LoginOutcome.requiresTwoFactor:
        _set(state.copyWith(
          busy: false,
          stage: LoginOutcome.requiresTwoFactor,
          secureToken: result.secureToken,
          clearToken: result.secureToken == null,
          clearCaptcha: true,
          error: result.error is AppError ? result.error as AppError : null,
          clearError: result.error == null,
        ));
        break;
      case LoginOutcome.requiresCaptcha:
        _set(state.copyWith(
          busy: false,
          stage: LoginOutcome.requiresCaptcha,
          captcha: result.captcha,
          secureToken: result.secureToken,
          clearToken: result.secureToken == null,
          clearError: true,
        ));
        break;
    }
  }

  /// Immediately refreshes account info and allowed servers after a successful
  /// login. Never clears the valid login session or cached servers on
  /// transient network errors.
  Future<void> _postLoginRefresh(AuthSession initial) async {
    if (_disposed || _refreshInFlight) return;
    final gen = _authGen;
    if (state.session?.sessionAuthHash != initial.sessionAuthHash) return;
    _refreshGen = gen;
    final provider = _service;
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    try {
      final refreshed = await provider.refreshSession(initial);
      if (_disposed || gen != _authGen || state.session?.sessionAuthHash != initial.sessionAuthHash) return;
      final verified = refreshed.copyWith(
        lastVerifiedAt: refreshed.lastVerifiedAt ?? DateTime.now().toUtc(),
      );
      try {
        await store.writeCachedSession(verified);
      } catch (_) {}
      if (_disposed || gen != _authGen || state.session?.sessionAuthHash != initial.sessionAuthHash) return;
      _set(AuthState(
        session: verified,
        lastVerifiedAt: verified.lastVerifiedAt,
        loginRevision: state.loginRevision,
      ));
    } on AppError catch (err) {
      if (_disposed || gen != _authGen || state.session?.sessionAuthHash != initial.sessionAuthHash) return;
      if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
        await _clearInvalidSession(err, accountKey: initial.accountKey);
        return;
      }
      logger.warn('post-login account refresh failed transiently (${err.code.name}); keeping session');
    } catch (_) {
      logger.warn('post-login account refresh failed transiently; keeping session');
    } finally {
      if (_refreshGen == gen) _refreshGen = null;
    }
  }

  Future<void> signOut() async {
    _authGen++;
    _cancelRetry();
    _retryAttempt = 0;
    final session = state.session;
    _set(const AuthState(busy: true));
    final provider = _service;
    final providerId = session?.providerId ?? provider.providerId;
    final store = ref.read(credentialStoreProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    try {
      if (!secondary) {
        await ref.read(tunnelProvider.notifier).reset();
      } else {
        ref.read(tunnelProvider.notifier).cancelSecondary();
      }
    } catch (_) {
      logger.warn('tunnel reset failed during sign out');
    }
    if (session != null) {
      try {
        await provider.logout(session);
      } catch (_) {
        logger.warn('logout cleanup failed');
      }
      try {
        await cache.clearForAccount(session.accountKey);
      } catch (_) {}
    }
    try {
      await cache.clearLegacy();
    } catch (_) {}
    try {
      await store.clearAll(provider: providerId);
    } catch (_) {
      logger.warn('secure storage clear failed');
    }
    try {
      ref.read((secondary ? otherLatencyProvider : latencyProvider).notifier).clear();
    } catch (_) {}
    _clearPending();
    _set(const AuthState());
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);

final otherAuthProvider = NotifierProvider<AuthNotifier, AuthState>(() => AuthNotifier(secondary: true));
