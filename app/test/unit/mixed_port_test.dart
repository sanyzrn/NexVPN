import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/config/singbox_config_builder.dart';
import 'package:nexvpn/core/domain/connection_state.dart';
import 'package:nexvpn/core/domain/provider_metadata.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/engine/latency_service.dart';
import 'package:nexvpn/providers/firefox/firefox_config_builder.dart';
import 'package:nexvpn/state/auth_controller.dart';
import 'package:nexvpn/state/latency_provider.dart';
import 'package:nexvpn/state/providers.dart';
import 'package:nexvpn/state/settings_controller.dart';
import 'package:nexvpn/state/tunnel_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

final DateTime _now = DateTime.now().toUtc();

String _jwt() {
  String enc(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${enc(<String, dynamic>{'alg': 'none'})}.'
      '${enc(<String, dynamic>{'exp': _now.millisecondsSinceEpoch ~/ 1000 + 3600})}.sig';
}

final AuthSession _ffSession = AuthSession(
  providerId: VpnProviderId.firefoxIpProtection,
  username: 'user@example.com',
  sessionAuthHash: 'uid-mixed',
  isPremium: true,
  status: 1,
  trafficUsed: 0,
  trafficMax: 1000,
  locHash: '',
  accessToken: 'access-token',
  refreshToken: 'refresh-token',
  accessTokenExpiresAt: _now.add(const Duration(hours: 1)),
);

ServerNode _node({
  required int dcId,
  required String cc,
  required String host,
  required int port,
}) =>
    ServerNode(
      dcId: dcId,
      city: cc,
      nick: cc.toLowerCase(),
      countryCode: cc,
      countryName: cc,
      hostname: host,
      weight: 5,
      health: 2,
      isPro: false,
      locked: false,
      port: port,
    );

class _MixedPortProvider extends FakeVpnProvider {
  _MixedPortProvider({
    required super.session,
    required super.nodes,
    required super.credentials,
  });

  final FirefoxConfigBuilder _ff = FirefoxConfigBuilder();

  @override
  VpnProviderId get providerId => VpnProviderId.firefoxIpProtection;

  @override
  ProviderMetadata get metadata => const ProviderMetadata(
        id: VpnProviderId.firefoxIpProtection,
        displayName: 'Firefox IP Protection',
        protocolName: 'Firefox VPN',
        supportsCaptcha: false,
        supportsPortSelection: false,
      );

  @override
  int get defaultPort => 2499;

  @override
  List<int> candidatePorts({
    required ProxyPortMode portMode,
    int? workingPort,
    ServerNode? node,
  }) {
    final p = node?.port ?? 0;
    return <int>[p == 0 ? 2499 : p];
  }

  @override
  String buildTunnelConfig({
    required ServerNode node,
    required ProxyCredentials credentials,
    required int port,
    required List<String> siblingHostnames,
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
  }) =>
      _ff.buildJson(
        hostname: node.hostname,
        bearerToken: credentials.bearerToken!,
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
      _ff.buildProbeJson(
        hostname: node.hostname,
        bearerToken: credentials.bearerToken!,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
      );

  @override
  Future<BestLocation?> fetchBestLocation(AuthSession session) async => null;
}

class _RecordingProber implements HostLatencyProber {
  _RecordingProber(this.reachable);
  final Map<String, int> reachable;
  final List<({List<String> hosts, int port})> calls = <({List<String> hosts, int port})>[];

  @override
  Future<List<HostLatencyEntry>> probeHosts({
    required List<String> hosts,
    required ProxyCredentials credentials,
    String targetHost = 'cp.cloudflare.com',
    int port = 443,
    int timeoutMs = 3500,
    int concurrency = 6,
    String? excludeTunIp,
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  }) async {
    calls.add((hosts: List<String>.from(hosts), port: port));
    final out = <HostLatencyEntry>[];
    for (final host in hosts) {
      final rtt = reachable['$host:$port'];
      final entry = rtt != null
          ? HostLatencyEntry(
              host: host,
              port: port,
              state: HostLatencyState.reachable,
              rttMs: rtt,
              status: ProbeStatus.ok,
              measuredAt: DateTime.now(),
            )
          : HostLatencyEntry(
              host: host,
              port: port,
              state: HostLatencyState.unreachable,
              status: ProbeStatus.tcpError,
              measuredAt: DateTime.now(),
            );
      out.add(entry);
      onResult?.call(entry);
    }
    return out;
  }
}

Future<ProviderContainer> _container({
  required List<ServerNode> nodes,
  required _RecordingProber prober,
  FakeTunnelEngine? engine,
  Map<String, Object> prefs = const <String, Object>{},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  final store = InMemoryCredentialStore();
  await store.writeCachedSession(_ffSession);
  final jwt = _jwt();
  await store.writeProxyCredentials(
    ProxyCredentials.bearer(jwt),
    forSession: _ffSession.sessionAuthHash,
    provider: VpnProviderId.firefoxIpProtection,
  );
  final provider = _MixedPortProvider(
    session: _ffSession,
    nodes: nodes,
    credentials: ProxyCredentials.bearer(jwt),
  );
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      vpnProviderProvider.overrideWithValue(provider),
      credentialStoreProvider.overrideWithValue(store),
      tunnelEngineProvider.overrideWithValue(engine ?? FakeTunnelEngine()),
      latencyProberProvider.overrideWithValue(prober),
    ],
  );
  container.read(authProvider);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  await container.read(serversStateProvider.notifier).ensureLoaded();
  return container;
}

void main() {
  test('Autopilot probes each server on its own port and picks the fastest reachable', () async {
    final slow443 = _node(dcId: 1, cc: 'DE', host: 'only443.example.com', port: 443);
    final fast2499 = _node(dcId: 2, cc: 'NL', host: 'fast2499.example.com', port: 2499);
    final prober = _RecordingProber(<String, int>{
      'only443.example.com:443': 200,
      'fast2499.example.com:2499': 55,
    });
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 55, target: 'cp.cloudflare.com:443'),
    ]);
    final container = await _container(nodes: [slow443, fast2499], prober: prober, engine: engine);
    addTearDown(container.dispose);

    expect(await container.read(tunnelProvider.notifier).connectAutopilot(), isTrue);
    expect(prober.calls.any((c) => c.port == 443 && c.hosts.contains('only443.example.com')), isTrue);
    expect(prober.calls.any((c) => c.port == 2499 && c.hosts.contains('fast2499.example.com')), isTrue);
    expect(prober.calls.any((c) => c.port != 443 && c.hosts.contains('only443.example.com')), isFalse);
    expect(prober.calls.any((c) => c.port != 2499 && c.hosts.contains('fast2499.example.com')), isFalse);

    expect(container.read(tunnelProvider).activeHost, 'fast2499.example.com');
    expect(container.read(tunnelProvider).activePort, 2499);
    final config = jsonDecode(engine.startedConfigs.last) as Map<String, dynamic>;
    final http = (config['outbounds'] as List)
        .whereType<Map<String, dynamic>>()
        .firstWhere((o) => o['type'] == 'http');
    expect(http['server'], 'fast2499.example.com');
    expect(http['server_port'], 2499);
  });

  test('Latency sweep probes mixed ports in the same datacenter on their own ports', () async {
    final slow443 = _node(dcId: 1, cc: 'DE', host: 'dc443.example.com', port: 443);
    final fast2499 = _node(dcId: 1, cc: 'DE', host: 'dc2499.example.com', port: 2499);
    final prober = _RecordingProber(<String, int>{
      'dc443.example.com:443': 180,
      'dc2499.example.com:2499': 45,
    });
    final container = await _container(nodes: [slow443, fast2499], prober: prober);
    addTearDown(container.dispose);

    await container.read(latencyProvider.notifier).measureDatacenters([slow443, fast2499]);
    expect(prober.calls.any((c) => c.port == 443 && c.hosts.contains('dc443.example.com')), isTrue);
    expect(prober.calls.any((c) => c.port == 2499 && c.hosts.contains('dc2499.example.com')), isTrue);
    expect(prober.calls.any((c) => c.port != 443 && c.hosts.contains('dc443.example.com')), isFalse);
    expect(prober.calls.any((c) => c.port != 2499 && c.hosts.contains('dc2499.example.com')), isFalse);
    final byHost = container.read(latencyProvider).byHost;
    expect(byHost['dc443.example.com']?.port, 443);
    expect(byHost['dc2499.example.com']?.port, 2499);
    expect(byHost['dc2499.example.com']?.rttMs, 45);
  });

  test('Auto-switch finds a mixed-port replacement and reloads on that node port', () async {
    final active = _node(dcId: 1, cc: 'DE', host: 'active2499.example.com', port: 2499);
    final replacement = _node(dcId: 2, cc: 'FR', host: 'replacement443.example.com', port: 443);
    final prober = _RecordingProber(<String, int>{
      'active2499.example.com:2499': 50,
      'replacement443.example.com:443': 40,
    });
    const okProbe = ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 42, target: 'cp.cloudflare.com:443');
    const timeoutProbe = ProbeResult(ok: false, status: ProbeStatus.timeout, error: 'timeout');
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe, // initial connect
      timeoutProbe, // health primary
      timeoutProbe, // health confirmation
      timeoutProbe, // active path still failing during search
      okProbe, // replacement reload verification
    ]);
    final container = await _container(
      nodes: [active, replacement],
      prober: prober,
      engine: engine,
      prefs: const <String, Object>{
        'auto_switch_enabled_v1': true,
        'auto_switch_interval_sec_v1': 5,
      },
    );
    addTearDown(container.dispose);
    addTearDown(engine.stop);

    final tunnel = container.read(tunnelProvider.notifier);
    await tunnel.connect(active, siblings: <ServerNode>[active]);
    expect(container.read(tunnelProvider).state, TunnelState.connected);
    expect(container.read(tunnelProvider).activePort, 2499);

    await tunnel.controller.runHealthCheckForTest();

    expect(prober.calls.any((c) => c.port == 443 && c.hosts.contains('replacement443.example.com')), isTrue);
    expect(prober.calls.any((c) => c.port != 443 && c.hosts.contains('replacement443.example.com')), isFalse);
    expect(container.read(tunnelProvider).state, TunnelState.connected);
    expect(container.read(tunnelProvider).activeHost, 'replacement443.example.com');
    expect(container.read(tunnelProvider).activePort, 443);
    final config = jsonDecode(engine.reloadedConfigs.last) as Map<String, dynamic>;
    final http = (config['outbounds'] as List)
        .whereType<Map<String, dynamic>>()
        .firstWhere((o) => o['type'] == 'http');
    expect(http['server'], 'replacement443.example.com');
    expect(http['server_port'], 443);
  });
}
