import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:nexvpn/core/config/singbox_config_builder.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/provider_metadata.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';

/// Fake Dio adapter for API client tests. Records every request.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonResponse(Object body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
    },
  );
}

DioException transportError(RequestOptions options, {DioExceptionType? type}) {
  return DioException(
    requestOptions: options,
    type: type ?? DioExceptionType.connectionError,
    error: 'simulated transport failure',
    message: 'simulated transport failure',
  );
}

const AuthSession testSession = AuthSession(
  username: 'tester',
  sessionAuthHash: 'session-hash-123',
  isPremium: false,
  status: 1,
  trafficUsed: 1024 * 1024 * 100,
  trafficMax: 1024 * 1024 * 1024 * 2,
  locHash: 'ab12',
  alc: <String>['us'],
);

const ProxyCredentials testCredentials = ProxyCredentials(
  username: 'proxyuser',
  password: 'proxypass',
);

class FakeVpnProvider implements VpnProvider {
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
  List<String> get extraRemoteDomains => const <String>[];

  FakeVpnProvider({
    this.credentials = testCredentials,
    this.session = testSession,
    this.nodes = const <ServerNode>[],
    this.bestLocation,
  });

  ProxyCredentials credentials;
  AuthSession session;
  List<ServerNode> nodes;
  BestLocation? bestLocation;
  int credentialFetches = 0;
  int logouts = 0;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }

  @override
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) async {
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }

  @override
  Future<AuthSession?> restoreSession() async => session;

  @override
  Future<AuthSession> refreshSession(AuthSession session) async => session;

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async => nodes;

  @override
  Future<BestLocation?> fetchBestLocation(AuthSession session) async => bestLocation;

  @override
  Future<ProxyCredentials> fetchProxyCredentials(AuthSession session) async {
    credentialFetches++;
    return credentials;
  }

  @override
  Future<void> logout(AuthSession session) async {
    logouts++;
  }
}

class FakeTunnelEngine implements TunnelEngine {
  FakeTunnelEngine({
    this.probeResults = const <ProbeResult>[],
    this.startError,
    this.available = true,
  });

  List<ProbeResult> probeResults;
  AppError? startError;
  bool available;

  final List<String> startedConfigs = <String>[];
  final List<String> startedProbeConfigs = <String>[];
  final List<String> reloadedConfigs = <String>[];
  int stops = 0;
  int probeCalls = 0;
  final StreamController<EngineEvent> _events = StreamController<EngineEvent>.broadcast();

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    if (startError != null) throw startError!;
    startedConfigs.add(configJson);
    if (probeConfigJson != null) startedProbeConfigs.add(probeConfigJson);
  }

  @override
  Future<ProbeResult> reload(String configJson, {required bool Function() shouldCommit, String? probeConfigJson}) async {
    if (startError != null) throw startError!;
    reloadedConfigs.add(configJson);
    startedConfigs.add(configJson);
    if (probeConfigJson != null) startedProbeConfigs.add(probeConfigJson);
    final result = await probe();
    if (result.ok && !shouldCommit()) return ProbeResult.failure(ProbeStatus.connectFailed, 'aborted');
    return result;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  void emitEvent(EngineEvent event) => _events.add(event);

  @override
  Future<ProbeResult> probe({
    String targetHost = 'cp.cloudflare.com',
    int timeoutMs = 8000,
    bool detailed = false,
  }) async {
    probeCalls++;
    if (probeResults.isEmpty) {
      return const ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 42, target: 'cp.cloudflare.com:443');
    }
    final index = (probeCalls - 1).clamp(0, probeResults.length - 1);
    return probeResults[index];
  }
}
