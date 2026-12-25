import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/app_error.dart';
import '../core/domain/vpn_provider.dart';
import 'providers.dart';
import 'tunnel_provider.dart';

class AuthState {
  const AuthState({
    this.restoring = false,
    this.restoreFailed = false,
    this.busy = false,
    this.session,
    this.stage,
    this.captcha,
    this.secureToken,
    this.error,
  });

  final bool restoring;

  /// True when a stored session exists, but restoring it hit a transient error.
  final bool restoreFailed;
  final bool busy;
  final AuthSession? session;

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
    bool? busy,
    AuthSession? session,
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
      busy: busy ?? this.busy,
      session: clearSession ? null : (session ?? this.session),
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

  @override
  AuthState build() {
    ref.onDispose(() {
      _disposed = true;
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

  Future<void> _restore() async {
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);
    final logger = ref.read(loggerProvider);
    _set(const AuthState(restoring: true));
    try {
      final hash = await store.readSessionAuthHash();
      if (hash == null) {
        _set(const AuthState());
        return;
      }
      final session = await provider.restoreSession();
      if (session == null) {
        _set(const AuthState());
        return;
      }
      logger.info('session restored user=${session.username}');
      _set(AuthState(session: session));
    } on AppError catch (err) {
      if (isSessionFatal(err.code) || err.code == AppErrorCode.invalidCredentials) {
        try {
          await store.clearAll();
        } catch (_) {}
        _set(const AuthState());
        return;
      }
      _set(AuthState(restoreFailed: true, error: err));
    } catch (_) {
      _set(const AuthState(restoreFailed: true, error: AppError(AppErrorCode.network)));
    }
  }

  Future<void> retryRestore() => _restore();

  Future<void> signIn(String username, String password) async {
    if (state.busy) return;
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
        _clearPending();
        _set(AuthState(session: result.session));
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
    final session = state.session;
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);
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
    }
    try {
      await store.clearAll();
    } catch (_) {
      logger.warn('secure storage clear failed');
    }
    _clearPending();
    _set(const AuthState());
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);
