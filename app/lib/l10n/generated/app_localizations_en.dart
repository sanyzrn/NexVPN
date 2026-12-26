// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'NexVPN';

  @override
  String get protocolName => 'HTTPS Proxy';

  @override
  String get providerLabel => 'VPN provider';

  @override
  String get providerWindscribe => 'Windscribe';

  @override
  String get providerFirefox => 'Firefox IP Protection';

  @override
  String get signInSubtitleFirefox => 'Sign in with your Mozilla account.';

  @override
  String get emailLabel => 'Email';

  @override
  String get emailHint => 'you@example.com';

  @override
  String get twoFactorHelpFirefox =>
      'Enter the code from your email or authenticator app.';

  @override
  String get firefoxUnofficialNote =>
      'Unofficial client. Not affiliated with Mozilla or Firefox.';

  @override
  String get firefoxPortHint =>
      'Firefox IP Protection selects the HTTPS proxy port from the server list.';

  @override
  String get errorQuotaExceeded => 'Data quota exceeded for this account.';

  @override
  String get signInTitle => 'Welcome back';

  @override
  String get signInSubtitle => 'Sign in with your Windscribe account.';

  @override
  String get usernameLabel => 'Username';

  @override
  String get usernameHint => 'Windscribe username';

  @override
  String get passwordLabel => 'Password';

  @override
  String get passwordHint => 'Password';

  @override
  String get twoFactorLabel => 'Two-factor code';

  @override
  String get twoFactorHint => '6-digit code';

  @override
  String get twoFactorHelp => 'Enter the code from your authenticator app.';

  @override
  String get signInButton => 'Sign in';

  @override
  String get signingIn => 'Signing in...';

  @override
  String get captchaTitle => 'Verify you are human';

  @override
  String get captchaHint => 'Drag the puzzle piece into place.';

  @override
  String get captchaVerify => 'Verify and sign in';

  @override
  String get captchaRequired => 'Windscribe asked for a human check.';

  @override
  String get cancel => 'Cancel';

  @override
  String get errorNetwork => 'Cannot reach Windscribe. Check your connection.';

  @override
  String get errorTimeout => 'The request timed out. Try again.';

  @override
  String get errorInvalidCredentials => 'Invalid username or password.';

  @override
  String get errorRateLimited =>
      'Too many failed attempts. Wait and try again.';

  @override
  String get errorSessionInvalid =>
      'Session is no longer valid. Sign in again.';

  @override
  String get errorSessionExpired => 'Session expired. Sign in again.';

  @override
  String get errorNotAvailable => 'Not available for this connection type.';

  @override
  String get errorAccountSuspended => 'This account is suspended.';

  @override
  String get errorIpBlocked => 'Network activity was flagged. Try again later.';

  @override
  String get errorAuthHashMissing => 'Request signature was rejected.';

  @override
  String get errorAuthTokenInvalid =>
      'Login verification token expired. Try signing in again.';

  @override
  String get errorSessionCreate => 'Could not create a user session.';

  @override
  String get errorTwoFactorRequired => 'Enter your two-factor code.';

  @override
  String get errorTwoFactorInvalid => 'The two-factor code is not valid.';

  @override
  String get errorCaptchaFailed =>
      'The human check was not accepted. Try again.';

  @override
  String get errorServerUnavailable =>
      'No server is available. Refresh the server list.';

  @override
  String get errorProxyAuthRequired => 'The proxy rejected the credentials.';

  @override
  String get errorDns => 'DNS lookup failed for the proxy server.';

  @override
  String get errorTcp =>
      'Could not establish a TCP connection to the proxy port.';

  @override
  String get errorTlsError =>
      'Secure connection failed. The server certificate is not trusted.';

  @override
  String get errorTraffic =>
      'Proxy connected, but traffic through the tunnel failed.';

  @override
  String get errorProbeTimeout => 'Proxy check timed out.';

  @override
  String get errorProbeFailed => 'Proxy check failed.';

  @override
  String get errorAutoSwitchExhausted =>
      'Auto-switch paused — no healthy server is reachable right now.';

  @override
  String get errorAdminRequired =>
      'Administrator rights are required for the tunnel.';

  @override
  String get errorElevationCancelled =>
      'Administrator permission was declined. Approve the prompt to connect.';

  @override
  String get errorWintunMissing => 'WinTUN is missing next to the core.';

  @override
  String get errorTunCollision =>
      'All candidate tunnel subnets conflicted with existing adapters or routes.';

  @override
  String get errorCoreUnavailable =>
      'The VPN core is not available on this device.';

  @override
  String get errorCoreStartFailed => 'The VPN core could not start.';

  @override
  String get errorCoreExited => 'The VPN core stopped unexpectedly.';

  @override
  String get errorStorage => 'Cannot access secure storage.';

  @override
  String get errorUnknown => 'Something went wrong.';

  @override
  String get stateNotConnected => 'Not connected';

  @override
  String get stateConnecting => 'Connecting...';

  @override
  String get stateConnected => 'Connected';

  @override
  String get stateSwitching => 'Switching...';

  @override
  String get stateReconnecting => 'Reconnecting...';

  @override
  String get stateDisconnecting => 'Disconnecting...';

  @override
  String get stateCancelling => 'Cancelling...';

  @override
  String get stateError => 'Connection failed';

  @override
  String get orbConnect => 'Connect';

  @override
  String get orbDisconnect => 'Disconnect';

  @override
  String get orbCancel => 'Cancel';

  @override
  String get orbRetry => 'Retry';

  @override
  String get orbBusy => 'Wait';

  @override
  String get tapToConnect => 'Tap to start encrypted proxy tunnel';

  @override
  String get tapToDisconnect => 'Tap to disconnect safely';

  @override
  String get tapToCancel => 'Tap to cancel attempt';

  @override
  String get phaseResolving => 'Resolving server and port...';

  @override
  String get phaseStartingCore => 'Starting tunnel engine...';

  @override
  String get phaseVerifyingPath => 'Verifying HTTPS traffic path...';

  @override
  String get phaseFindingHealthy => 'Finding a healthy server...';

  @override
  String get phaseSwitchingServer => 'Switching server cleanly...';

  @override
  String get phaseAutoSwitching => 'Auto-switching to healthy server...';

  @override
  String get phaseCancellingText => 'Stopping engine cleanly...';

  @override
  String get autoSwitchedNote => 'Switched automatically after traffic loss';

  @override
  String get connectionSection => 'Connection';

  @override
  String get proxyPortLabel => 'Proxy port';

  @override
  String get proxyPortAuto => 'Auto';

  @override
  String get proxyPortHint =>
      'Verified Windscribe HTTPS proxy ports (443 / 9443).';

  @override
  String get autoSwitchLabel => 'Auto-switch';

  @override
  String get autoSwitchHint =>
      'Switch to the best healthy allowed server after confirmed traffic loss.';

  @override
  String get autoSwitchIntervalLabel => 'Check interval';

  @override
  String get autoSwitchOff => 'Off';

  @override
  String secondsShort(int sec) {
    return '${sec}s';
  }

  @override
  String get activePortLabel => 'Active port';

  @override
  String autoSwitchActiveBadge(int sec) {
    return 'Auto · ${sec}s';
  }

  @override
  String get statusProbing => 'Checking the proxy path...';

  @override
  String get connectionDetails => 'Connection details';

  @override
  String get proxyProbe => 'Proxy path probe';

  @override
  String get probeNotRun => 'Not checked yet';

  @override
  String get probeOk => 'Passed';

  @override
  String get probeFailedLabel => 'Failed';

  @override
  String probeRttMs(int ms) {
    return '$ms ms';
  }

  @override
  String get runProbe => 'Check now';

  @override
  String get activeServer => 'Active server';

  @override
  String get chooseServer => 'Choose a server';

  @override
  String get bestLocation => 'Best location';

  @override
  String get bestLocationSubtitle => 'Let Windscribe pick the closest server.';

  @override
  String get bestLocationSubtitleFirefox =>
      'Let Firefox IP Protection pick the closest server.';

  @override
  String get serverFreeTag => 'Free';

  @override
  String get serverProTag => 'Pro';

  @override
  String get serverLockedHint => 'Locked for free accounts';

  @override
  String get navConnect => 'Connect';

  @override
  String get navServers => 'Servers';

  @override
  String get navSettings => 'Settings';

  @override
  String get serversTitle => 'Servers';

  @override
  String get serversSearchHint => 'Search countries or cities';

  @override
  String get filterAll => 'All';

  @override
  String get filterFree => 'Free';

  @override
  String get filterPro => 'Pro';

  @override
  String get serversEmpty => 'No servers match your search.';

  @override
  String get serversLoading => 'Loading servers...';

  @override
  String get serversError => 'Could not load the server list.';

  @override
  String get retry => 'Retry';

  @override
  String get selectedServer => 'Selected server';

  @override
  String get switchServer => 'Switch server';

  @override
  String get connectToServer => 'Connect';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get accountSection => 'Account';

  @override
  String get planFree => 'Free';

  @override
  String get planPro => 'Pro';

  @override
  String get accountStatusActive => 'Active';

  @override
  String get accountStatusExpired => 'Out of data or expired';

  @override
  String get accountStatusSuspended => 'Suspended';

  @override
  String get sessionSecured => 'Session stored in OS secure storage';

  @override
  String get dataUsed => 'Data used';

  @override
  String get unlimited => 'Unlimited';

  @override
  String quotaOf(String used, String max) {
    return '$used of $max';
  }

  @override
  String get signOut => 'Sign out';

  @override
  String get appearance => 'Appearance';

  @override
  String get theme => 'Theme';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get language => 'Language';

  @override
  String get languageEnglish => 'English';

  @override
  String get languagePersian => 'فارسی';

  @override
  String get diagnostics => 'Diagnostics';

  @override
  String get logsTitle => 'Redacted logs';

  @override
  String get logsEmpty => 'No log entries yet.';

  @override
  String get copyLogs => 'Copy logs';

  @override
  String get logsCopied => 'Logs copied.';

  @override
  String get redactedNote => 'Tokens, passwords and auth headers are removed.';

  @override
  String get about => 'About';

  @override
  String versionLabel(String version) {
    return 'Version $version';
  }

  @override
  String get licenseLabel => 'License: GPL-3.0-or-later';

  @override
  String get unofficialNote =>
      'Unofficial client. Not affiliated with Windscribe.';

  @override
  String get adminHint =>
      'NexVPN requests administrator permission automatically when connecting so the core can create the WinTUN interface.';

  @override
  String get signInToConnect => 'Sign in to connect';

  @override
  String get signInToConnectHint =>
      'Open Settings to sign in with your Windscribe account.';

  @override
  String get signInToLoadServers => 'Sign in in Settings to load servers.';

  @override
  String get openSettingsAccount => 'Open Account';

  @override
  String get signedOutLabel => 'Signed out';

  @override
  String get restoringSession => 'Restoring session...';

  @override
  String get probeTargetLabel => 'Probe target';

  @override
  String get latencyBreakdown => 'Latency breakdown';

  @override
  String get phaseDns => 'DNS';

  @override
  String get phaseTcp => 'TCP';

  @override
  String get phaseProxyTls => 'Proxy TLS';

  @override
  String get phaseProxyAuth => 'CONNECT / Auth';

  @override
  String get phaseTargetTls => 'Target TLS';

  @override
  String get phaseHttp => 'First HTTP';

  @override
  String get phaseSetup => 'Setup';

  @override
  String get phaseWarmRtt => 'Warm RTT';

  @override
  String get phaseTotal => 'Cold total';

  @override
  String get tunnelAddress => 'Tunnel subnet';

  @override
  String get reconnect => 'Reconnect';

  @override
  String get retrySession => 'Retry session';

  @override
  String get winMinimize => 'Minimize';

  @override
  String get winMaximize => 'Maximize';

  @override
  String get winRestore => 'Restore';

  @override
  String get winClose => 'Close';

  @override
  String get toggleTheme => 'Toggle theme';

  @override
  String get warmRttHint => 'Warm keep-alive HTTP RTT through the tunnel';

  @override
  String get coldHttpHint => 'First HTTP HEAD response time (excludes setup)';

  @override
  String get clearSearch => 'Clear search';

  @override
  String get checking => 'Checking...';

  @override
  String hostsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hosts',
      one: 'host',
    );
    return '$count $_temp0';
  }

  @override
  String get sortDefault => 'Default';

  @override
  String get sortLatency => 'Latency';

  @override
  String get measureLatency => 'Ping';

  @override
  String get refreshServers => 'Refresh';

  @override
  String get updatingServers => 'Updating...';

  @override
  String get stopMeasuring => 'Stop';

  @override
  String get latencyUnreachable => 'Unreach.';

  @override
  String get bestLocationMeasuring => 'Measuring fastest location...';

  @override
  String get bestLocationUnreachable =>
      'No reachable server yet — tap to retry.';

  @override
  String get bestLocationAutoTag => 'AUTO';

  @override
  String get activeTag => 'Active';

  @override
  String locationsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'locations',
      one: 'location',
    );
    return '$count $_temp0';
  }

  @override
  String citiesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'cities',
      one: 'city',
    );
    return '$count $_temp0';
  }

  @override
  String get probeKeptActive => 'Check timed out — tunnel stayed active.';

  @override
  String get sessionOfflineNote =>
      'Using saved session — API unreachable right now.';

  @override
  String get serversStaleNote => 'Showing saved server list — refresh failed.';

  @override
  String get updateTitle => 'Software update';

  @override
  String get updateCheck => 'Check for updates';

  @override
  String get updateUnavailable =>
      'Verified updates are not configured for this build.';

  @override
  String get updateCurrent => 'Up to date';

  @override
  String updateAvailable(String version) {
    return 'Version $version is available';
  }

  @override
  String updateSize(String size) {
    return 'Download size: $size MB';
  }

  @override
  String get updateChanges => 'Release notes';

  @override
  String get updateDownload => 'Download update';

  @override
  String get updateInstall => 'Install update';

  @override
  String get updateCancel => 'Cancel';

  @override
  String get updateChecking => 'Checking signed release metadata…';

  @override
  String get updatePreparing => 'Preparing verified installer…';

  @override
  String updateProgress(int percent) {
    return 'Downloading… $percent%';
  }

  @override
  String updateInstallTitle(String version) {
    return 'Install version $version?';
  }

  @override
  String get updateInstallConfirm =>
      'The app may close during installation. Continue to the system installer, which will ask for your approval. Your VPN must remain disconnected.';

  @override
  String get updateNetworkFailed =>
      'Could not reach GitHub Releases. Try again later.';

  @override
  String get updateVerificationFailed =>
      'Release verification failed. No update can be installed.';

  @override
  String get updateDownloadFailed =>
      'The download was incomplete or its hash did not match. Download again.';

  @override
  String get updateCancelled => 'Update cancelled.';

  @override
  String get updateInstallFailed =>
      'The system installer could not be opened or rejected the file.';

  @override
  String get updateDisconnectFirst =>
      'Disconnect the VPN before installing an update.';

  @override
  String get updateInstallPermission =>
      'Allow installs from NexVPN in Android Settings, then return and tap Install update again.';

  @override
  String get updateInstallerOpened =>
      'System installer opened. Complete installation there.';
}
