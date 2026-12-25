import '../../core/domain/app_error.dart';
import 'windscribe_constants.dart';

/// Maps Windscribe API error codes and 2FA signals to typed [AppError] values.
AppError mapWindscribeError({int? code, String? message, String? detail}) {
  final safeDetail = detail ?? message;
  switch (code) {
    case WindscribeConstants.errorSessionCreate:
      return AppError(AppErrorCode.sessionCreationFailed, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorSessionInvalid:
      return AppError(AppErrorCode.sessionInvalid, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorInvalidCredentials:
      return AppError(AppErrorCode.invalidCredentials, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorRateLimited:
      return AppError(AppErrorCode.rateLimited, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorSessionExpired:
      return AppError(AppErrorCode.sessionExpired, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorNotAvailable:
      return AppError(AppErrorCode.notAvailable, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorAccountSuspended:
      return AppError(AppErrorCode.accountSuspended, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorIpBlocked:
      return AppError(AppErrorCode.ipBlocked, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorAuthTokenInvalid:
      return AppError(AppErrorCode.authTokenInvalid, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorMissingAuthHash:
      return AppError(AppErrorCode.authHashMissing, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorTwoFactorRequired:
      return AppError(AppErrorCode.twoFactorRequired, detail: safeDetail, wsErrorCode: code);
    case WindscribeConstants.errorTwoFactorInvalid:
      return AppError(AppErrorCode.twoFactorInvalid, detail: safeDetail, wsErrorCode: code);
  }
  if (looksLikeTwoFactorRequired(message)) {
    return AppError(AppErrorCode.twoFactorRequired, detail: safeDetail, wsErrorCode: code);
  }
  if (looksLikeTwoFactorError(message)) {
    return AppError(AppErrorCode.twoFactorInvalid, detail: safeDetail, wsErrorCode: code);
  }
  if (looksLikeCaptchaError(message)) {
    return AppError(AppErrorCode.captchaFailed, detail: safeDetail, wsErrorCode: code);
  }
  return AppError(AppErrorCode.unknown, detail: safeDetail, wsErrorCode: code);
}

bool looksLikeCaptchaError(String? message) {
  final lower = (message ?? '').toLowerCase();
  return lower.contains('captcha') || lower.contains('puzzle');
}

bool looksLikeTwoFactorError(String? message) {
  final lower = (message ?? '').toLowerCase();
  return lower.contains('2fa') ||
      lower.contains('two-factor') ||
      lower.contains('two factor') ||
      lower.contains('twofactor') ||
      lower.contains('authenticator code') ||
      lower.contains('totp');
}

bool looksLikeTwoFactorRequired(String? message) {
  final lower = (message ?? '').toLowerCase();
  return (looksLikeTwoFactorError(message) && lower.contains('required')) ||
      lower.contains('missing 2fa') ||
      lower.contains('2fa code required') ||
      lower.contains('enter your 2fa');
}
