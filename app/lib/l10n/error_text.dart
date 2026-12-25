import '../core/domain/app_error.dart';
import 'generated/app_localizations.dart';

/// Maps a typed [AppErrorCode] to a localized user-facing message.
String localizeAppError(AppLocalizations l, AppErrorCode code) {
  switch (code) {
    case AppErrorCode.network:
      return l.errorNetwork;
    case AppErrorCode.timeout:
      return l.errorTimeout;
    case AppErrorCode.invalidCredentials:
      return l.errorInvalidCredentials;
    case AppErrorCode.rateLimited:
      return l.errorRateLimited;
    case AppErrorCode.sessionInvalid:
      return l.errorSessionInvalid;
    case AppErrorCode.sessionExpired:
      return l.errorSessionExpired;
    case AppErrorCode.notAvailable:
      return l.errorNotAvailable;
    case AppErrorCode.accountSuspended:
      return l.errorAccountSuspended;
    case AppErrorCode.ipBlocked:
      return l.errorIpBlocked;
    case AppErrorCode.authHashMissing:
      return l.errorAuthHashMissing;
    case AppErrorCode.sessionCreationFailed:
      return l.errorSessionCreate;
    case AppErrorCode.twoFactorRequired:
      return l.errorTwoFactorRequired;
    case AppErrorCode.twoFactorInvalid:
      return l.errorTwoFactorInvalid;
    case AppErrorCode.captchaFailed:
      return l.errorCaptchaFailed;
    case AppErrorCode.serverUnavailable:
      return l.errorServerUnavailable;
    case AppErrorCode.proxyAuthRequired:
      return l.errorProxyAuthRequired;
    case AppErrorCode.tlsError:
      return l.errorTlsError;
    case AppErrorCode.probeTimeout:
      return l.errorProbeTimeout;
    case AppErrorCode.probeFailed:
      return l.errorProbeFailed;
    case AppErrorCode.adminRequired:
      return l.errorAdminRequired;
    case AppErrorCode.elevationCancelled:
      return l.errorElevationCancelled;
    case AppErrorCode.wintunMissing:
      return l.errorWintunMissing;
    case AppErrorCode.tunCollision:
      return l.errorTunCollision;
    case AppErrorCode.coreUnavailable:
      return l.errorCoreUnavailable;
    case AppErrorCode.coreStartFailed:
      return l.errorCoreStartFailed;
    case AppErrorCode.coreExited:
      return l.errorCoreExited;
    case AppErrorCode.storageError:
      return l.errorStorage;
    case AppErrorCode.unknown:
      return l.errorUnknown;
  }
}
