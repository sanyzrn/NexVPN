import '../../core/config/singbox_config_builder.dart';
import '../../core/domain/app_error.dart';
import '../../core/domain/provider_metadata.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';
import '../../core/logging/redacted_logger.dart';
import '../../core/storage/secure_credential_store.dart';
import 'windscribe_api_client.dart';
import 'windscribe_error_mapper.dart';
import 'windscribe_models.dart';

/// Self-contained Windscribe HTTPS Proxy provider.
///
/// The account password lives only in transient memory while login/2FA is
/// in progress. Only `session_auth_hash` and decoded proxy credentials are
/// written to secure storage.
class WindscribeProvider implements VpnProvider {
  WindscribeProvider({
    required WindscribeApiClient client,
    required CredentialStore store,
    RedactedLogger? logger,
  })  : _client = client,
        _store = store,
        _logger = logger;

  final WindscribeApiClient _client;
  final CredentialStore _store;
  final RedactedLogger? _logger;
  final SingboxConfigBuilder _builder = SingboxConfigBuilder();

  @override
  VpnProviderId get providerId => VpnProviderId.windscribe;

  @override
  ProviderMetadata get metadata => const ProviderMetadata(
        id: VpnProviderId.windscribe,
        displayName: 'Windscribe',
        protocolName: 'HTTPS Proxy',
        supportsCaptcha: true,
        supportsPortSelection: true,
      );

  @override
  int get defaultPort => SingboxConfigBuilder.proxyPort;

  @override
  List<int> candidatePorts({
    required ProxyPortMode portMode,
    int? workingPort,
    ServerNode? node,
  }) =>
      portMode.candidatePorts(preferredWorkingPort: workingPort);

  @override
  String buildTunnelConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
  }) =>
      _builder.buildJson(
        hostname: node.hostname,
        username: credentials.username,
        password: credentials.password,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
        tunAddress: tunAddress,
      );

  @override
  String buildProbeConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
  }) =>
      _builder.buildProbeJson(
        hostname: node.hostname,
        username: credentials.username,
        password: credentials.password,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
      );

  @override
  List<String> get extraRemoteDomains => _client.activeExtraApiDomains;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    final token = await _client.loginToken(username: username, password: password);
    if (token.captcha != null) {
      _logger?.info('login requires captcha');
      return LoginResult(
        outcome: LoginOutcome.requiresCaptcha,
        captcha: token.captcha,
        secureToken: token.secureToken,
      );
    }
    return _createSession(
      username: username,
      password: password,
      secureToken: token.secureToken,
      twoFactorCode: twoFactorCode,
    );
  }

  @override
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) {
    return _createSession(
      username: username,
      password: password,
      secureToken: secureToken,
      twoFactorCode: twoFactorCode,
      captchaSolution: captchaSolution,
      captchaTrail: captchaTrail,
    );
  }

  Future<LoginResult> _createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) async {
    try {
      final json = await _client.createSession(
        username: username,
        password: password,
        secureToken: secureToken,
        twoFactorCode: twoFactorCode,
        captchaSolution: captchaSolution,
        captchaTrail: captchaTrail,
      );
      final session = WindscribeModels.parseSession(json).copyWith(
        lastVerifiedAt: DateTime.now().toUtc(),
      );
      // The auth notifier owns persistence after checking the request generation.
      _logger?.info('login ok');
      return LoginResult(outcome: LoginOutcome.authenticated, session: session);
    } on AppError catch (err) {
      // Once POST /Session responds with 1340/1341, the single-use secure_token
      // has been consumed by Windscribe. Always return secureToken: null so the
      // next 2FA submission fetches a brand-new token via AuthToken/login
      // instead of triggering API error 708.
      if (err.code == AppErrorCode.twoFactorRequired) {
        _logger?.info('login requires 2FA code (ws=${err.wsErrorCode ?? 1340})');
        return const LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: null,
        );
      }
      if (err.code == AppErrorCode.twoFactorInvalid) {
        _logger?.warn('login 2FA code rejected (ws=${err.wsErrorCode ?? 1341})');
        return LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: null,
          error: err,
        );
      }
      if (err.code == AppErrorCode.unknown && looksLikeTwoFactorRequired(err.detail)) {
        return const LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: null,
        );
      }
      if (err.code == AppErrorCode.unknown && looksLikeTwoFactorError(err.detail)) {
        return LoginResult(
          outcome: LoginOutcome.requiresTwoFactor,
          secureToken: null,
          error: AppError(AppErrorCode.twoFactorInvalid, detail: err.detail),
        );
      }
      rethrow;
    }
  }

  @override
  Future<AuthSession?> restoreSession() async {
    final hash = await _store.readSessionAuthHash(provider: providerId);
    if (hash == null) return null;
    final json = await _client.getSession(hash);
    final session = WindscribeModels.parseSession(json, fallbackSessionHash: hash).copyWith(
      lastVerifiedAt: DateTime.now().toUtc(),
    );
    return session;
  }

  @override
  Future<AuthSession> refreshSession(AuthSession session) async {
    final json = await _client.getSession(session.sessionAuthHash);
    final refreshed = WindscribeModels.parseSession(json, fallbackSessionHash: session.sessionAuthHash).copyWith(
      lastVerifiedAt: DateTime.now().toUtc(),
    );
    return refreshed;
  }

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async {
    final list = await _client.serverList(
      isPremium: session.isPremium,
      locHash: session.locHash,
      alc: session.alc,
    );
    return list.toNodes(
      isPremium: session.isPremium,
      locHash: session.locHash,
      allowList: session.alc,
    );
  }

  @override
  Future<BestLocation?> fetchBestLocation(AuthSession session) => _client.bestLocation(session.sessionAuthHash);

  @override
  Future<ProxyCredentials> fetchProxyCredentials(AuthSession session) async {
    final credentials = await _client.serverCredentials(session.sessionAuthHash);
    await _store.writeProxyCredentials(
      credentials,
      forSession: session.sessionAuthHash,
      provider: providerId,
    );
    return credentials;
  }

  @override
  Future<void> logout(AuthSession session) async {
    await _client.deleteSessionBestEffort(session.sessionAuthHash);
    await _store.clearAll(provider: providerId);
    _logger?.info('signed out and cleared stored secrets');
  }
}
