import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_fa.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('fa'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'NexVPN'**
  String get appTitle;

  /// No description provided for @protocolName.
  ///
  /// In en, this message translates to:
  /// **'HTTPS Proxy'**
  String get protocolName;

  /// No description provided for @providerLabel.
  ///
  /// In en, this message translates to:
  /// **'VPN provider'**
  String get providerLabel;

  /// No description provided for @providerWindscribe.
  ///
  /// In en, this message translates to:
  /// **'Windscribe'**
  String get providerWindscribe;

  /// No description provided for @providerFirefox.
  ///
  /// In en, this message translates to:
  /// **'Firefox IP Protection'**
  String get providerFirefox;

  /// No description provided for @signInSubtitleFirefox.
  ///
  /// In en, this message translates to:
  /// **'Sign in with your Mozilla account.'**
  String get signInSubtitleFirefox;

  /// No description provided for @emailLabel.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get emailLabel;

  /// No description provided for @emailHint.
  ///
  /// In en, this message translates to:
  /// **'you@example.com'**
  String get emailHint;

  /// No description provided for @twoFactorHelpFirefox.
  ///
  /// In en, this message translates to:
  /// **'Enter the code from your email or authenticator app.'**
  String get twoFactorHelpFirefox;

  /// No description provided for @firefoxUnofficialNote.
  ///
  /// In en, this message translates to:
  /// **'Unofficial client. Not affiliated with Mozilla or Firefox.'**
  String get firefoxUnofficialNote;

  /// No description provided for @firefoxPortHint.
  ///
  /// In en, this message translates to:
  /// **'Firefox IP Protection selects the HTTPS proxy port from the server list.'**
  String get firefoxPortHint;

  /// No description provided for @errorQuotaExceeded.
  ///
  /// In en, this message translates to:
  /// **'Data quota exceeded for this account.'**
  String get errorQuotaExceeded;

  /// No description provided for @signInTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome back'**
  String get signInTitle;

  /// No description provided for @signInSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in with your Windscribe account.'**
  String get signInSubtitle;

  /// No description provided for @usernameLabel.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get usernameLabel;

  /// No description provided for @usernameHint.
  ///
  /// In en, this message translates to:
  /// **'Windscribe username'**
  String get usernameHint;

  /// No description provided for @passwordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get passwordLabel;

  /// No description provided for @passwordHint.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get passwordHint;

  /// No description provided for @twoFactorLabel.
  ///
  /// In en, this message translates to:
  /// **'Two-factor code'**
  String get twoFactorLabel;

  /// No description provided for @twoFactorHint.
  ///
  /// In en, this message translates to:
  /// **'6-digit code'**
  String get twoFactorHint;

  /// No description provided for @twoFactorHelp.
  ///
  /// In en, this message translates to:
  /// **'Enter the code from your authenticator app.'**
  String get twoFactorHelp;

  /// No description provided for @signInButton.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signInButton;

  /// No description provided for @signingIn.
  ///
  /// In en, this message translates to:
  /// **'Signing in...'**
  String get signingIn;

  /// No description provided for @captchaTitle.
  ///
  /// In en, this message translates to:
  /// **'Verify you are human'**
  String get captchaTitle;

  /// No description provided for @captchaHint.
  ///
  /// In en, this message translates to:
  /// **'Drag the puzzle piece into place.'**
  String get captchaHint;

  /// No description provided for @captchaVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify and sign in'**
  String get captchaVerify;

  /// No description provided for @captchaRequired.
  ///
  /// In en, this message translates to:
  /// **'Windscribe asked for a human check.'**
  String get captchaRequired;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @errorNetwork.
  ///
  /// In en, this message translates to:
  /// **'Cannot reach Windscribe. Check your connection.'**
  String get errorNetwork;

  /// No description provided for @errorTimeout.
  ///
  /// In en, this message translates to:
  /// **'The request timed out. Try again.'**
  String get errorTimeout;

  /// No description provided for @errorInvalidCredentials.
  ///
  /// In en, this message translates to:
  /// **'Invalid username or password.'**
  String get errorInvalidCredentials;

  /// No description provided for @errorRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many failed attempts. Wait and try again.'**
  String get errorRateLimited;

  /// No description provided for @errorSessionInvalid.
  ///
  /// In en, this message translates to:
  /// **'Session is no longer valid. Sign in again.'**
  String get errorSessionInvalid;

  /// No description provided for @errorSessionExpired.
  ///
  /// In en, this message translates to:
  /// **'Session expired. Sign in again.'**
  String get errorSessionExpired;

  /// No description provided for @errorNotAvailable.
  ///
  /// In en, this message translates to:
  /// **'Not available for this connection type.'**
  String get errorNotAvailable;

  /// No description provided for @errorAccountSuspended.
  ///
  /// In en, this message translates to:
  /// **'This account is suspended.'**
  String get errorAccountSuspended;

  /// No description provided for @errorIpBlocked.
  ///
  /// In en, this message translates to:
  /// **'Network activity was flagged. Try again later.'**
  String get errorIpBlocked;

  /// No description provided for @errorAuthHashMissing.
  ///
  /// In en, this message translates to:
  /// **'Request signature was rejected.'**
  String get errorAuthHashMissing;

  /// No description provided for @errorAuthTokenInvalid.
  ///
  /// In en, this message translates to:
  /// **'Login verification token expired. Try signing in again.'**
  String get errorAuthTokenInvalid;

  /// No description provided for @errorSessionCreate.
  ///
  /// In en, this message translates to:
  /// **'Could not create a user session.'**
  String get errorSessionCreate;

  /// No description provided for @errorTwoFactorRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your two-factor code.'**
  String get errorTwoFactorRequired;

  /// No description provided for @errorTwoFactorInvalid.
  ///
  /// In en, this message translates to:
  /// **'The two-factor code is not valid.'**
  String get errorTwoFactorInvalid;

  /// No description provided for @errorCaptchaFailed.
  ///
  /// In en, this message translates to:
  /// **'The human check was not accepted. Try again.'**
  String get errorCaptchaFailed;

  /// No description provided for @errorServerUnavailable.
  ///
  /// In en, this message translates to:
  /// **'No server is available. Refresh the server list.'**
  String get errorServerUnavailable;

  /// No description provided for @errorProxyAuthRequired.
  ///
  /// In en, this message translates to:
  /// **'The proxy rejected the credentials.'**
  String get errorProxyAuthRequired;

  /// No description provided for @errorDns.
  ///
  /// In en, this message translates to:
  /// **'DNS lookup failed for the proxy server.'**
  String get errorDns;

  /// No description provided for @errorTcp.
  ///
  /// In en, this message translates to:
  /// **'Could not establish a TCP connection to the proxy port.'**
  String get errorTcp;

  /// No description provided for @errorTlsError.
  ///
  /// In en, this message translates to:
  /// **'Secure connection failed. The server certificate is not trusted.'**
  String get errorTlsError;

  /// No description provided for @errorTraffic.
  ///
  /// In en, this message translates to:
  /// **'Proxy connected, but traffic through the tunnel failed.'**
  String get errorTraffic;

  /// No description provided for @errorProbeTimeout.
  ///
  /// In en, this message translates to:
  /// **'Proxy check timed out.'**
  String get errorProbeTimeout;

  /// No description provided for @errorProbeFailed.
  ///
  /// In en, this message translates to:
  /// **'Proxy check failed.'**
  String get errorProbeFailed;

  /// No description provided for @errorAutoSwitchExhausted.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch paused — no healthy server is reachable right now.'**
  String get errorAutoSwitchExhausted;

  /// No description provided for @errorAdminRequired.
  ///
  /// In en, this message translates to:
  /// **'Administrator rights are required for the tunnel.'**
  String get errorAdminRequired;

  /// No description provided for @errorElevationCancelled.
  ///
  /// In en, this message translates to:
  /// **'Administrator permission was declined. Approve the prompt to connect.'**
  String get errorElevationCancelled;

  /// No description provided for @errorWintunMissing.
  ///
  /// In en, this message translates to:
  /// **'WinTUN is missing next to the core.'**
  String get errorWintunMissing;

  /// No description provided for @errorTunCollision.
  ///
  /// In en, this message translates to:
  /// **'All candidate tunnel subnets conflicted with existing adapters or routes.'**
  String get errorTunCollision;

  /// No description provided for @errorCoreUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The VPN core is not available on this device.'**
  String get errorCoreUnavailable;

  /// No description provided for @errorCoreStartFailed.
  ///
  /// In en, this message translates to:
  /// **'The VPN core could not start.'**
  String get errorCoreStartFailed;

  /// No description provided for @errorCoreExited.
  ///
  /// In en, this message translates to:
  /// **'The VPN core stopped unexpectedly.'**
  String get errorCoreExited;

  /// No description provided for @errorStorage.
  ///
  /// In en, this message translates to:
  /// **'Cannot access secure storage.'**
  String get errorStorage;

  /// No description provided for @errorUnknown.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong.'**
  String get errorUnknown;

  /// No description provided for @stateNotConnected.
  ///
  /// In en, this message translates to:
  /// **'Not connected'**
  String get stateNotConnected;

  /// No description provided for @stateConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting...'**
  String get stateConnecting;

  /// No description provided for @stateConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get stateConnected;

  /// No description provided for @stateSwitching.
  ///
  /// In en, this message translates to:
  /// **'Switching...'**
  String get stateSwitching;

  /// No description provided for @stateReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting...'**
  String get stateReconnecting;

  /// No description provided for @stateDisconnecting.
  ///
  /// In en, this message translates to:
  /// **'Disconnecting...'**
  String get stateDisconnecting;

  /// No description provided for @stateCancelling.
  ///
  /// In en, this message translates to:
  /// **'Cancelling...'**
  String get stateCancelling;

  /// No description provided for @stateError.
  ///
  /// In en, this message translates to:
  /// **'Connection failed'**
  String get stateError;

  /// No description provided for @orbConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get orbConnect;

  /// No description provided for @orbDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get orbDisconnect;

  /// No description provided for @orbCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get orbCancel;

  /// No description provided for @orbRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get orbRetry;

  /// No description provided for @orbBusy.
  ///
  /// In en, this message translates to:
  /// **'Wait'**
  String get orbBusy;

  /// No description provided for @tapToConnect.
  ///
  /// In en, this message translates to:
  /// **'Tap to start encrypted proxy tunnel'**
  String get tapToConnect;

  /// No description provided for @tapToDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Tap to disconnect safely'**
  String get tapToDisconnect;

  /// No description provided for @tapToCancel.
  ///
  /// In en, this message translates to:
  /// **'Tap to cancel attempt'**
  String get tapToCancel;

  /// No description provided for @phaseResolving.
  ///
  /// In en, this message translates to:
  /// **'Resolving server and port...'**
  String get phaseResolving;

  /// No description provided for @phaseStartingCore.
  ///
  /// In en, this message translates to:
  /// **'Starting tunnel engine...'**
  String get phaseStartingCore;

  /// No description provided for @phaseVerifyingPath.
  ///
  /// In en, this message translates to:
  /// **'Verifying HTTPS traffic path...'**
  String get phaseVerifyingPath;

  /// No description provided for @phaseFindingHealthy.
  ///
  /// In en, this message translates to:
  /// **'Finding a healthy server...'**
  String get phaseFindingHealthy;

  /// No description provided for @phaseSwitchingServer.
  ///
  /// In en, this message translates to:
  /// **'Switching server cleanly...'**
  String get phaseSwitchingServer;

  /// No description provided for @phaseAutoSwitching.
  ///
  /// In en, this message translates to:
  /// **'Auto-switching to healthy server...'**
  String get phaseAutoSwitching;

  /// No description provided for @phaseCancellingText.
  ///
  /// In en, this message translates to:
  /// **'Stopping engine cleanly...'**
  String get phaseCancellingText;

  /// No description provided for @autoSwitchedNote.
  ///
  /// In en, this message translates to:
  /// **'Switched automatically after traffic loss'**
  String get autoSwitchedNote;

  /// No description provided for @connectionSection.
  ///
  /// In en, this message translates to:
  /// **'Connection'**
  String get connectionSection;

  /// No description provided for @proxyPortLabel.
  ///
  /// In en, this message translates to:
  /// **'Proxy port'**
  String get proxyPortLabel;

  /// No description provided for @proxyPortAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get proxyPortAuto;

  /// No description provided for @proxyPortHint.
  ///
  /// In en, this message translates to:
  /// **'Verified Windscribe HTTPS proxy ports (443 / 9443).'**
  String get proxyPortHint;

  /// No description provided for @autoSwitchLabel.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch'**
  String get autoSwitchLabel;

  /// No description provided for @autoSwitchHint.
  ///
  /// In en, this message translates to:
  /// **'Switch to the best healthy allowed server after confirmed traffic loss.'**
  String get autoSwitchHint;

  /// No description provided for @autoSwitchIntervalLabel.
  ///
  /// In en, this message translates to:
  /// **'Check interval'**
  String get autoSwitchIntervalLabel;

  /// No description provided for @autoSwitchOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get autoSwitchOff;

  /// No description provided for @secondsShort.
  ///
  /// In en, this message translates to:
  /// **'{sec}s'**
  String secondsShort(int sec);

  /// No description provided for @activePortLabel.
  ///
  /// In en, this message translates to:
  /// **'Active port'**
  String get activePortLabel;

  /// No description provided for @autoSwitchActiveBadge.
  ///
  /// In en, this message translates to:
  /// **'Auto · {sec}s'**
  String autoSwitchActiveBadge(int sec);

  /// No description provided for @statusProbing.
  ///
  /// In en, this message translates to:
  /// **'Checking the proxy path...'**
  String get statusProbing;

  /// No description provided for @connectionDetails.
  ///
  /// In en, this message translates to:
  /// **'Connection details'**
  String get connectionDetails;

  /// No description provided for @proxyProbe.
  ///
  /// In en, this message translates to:
  /// **'Proxy path probe'**
  String get proxyProbe;

  /// No description provided for @probeNotRun.
  ///
  /// In en, this message translates to:
  /// **'Not checked yet'**
  String get probeNotRun;

  /// No description provided for @probeOk.
  ///
  /// In en, this message translates to:
  /// **'Passed'**
  String get probeOk;

  /// No description provided for @probeFailedLabel.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get probeFailedLabel;

  /// No description provided for @probeRttMs.
  ///
  /// In en, this message translates to:
  /// **'{ms} ms'**
  String probeRttMs(int ms);

  /// No description provided for @runProbe.
  ///
  /// In en, this message translates to:
  /// **'Check now'**
  String get runProbe;

  /// No description provided for @activeServer.
  ///
  /// In en, this message translates to:
  /// **'Active server'**
  String get activeServer;

  /// No description provided for @chooseServer.
  ///
  /// In en, this message translates to:
  /// **'Choose a server'**
  String get chooseServer;

  /// No description provided for @bestLocation.
  ///
  /// In en, this message translates to:
  /// **'Best location'**
  String get bestLocation;

  /// No description provided for @bestLocationSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Let Windscribe pick the closest server.'**
  String get bestLocationSubtitle;

  /// No description provided for @bestLocationSubtitleFirefox.
  ///
  /// In en, this message translates to:
  /// **'Let Firefox IP Protection pick the closest server.'**
  String get bestLocationSubtitleFirefox;

  /// No description provided for @serverFreeTag.
  ///
  /// In en, this message translates to:
  /// **'Free'**
  String get serverFreeTag;

  /// No description provided for @serverProTag.
  ///
  /// In en, this message translates to:
  /// **'Pro'**
  String get serverProTag;

  /// No description provided for @serverLockedHint.
  ///
  /// In en, this message translates to:
  /// **'Locked for free accounts'**
  String get serverLockedHint;

  /// No description provided for @navConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get navConnect;

  /// No description provided for @navServers.
  ///
  /// In en, this message translates to:
  /// **'Servers'**
  String get navServers;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @serversTitle.
  ///
  /// In en, this message translates to:
  /// **'Servers'**
  String get serversTitle;

  /// No description provided for @serversSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search countries or cities'**
  String get serversSearchHint;

  /// No description provided for @filterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get filterAll;

  /// No description provided for @filterFree.
  ///
  /// In en, this message translates to:
  /// **'Free'**
  String get filterFree;

  /// No description provided for @filterPro.
  ///
  /// In en, this message translates to:
  /// **'Pro'**
  String get filterPro;

  /// No description provided for @serversEmpty.
  ///
  /// In en, this message translates to:
  /// **'No servers match your search.'**
  String get serversEmpty;

  /// No description provided for @serversLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading servers...'**
  String get serversLoading;

  /// No description provided for @serversError.
  ///
  /// In en, this message translates to:
  /// **'Could not load the server list.'**
  String get serversError;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @selectedServer.
  ///
  /// In en, this message translates to:
  /// **'Selected server'**
  String get selectedServer;

  /// No description provided for @switchServer.
  ///
  /// In en, this message translates to:
  /// **'Switch server'**
  String get switchServer;

  /// No description provided for @connectToServer.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connectToServer;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @accountSection.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get accountSection;

  /// No description provided for @planFree.
  ///
  /// In en, this message translates to:
  /// **'Free'**
  String get planFree;

  /// No description provided for @planPro.
  ///
  /// In en, this message translates to:
  /// **'Pro'**
  String get planPro;

  /// No description provided for @accountStatusActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get accountStatusActive;

  /// No description provided for @accountStatusExpired.
  ///
  /// In en, this message translates to:
  /// **'Out of data or expired'**
  String get accountStatusExpired;

  /// No description provided for @accountStatusSuspended.
  ///
  /// In en, this message translates to:
  /// **'Suspended'**
  String get accountStatusSuspended;

  /// No description provided for @sessionSecured.
  ///
  /// In en, this message translates to:
  /// **'Session stored in OS secure storage'**
  String get sessionSecured;

  /// No description provided for @dataUsed.
  ///
  /// In en, this message translates to:
  /// **'Data used'**
  String get dataUsed;

  /// No description provided for @unlimited.
  ///
  /// In en, this message translates to:
  /// **'Unlimited'**
  String get unlimited;

  /// No description provided for @quotaOf.
  ///
  /// In en, this message translates to:
  /// **'{used} of {max}'**
  String quotaOf(String used, String max);

  /// No description provided for @signOut.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get signOut;

  /// No description provided for @appearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearance;

  /// No description provided for @theme.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get theme;

  /// No description provided for @themeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeDark;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @languageEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @languagePersian.
  ///
  /// In en, this message translates to:
  /// **'فارسی'**
  String get languagePersian;

  /// No description provided for @diagnostics.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get diagnostics;

  /// No description provided for @logsTitle.
  ///
  /// In en, this message translates to:
  /// **'Redacted logs'**
  String get logsTitle;

  /// No description provided for @logsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No log entries yet.'**
  String get logsEmpty;

  /// No description provided for @copyLogs.
  ///
  /// In en, this message translates to:
  /// **'Copy logs'**
  String get copyLogs;

  /// No description provided for @logsCopied.
  ///
  /// In en, this message translates to:
  /// **'Logs copied.'**
  String get logsCopied;

  /// No description provided for @redactedNote.
  ///
  /// In en, this message translates to:
  /// **'Tokens, passwords and auth headers are removed.'**
  String get redactedNote;

  /// No description provided for @about.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get about;

  /// No description provided for @versionLabel.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String versionLabel(String version);

  /// No description provided for @licenseLabel.
  ///
  /// In en, this message translates to:
  /// **'License: GPL-3.0-or-later'**
  String get licenseLabel;

  /// No description provided for @unofficialNote.
  ///
  /// In en, this message translates to:
  /// **'Unofficial client. Not affiliated with Windscribe.'**
  String get unofficialNote;

  /// No description provided for @adminHint.
  ///
  /// In en, this message translates to:
  /// **'NexVPN requests administrator permission automatically when connecting so the core can create the WinTUN interface.'**
  String get adminHint;

  /// No description provided for @signInToConnect.
  ///
  /// In en, this message translates to:
  /// **'Sign in to connect'**
  String get signInToConnect;

  /// No description provided for @signInToConnectHint.
  ///
  /// In en, this message translates to:
  /// **'Open Settings to sign in with your Windscribe account.'**
  String get signInToConnectHint;

  /// No description provided for @signInToLoadServers.
  ///
  /// In en, this message translates to:
  /// **'Sign in in Settings to load servers.'**
  String get signInToLoadServers;

  /// No description provided for @openSettingsAccount.
  ///
  /// In en, this message translates to:
  /// **'Open Account'**
  String get openSettingsAccount;

  /// No description provided for @signedOutLabel.
  ///
  /// In en, this message translates to:
  /// **'Signed out'**
  String get signedOutLabel;

  /// No description provided for @restoringSession.
  ///
  /// In en, this message translates to:
  /// **'Restoring session...'**
  String get restoringSession;

  /// No description provided for @probeTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Probe target'**
  String get probeTargetLabel;

  /// No description provided for @latencyBreakdown.
  ///
  /// In en, this message translates to:
  /// **'Latency breakdown'**
  String get latencyBreakdown;

  /// No description provided for @phaseDns.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get phaseDns;

  /// No description provided for @phaseTcp.
  ///
  /// In en, this message translates to:
  /// **'TCP'**
  String get phaseTcp;

  /// No description provided for @phaseProxyTls.
  ///
  /// In en, this message translates to:
  /// **'Proxy TLS'**
  String get phaseProxyTls;

  /// No description provided for @phaseProxyAuth.
  ///
  /// In en, this message translates to:
  /// **'CONNECT / Auth'**
  String get phaseProxyAuth;

  /// No description provided for @phaseTargetTls.
  ///
  /// In en, this message translates to:
  /// **'Target TLS'**
  String get phaseTargetTls;

  /// No description provided for @phaseHttp.
  ///
  /// In en, this message translates to:
  /// **'First HTTP'**
  String get phaseHttp;

  /// No description provided for @phaseSetup.
  ///
  /// In en, this message translates to:
  /// **'Setup'**
  String get phaseSetup;

  /// No description provided for @phaseWarmRtt.
  ///
  /// In en, this message translates to:
  /// **'Warm RTT'**
  String get phaseWarmRtt;

  /// No description provided for @phaseTotal.
  ///
  /// In en, this message translates to:
  /// **'Cold total'**
  String get phaseTotal;

  /// No description provided for @tunnelAddress.
  ///
  /// In en, this message translates to:
  /// **'Tunnel subnet'**
  String get tunnelAddress;

  /// No description provided for @reconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get reconnect;

  /// No description provided for @retrySession.
  ///
  /// In en, this message translates to:
  /// **'Retry session'**
  String get retrySession;

  /// No description provided for @winMinimize.
  ///
  /// In en, this message translates to:
  /// **'Minimize'**
  String get winMinimize;

  /// No description provided for @winMaximize.
  ///
  /// In en, this message translates to:
  /// **'Maximize'**
  String get winMaximize;

  /// No description provided for @winRestore.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get winRestore;

  /// No description provided for @winClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get winClose;

  /// No description provided for @toggleTheme.
  ///
  /// In en, this message translates to:
  /// **'Toggle theme'**
  String get toggleTheme;

  /// No description provided for @warmRttHint.
  ///
  /// In en, this message translates to:
  /// **'Warm keep-alive HTTP RTT through the tunnel'**
  String get warmRttHint;

  /// No description provided for @coldHttpHint.
  ///
  /// In en, this message translates to:
  /// **'First HTTP HEAD response time (excludes setup)'**
  String get coldHttpHint;

  /// No description provided for @clearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get clearSearch;

  /// No description provided for @checking.
  ///
  /// In en, this message translates to:
  /// **'Checking...'**
  String get checking;

  /// No description provided for @hostsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} {count, plural, =1{host} other{hosts}}'**
  String hostsCount(int count);

  /// No description provided for @sortDefault.
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get sortDefault;

  /// No description provided for @sortLatency.
  ///
  /// In en, this message translates to:
  /// **'Latency'**
  String get sortLatency;

  /// No description provided for @measureLatency.
  ///
  /// In en, this message translates to:
  /// **'Ping'**
  String get measureLatency;

  /// No description provided for @refreshServers.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get refreshServers;

  /// No description provided for @updatingServers.
  ///
  /// In en, this message translates to:
  /// **'Updating...'**
  String get updatingServers;

  /// No description provided for @stopMeasuring.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get stopMeasuring;

  /// No description provided for @latencyUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Unreach.'**
  String get latencyUnreachable;

  /// No description provided for @bestLocationMeasuring.
  ///
  /// In en, this message translates to:
  /// **'Measuring fastest location...'**
  String get bestLocationMeasuring;

  /// No description provided for @bestLocationUnreachable.
  ///
  /// In en, this message translates to:
  /// **'No reachable server yet — tap to retry.'**
  String get bestLocationUnreachable;

  /// No description provided for @bestLocationAutoTag.
  ///
  /// In en, this message translates to:
  /// **'AUTO'**
  String get bestLocationAutoTag;

  /// No description provided for @activeTag.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get activeTag;

  /// No description provided for @locationsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} {count, plural, =1{location} other{locations}}'**
  String locationsCount(int count);

  /// No description provided for @citiesCount.
  ///
  /// In en, this message translates to:
  /// **'{count} {count, plural, =1{city} other{cities}}'**
  String citiesCount(int count);

  /// No description provided for @probeKeptActive.
  ///
  /// In en, this message translates to:
  /// **'Check timed out — tunnel stayed active.'**
  String get probeKeptActive;

  /// No description provided for @sessionOfflineNote.
  ///
  /// In en, this message translates to:
  /// **'Using saved session — API unreachable right now.'**
  String get sessionOfflineNote;

  /// No description provided for @serversStaleNote.
  ///
  /// In en, this message translates to:
  /// **'Showing saved server list — refresh failed.'**
  String get serversStaleNote;

  /// No description provided for @updateTitle.
  ///
  /// In en, this message translates to:
  /// **'Software update'**
  String get updateTitle;

  /// No description provided for @updateCheck.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get updateCheck;

  /// No description provided for @updateUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Verified updates are not configured for this build.'**
  String get updateUnavailable;

  /// No description provided for @updateCurrent.
  ///
  /// In en, this message translates to:
  /// **'Up to date'**
  String get updateCurrent;

  /// No description provided for @updateAvailable.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is available'**
  String updateAvailable(String version);

  /// No description provided for @updateSize.
  ///
  /// In en, this message translates to:
  /// **'Download size: {size} MB'**
  String updateSize(String size);

  /// No description provided for @updateChanges.
  ///
  /// In en, this message translates to:
  /// **'Release notes'**
  String get updateChanges;

  /// No description provided for @updateDownload.
  ///
  /// In en, this message translates to:
  /// **'Download update'**
  String get updateDownload;

  /// No description provided for @updateInstall.
  ///
  /// In en, this message translates to:
  /// **'Install update'**
  String get updateInstall;

  /// No description provided for @updateCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get updateCancel;

  /// No description provided for @updateChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking signed release metadata…'**
  String get updateChecking;

  /// No description provided for @updatePreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing verified installer…'**
  String get updatePreparing;

  /// No description provided for @updateProgress.
  ///
  /// In en, this message translates to:
  /// **'Downloading… {percent}%'**
  String updateProgress(int percent);

  /// No description provided for @updateInstallTitle.
  ///
  /// In en, this message translates to:
  /// **'Install version {version}?'**
  String updateInstallTitle(String version);

  /// No description provided for @updateInstallConfirm.
  ///
  /// In en, this message translates to:
  /// **'The app may close during installation. Continue to the system installer, which will ask for your approval. Your VPN must remain disconnected.'**
  String get updateInstallConfirm;

  /// No description provided for @updateNetworkFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not reach GitHub Releases. Try again later.'**
  String get updateNetworkFailed;

  /// No description provided for @updateVerificationFailed.
  ///
  /// In en, this message translates to:
  /// **'Release verification failed. No update can be installed.'**
  String get updateVerificationFailed;

  /// No description provided for @updateDownloadFailed.
  ///
  /// In en, this message translates to:
  /// **'The download was incomplete or its hash did not match. Download again.'**
  String get updateDownloadFailed;

  /// No description provided for @updateCancelled.
  ///
  /// In en, this message translates to:
  /// **'Update cancelled.'**
  String get updateCancelled;

  /// No description provided for @updateInstallFailed.
  ///
  /// In en, this message translates to:
  /// **'The system installer could not be opened or rejected the file.'**
  String get updateInstallFailed;

  /// No description provided for @updateDisconnectFirst.
  ///
  /// In en, this message translates to:
  /// **'Disconnect the VPN before installing an update.'**
  String get updateDisconnectFirst;

  /// No description provided for @updateInstallPermission.
  ///
  /// In en, this message translates to:
  /// **'Allow installs from NexVPN in Android Settings, then return and tap Install update again.'**
  String get updateInstallPermission;

  /// No description provided for @updateInstallerOpened.
  ///
  /// In en, this message translates to:
  /// **'System installer opened. Complete installation there.'**
  String get updateInstallerOpened;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'fa'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'fa':
      return AppLocalizationsFa();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
