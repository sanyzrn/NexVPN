import '../../core/domain/app_error.dart';

/// Raw HTTP failure from a Firefox FxA or Guardian endpoint.
class FirefoxHttpException implements Exception {
  const FirefoxHttpException({
    required this.status,
    this.errno,
    this.email,
    this.serverTime,
    this.retryAfter,
    this.twoFactorRejected = false,
  });

  final int status;
  final int? errno;
  final String? email;
  final num? serverTime;
  final String? retryAfter;
  final bool twoFactorRejected;

  @override
  String toString() => 'FirefoxHttpException(status=$status, errno=$errno)';
}

/// Maps Firefox API failures to NexVPN's typed user-facing errors.
AppError mapFirefoxError(
  Object error, {
  bool credentialStep = false,
  bool twoFactorStep = false,
}) {
  if (error is AppError) return error;
  if (error is! FirefoxHttpException) {
    return const AppError(AppErrorCode.network);
  }
  if (error.status == 429) return const AppError(AppErrorCode.rateLimited);
  if (error.status == 406) return const AppError(AppErrorCode.ipBlocked);
  if (error.errno == 125) return const AppError(AppErrorCode.ipBlocked);
  if (error.errno == 123) return const AppError(AppErrorCode.accountSuspended);
  if (error.errno == 110 || error.errno == 108) {
    return const AppError(AppErrorCode.sessionInvalid);
  }
  if (twoFactorStep || error.twoFactorRejected) {
    if (error.status >= 500) return const AppError(AppErrorCode.serverUnavailable);
    if (error.status == 400 || error.status == 401 || error.twoFactorRejected) {
      return const AppError(AppErrorCode.twoFactorInvalid);
    }
  }
  if (credentialStep && (error.status == 400 || error.status == 401 || error.status == 403)) {
    return const AppError(AppErrorCode.invalidCredentials);
  }
  if (error.status == 401) return const AppError(AppErrorCode.sessionInvalid);
  if (error.status == 403 || error.status == 404 || error.status == 451) {
    return const AppError(AppErrorCode.notAvailable);
  }
  if (error.status == 410) return const AppError(AppErrorCode.sessionExpired);
  if (error.status >= 500) return const AppError(AppErrorCode.serverUnavailable);
  return const AppError(AppErrorCode.unknown);
}
