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
    LoginOutcome? stage,
    CaptchaChallenge? captcha,
    String? secureToken,
    AppError? error,
    bool clearSession = false,
    bool clearStage = false,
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
      stage: clearStage ? null : (stage ?? this.stage),
      captcha: captcha ?? this.captcha,
      secureToken: clearToken ? null : (secureToken ?? this.secureToken),
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  // Transient login memory only. Cleared after success, cancel, or sign out.
  String? _pendingUsername;
  String? _pendingPassword;
  bool _disposed = false;
  bool _refreshInFlight = false;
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
    ref.onDispose(() {
      _disposed = true;
      _cancelRetry();
      _clearPending();
    });
    Future.microtask(_restore);
    return const AuthState(restoring: true);
  }

  void _set(AuthState next) {
    if (_disposed) return;
    state = next;
  }

  void _clearPending() {
    _pendingUsername = null;
    _pendingPassword = null;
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

  Future<void> _restore() async {
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    AuthSession? cached;
    try {
      final hash = await store.readSessionAuthHash();
      if (hash == null) {
        _cancelRetry();
        _set(const AuthState());
        return;
      }
      final stored = await store.readCachedSession();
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

      _refreshInFlight = true;
      final session = await provider.restoreSession();
      _refreshInFlight = false;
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
      logger.info('session restored user=${verified.username}');
      _set(AuthState(
        session: verified,
        lastVerifiedAt: verified.lastVerifiedAt,
      ));
    } on AppError catch (err) {
      _refreshInFlight = false;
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
      _refreshInFlight = false;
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
    _cancelRetry();
    _retryAttempt = 0;
    final store = ref.read(credentialStoreProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    logger.warn('clearing session due to ${err.code.name}');
    try {
      await ref.read(tunnelProvider.notifier).reset();
    } catch (_) {}
    try {
      await store.clearAll();
    } catch (_) {}
    if (accountKey != null && accountKey.isNotEmpty) {
      try {
        await cache.clearForAccount(accountKey);
      } catch (_) {}
    }
    try {
      ref.read(latencyProvider.notifier).clear();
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

    final current = state.session;
    if (current == null) {
      // Legacy hash-only restore retry.
      if (state.restoreFailed) {
        await _restore();
      }
      return;
    }

    _refreshInFlight = true;
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    try {
      final refreshed = await provider.refreshSession(current);
      final verified = refreshed.copyWith(lastVerifiedAt: refreshed.lastVerifiedAt ?? DateTime.now().toUtc());
      try {
        await store.writeCachedSession(verified);
      } catch (_) {}
      _cancelRetry();
      _retryAttempt = 0;
      logger.info('session re-verified user=${verified.username}');
      _set(AuthState(
        session: verified,
        lastVerifiedAt: verified.lastVerifiedAt,
      ));
    } on AppError catch (err) {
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
      _set(state.copyWith(
        restoreFailed: true,
        sessionStale: true,
        error: const AppError(AppErrorCode.network),
      ));
      _scheduleRetry();
    } finally {
      _refreshInFlight = false;
    }
  }

  Future<void> retryRestore() => refreshIfStale(force: true);

  Future<void> signIn(String username, String password) async {
    if (state.busy) return;
    _cancelRetry();
    _pendingUsername = username;
    _pendingPassword = password;
    _set(state.copyWith(
      busy: true,
      clearError: true,
      clearStage: true,
      clearToken: true,
      captcha: null,
    ));
    try {
      final result = await ref.read(vpnProviderProvider).startLogin(
            username: username,
            password: password,
          );
      _applyLoginResult(result);
    } on AppError catch (err) {
      _clearPending();
      _set(const AuthState().copyWith(error: err));
    } catch (_) {
      _clearPending();
      _set(const AuthState().copyWith(error: const AppError(AppErrorCode.unknown)));
    }
  }

  Future<void> submitTwoFactor(String code) async {
    final username = _pendingUsername;
    final password = _pendingPassword;
    if (username == null || password == null || state.busy) return;
    _set(state.copyWith(busy: true, clearError: true));
    try {
      final result = await ref.read(vpnProviderProvider).createSession(
            username: username,
            password: password,
            secureToken: state.secureToken,
            twoFactorCode: code.trim(),
          );
      _applyLoginResult(result);
    } on AppError catch (err) {
      _set(state.copyWith(busy: false, error: err));
    } catch (_) {
      _set(state.copyWith(busy: false, error: const AppError(AppErrorCode.unknown)));
    }
  }

  Future<void> submitCaptcha(int solution, CaptchaTrail trail) async {
    final username = _pendingUsername;
    final password = _pendingPassword;
    if (username == null || password == null || state.busy) return;
    _set(state.copyWith(busy: true, clearError: true));
    try {
      final result = await ref.read(vpnProviderProvider).createSession(
            username: username,
            password: password,
            secureToken: state.secureToken,
            captchaSolution: solution,
            captchaTrail: trail,
          );
      _applyLoginResult(result);
    } on AppError catch (err) {
      _set(state.copyWith(busy: false, error: err));
    } catch (_) {
      _set(state.copyWith(busy: false, error: const AppError(AppErrorCode.captchaFailed)));
    }
  }

  void cancelChallenge() {
    _clearPending();
    _set(const AuthState());
  }

  void _applyLoginResult(LoginResult result) {
    switch (result.outcome) {
      case LoginOutcome.authenticated:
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
        ));
        break;
      case LoginOutcome.requiresTwoFactor:
        _set(state.copyWith(
          busy: false,
          stage: LoginOutcome.requiresTwoFactor,
          secureToken: result.secureToken ?? state.secureToken,
          error: result.error is AppError ? result.error as AppError : null,
        ));
        break;
      case LoginOutcome.requiresCaptcha:
        _set(state.copyWith(
          busy: false,
          stage: LoginOutcome.requiresCaptcha,
          captcha: result.captcha,
          secureToken: result.secureToken,
          clearError: true,
        ));
        break;
    }
  }

  Future<void> signOut() async {
    _cancelRetry();
    _retryAttempt = 0;
    final session = state.session;
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    try {
      await ref.read(tunnelProvider.notifier).reset();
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
      await store.clearAll();
    } catch (_) {
      logger.warn('secure storage clear failed');
    }
    try {
      ref.read(latencyProvider.notifier).clear();
    } catch (_) {}
    _clearPending();
    _set(const AuthState());
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);
