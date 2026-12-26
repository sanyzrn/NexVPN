/// Typed application errors shared by all layers.
enum AppErrorCode {
  network,
  timeout,
  invalidCredentials,
  rateLimited,
  quotaExceeded,
  sessionInvalid,
  sessionExpired,
  notAvailable,
  accountSuspended,
  ipBlocked,
  authHashMissing,
  authTokenInvalid,
  sessionCreationFailed,
  twoFactorRequired,
  twoFactorInvalid,
  captchaFailed,
  serverUnavailable,
  proxyAuthRequired,
  dnsError,
  tcpError,
  tlsError,
  trafficError,
  probeTimeout,
  probeFailed,
  autoSwitchExhausted,
  adminRequired,
  elevationCancelled,
  wintunMissing,
  tunCollision,
  coreUnavailable,
  coreStartFailed,
  coreExited,
  storageError,
  unknown,
}

class AppError implements Exception {
  const AppError(this.code, {this.detail, this.wsErrorCode});

  final AppErrorCode code;

  /// Short technical detail. Must already be redacted of secrets.
  final String? detail;

  /// Numeric Windscribe error code, when the API returned one.
  final int? wsErrorCode;

  @override
  String toString() => 'AppError(${code.name}${wsErrorCode != null ? ', ws=$wsErrorCode' : ''})';
}

/// True when the error means the stored session is unusable and the user
/// must sign in again.
bool isSessionFatal(AppErrorCode code) =>
    code == AppErrorCode.sessionInvalid || code == AppErrorCode.sessionExpired;
