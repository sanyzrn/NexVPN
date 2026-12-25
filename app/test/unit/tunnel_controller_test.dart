import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/connection_state.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/engine/tunnel_controller.dart';

import '../support/fakes.dart';

const okProbe = ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 42, target: 'cp.cloudflare.com:443');
const authProbe = ProbeResult(ok: false, status: ProbeStatus.proxyAuthRequired, error: 'authentication required');
const timeoutProbe = ProbeResult(ok: false, status: ProbeStatus.timeout, error: 'timeout');
const failedProbe = ProbeResult(ok: false, status: ProbeStatus.connectFailed, error: 'refused');

ServerNode makeNode({int dcId = 1, String host = 'a.example.com', bool locked = false}) => ServerNode(
      dcId: dcId,
      city: 'Frankfurt',
      nick: 'fra',
      countryCode: 'DE',
      countryName: 'Germany',
      hostname: host,
      weight: 5,
      health: 2,
      isPro: false,
      locked: locked,
    );

void main() {
  late InMemoryCredentialStore store;
  late FakeVpnProvider provider;

  setUp(() {
    store = InMemoryCredentialStore();
    provider = FakeVpnProvider();
  });

  TunnelController build(FakeTunnelEngine engine) => TunnelController(
        provider: provider,
        engine: engine,
        store: store,
      );

  test('connect succeeds only after a passing proxy probe', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    expect(controller.state, TunnelState.disconnected);

    await controller.connect(session: testSession, node: makeNode());

    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'a.example.com');
    expect(controller.probe?.rttMs, 42);
    expect(engine.startedConfigs.length, 1);
    expect(engine.startedConfigs.first, contains('a.example.com'));
    expect(engine.startedProbeConfigs.first, isNot(contains('"tun"')));
    expect(provider.credentialFetches, 1);
  });

  test('failed probe without siblings stops the core and surfaces an error', () async {
    final engine = FakeTunnelEngine(probeResults: const [failedProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.error);
    expect(controller.error?.code, AppErrorCode.probeFailed);
    expect(engine.stops, greaterThanOrEqualTo(1));
    expect(controller.activeHost, isNull);
  });

  test('same-DC siblings are pooled into a single urltest config without restarting tunnel', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    final first = makeNode(host: 'a.example.com');
    final sibling = makeNode(host: 'b.example.com');
    final otherDc = makeNode(dcId: 2, host: 'c.example.com');
    await controller.connect(session: testSession, node: first, siblings: <ServerNode>[first, sibling, otherDc]);
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'a.example.com');
    expect(engine.startedConfigs.length, 1);
    expect(engine.startedConfigs.single, contains('"urltest"'));
    expect(engine.startedConfigs.single, contains('a.example.com'));
    expect(engine.startedConfigs.single, contains('b.example.com'));
    expect(engine.startedConfigs.single, isNot(contains('c.example.com')));
  });

  test('elevation cancelled stops immediately without retrying', () async {
    final engine = FakeTunnelEngine(startError: const AppError(AppErrorCode.elevationCancelled));
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.error);
    expect(controller.error?.code, AppErrorCode.elevationCancelled);
    expect(engine.probeCalls, 0);
  });

  test('407 refreshes credentials once and re-probes', () async {
    await store.writeProxyCredentials(const ProxyCredentials(username: 'old', password: 'bad'));
    provider.credentials = const ProxyCredentials(username: 'good', password: 'fresh');
    final engine = FakeTunnelEngine(probeResults: const [authProbe, okProbe]);
    final controller = build(engine);

    await controller.connect(session: testSession, node: makeNode());

    expect(controller.state, TunnelState.connected);
    expect(provider.credentialFetches, 1);
    expect(engine.startedConfigs.length, 2);
    expect(engine.startedConfigs.first, contains('"password":"bad"'));
    expect(engine.startedConfigs.last, contains('"password":"fresh"'));
  });

  test('second 407 fails cleanly without endless retries', () async {
    final engine = FakeTunnelEngine(probeResults: const [authProbe, authProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.error);
    expect(controller.error?.code, AppErrorCode.proxyAuthRequired);
    expect(provider.credentialFetches, 2, reason: 'one initial fetch plus one refresh');
    expect(engine.startedConfigs.length, 2);
    expect(engine.stops, greaterThanOrEqualTo(1));
  });

  test('start failure reports the error immediately', () async {
    final engine = FakeTunnelEngine(startError: const AppError(AppErrorCode.adminRequired));
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.error);
    expect(controller.error?.code, AppErrorCode.adminRequired);
    expect(engine.probeCalls, 0);
  });

  test('disconnect moves through disconnecting to disconnected and stops core', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    await controller.disconnect();
    expect(controller.state, TunnelState.disconnected);
    expect(controller.activeHost, isNull);
    expect(controller.probe, isNull);
    expect(engine.stops, 1);
  });

  test('switching servers passes through the switching state', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe, okProbe]);
    final controller = build(engine);
    final states = <TunnelState>[];
    controller.onChanged = () => states.add(controller.state);

    await controller.connect(session: testSession, node: makeNode(host: 'a.example.com'));
    await controller.connect(session: testSession, node: makeNode(host: 'b.example.com'));

    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'b.example.com');
    expect(states, contains(TunnelState.connecting));
    expect(states, contains(TunnelState.connected));
    expect(states, contains(TunnelState.switching));
    expect(engine.startedConfigs.last, contains('b.example.com'));
  });

  test('manual probe timeout keeps a healthy connected tunnel active', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe, timeoutProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.connected);

    final result = await controller.probeNow();

    expect(result?.ok, isFalse);
    expect(result?.status, ProbeStatus.timeout);
    expect(controller.state, TunnelState.connected);
    expect(controller.error, isNull);
    expect(engine.stops, 0);
  });

  test('bounded fallback tries the next candidate DC when primary times out', () async {
    final engine = FakeTunnelEngine(probeResults: const [timeoutProbe, okProbe]);
    final controller = build(engine);
    final primary = makeNode(dcId: 1, host: 'ro.example.com');
    final backup = makeNode(dcId: 2, host: 'us.example.com');
    await controller.connect(
      session: testSession,
      node: primary,
      siblings: <ServerNode>[primary],
      fallbackCandidates: <({ServerNode node, List<ServerNode> siblings})>[
        (node: backup, siblings: <ServerNode>[backup]),
      ],
    );
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'us.example.com');
    expect(engine.startedConfigs.length, 2);
  });

  test('reset returns to a clean disconnected state', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    await controller.reset();
    expect(controller.state, TunnelState.disconnected);
    expect(controller.node, isNull);
    expect(controller.activeHost, isNull);
  });

  test('unexpected core termination transitions connected state to error', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.connected);

    engine.emitEvent(const EngineEvent(kind: 'status', state: 'stopped', message: 'unexpected_exit'));
    await Future<void>.delayed(Duration.zero);

    expect(controller.state, TunnelState.error);
    expect(controller.error?.code, AppErrorCode.coreExited);
    expect(controller.activeHost, isNull);
    controller.dispose();
  });

  test('tun_selected event updates active TUN address in snapshot', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode());
    engine.emitEvent(const EngineEvent(
      kind: 'status',
      state: 'tun_selected',
      tunAddress: '172.27.10.1/30',
      replaced: true,
    ));
    await Future<void>.delayed(Duration.zero);
    expect(controller.tunAddress, '172.27.10.1/30');
    expect(controller.snapshot.tunAddress, '172.27.10.1/30');
    controller.dispose();
  });

  test('ProbeResult.fromJson parses phase timings and warm RTT', () {
    final parsed = ProbeResult.fromJson(<String, dynamic>{
      'ok': true,
      'status': 'ok',
      'rtt_ms': 95,
      'total_ms': 4800,
      'establish_ms': 4100,
      'dns_ms': 980,
      'tcp_ms': 140,
      'proxy_tls_ms': 1200,
      'proxy_auth_ms': 1780,
      'target_tls_ms': 420,
      'http_ms': 280,
      'warm_rtt_ms': 95,
      'rtt_is_warm': true,
      'http_status': 204,
      'target': 'cp.cloudflare.com:443',
    });
    expect(parsed.ok, isTrue);
    expect(parsed.rttMs, 95);
    expect(parsed.rttIsWarm, isTrue);
    expect(parsed.dnsMs, 980);
    expect(parsed.tcpMs, 140);
    expect(parsed.proxyTlsMs, 1200);
    expect(parsed.proxyAuthMs, 1780);
    expect(parsed.targetTlsMs, 420);
    expect(parsed.httpMs, 280);
    expect(parsed.establishMs, 4100);
    expect(parsed.totalMs, 4800);
  });
}
