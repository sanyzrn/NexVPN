import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/config/singbox_config_builder.dart';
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

class _GateEngine extends FakeTunnelEngine {
  bool committed = false;
  final accepted = Completer<void>();
  final ack = Completer<void>();
  final submitted = Completer<void>();
  final verified = Completer<ProbeResult>();
  @override
  Future<ProbeResult> reload(String configJson, {required bool Function() shouldCommit, String? probeConfigJson}) {
    submitted.complete();
    return verified.future.then((result) async {
      if (!result.ok) return result;
      if (!shouldCommit()) return failedProbe;
      committed = true;
      accepted.complete();
      await ack.future;
      return result;
    });
  }
}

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

  test('bounded fallback tries the next candidate DC when primary times out on both ports', () async {
    final engine = FakeTunnelEngine(probeResults: const [timeoutProbe, timeoutProbe, okProbe]);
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
    expect(engine.startedConfigs.length, 3);
    expect(engine.startedConfigs[0], contains('"server_port":443'));
    expect(engine.startedConfigs[1], contains('"server_port":9443'));
    expect(engine.startedConfigs[2], contains('us.example.com'));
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

  test('differentiates DNS, TCP, TLS, auth, and traffic errors', () async {
    final cases = <(ProbeStatus, AppErrorCode)>[
      (ProbeStatus.dnsError, AppErrorCode.dnsError),
      (ProbeStatus.tcpError, AppErrorCode.tcpError),
      (ProbeStatus.tlsError, AppErrorCode.tlsError),
      (ProbeStatus.proxyAuthRequired, AppErrorCode.proxyAuthRequired),
      (ProbeStatus.trafficError, AppErrorCode.trafficError),
      (ProbeStatus.timeout, AppErrorCode.probeTimeout),
    ];
    for (final (status, expected) in cases) {
      final engine = FakeTunnelEngine(
        probeResults: <ProbeResult>[ProbeResult(ok: false, status: status, error: status.name)],
      );
      final controller = TunnelController(
        provider: provider,
        engine: engine,
        store: store,
        initialPortMode: ProxyPortMode.port443,
      );
      await controller.connect(session: testSession, node: makeNode());
      expect(controller.state, TunnelState.error, reason: status.name);
      expect(controller.error?.code, expected, reason: status.name);
      controller.dispose();
    }
  });

  test('auto port mode falls back from 443 to 9443 on tcpError, never on dnsError or 407', () async {
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: false, status: ProbeStatus.tcpError, error: 'refused'),
      okProbe,
    ]);
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialPortMode: ProxyPortMode.auto,
    );
    await controller.connect(session: testSession, node: makeNode());
    expect(controller.state, TunnelState.connected);
    expect(controller.activePort, 9443);
    expect(engine.startedConfigs.first, contains('"server_port":443'));
    expect(engine.startedConfigs.last, contains('"server_port":9443'));
    controller.dispose();

    // DNS error must not wastefully retry port 9443.
    final dnsEngine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: false, status: ProbeStatus.dnsError, error: 'no such host'),
    ]);
    final dnsController = TunnelController(
      provider: provider,
      engine: dnsEngine,
      store: store,
      initialPortMode: ProxyPortMode.auto,
    );
    await dnsController.connect(session: testSession, node: makeNode());
    expect(dnsController.error?.code, AppErrorCode.dnsError);
    expect(dnsEngine.startedConfigs.length, 1);
    dnsController.dispose();

    // Manual 443 mode must strictly stay on 443.
    final manualEngine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: false, status: ProbeStatus.tcpError, error: 'refused'),
    ]);
    final manualController = TunnelController(
      provider: provider,
      engine: manualEngine,
      store: store,
      initialPortMode: ProxyPortMode.port443,
    );
    await manualController.connect(session: testSession, node: makeNode());
    expect(manualController.error?.code, AppErrorCode.tcpError);
    expect(manualEngine.startedConfigs.length, 1);
    expect(manualEngine.startedConfigs.single, contains('"server_port":443'));
    manualController.dispose();
  });

  for (final action in ['disable', 'disconnect', 'cancel', 'reject', 'disableAfterCommit', 'disconnectAfterCommit']) {
    test('verified reload transaction handles $action during verification', () async {
      final engine = _GateEngine()
        ..probeResults = const [okProbe, timeoutProbe, timeoutProbe, timeoutProbe];
      final controller = TunnelController(
        provider: provider, engine: engine, store: store,
        initialAutoSwitchEnabled: true, confirmDelay: Duration.zero,
        findReplacementCandidates: ({required session, required excludeDcId,
            required cooldowns, required ports, required excludeTunIp}) async =>
          [(node: makeNode(dcId: 2, host: 'new.example.com'), siblings: <ServerNode>[])],
      );
      addTearDown(controller.dispose);
      await controller.connect(session: testSession, node: makeNode());
      final checking = controller.runHealthCheckForTest();
      await engine.submitted.future;
      expect(controller.snapshot.node?.dcId, 1);
      if (action == 'disable') controller.updateAutoSwitch(enabled: false, intervalSeconds: 30);
      if (action == 'disconnect') await controller.disconnect();
      if (action == 'cancel') await controller.cancel();
      engine.verified.complete(action == 'reject' ? timeoutProbe : okProbe);
      if (action.endsWith('AfterCommit')) {
        await engine.accepted.future;
        expect(controller.snapshot.requiresDisconnect, isTrue);
        if (action == 'disableAfterCommit') controller.updateAutoSwitch(enabled: false, intervalSeconds: 30);
        if (action == 'disconnectAfterCommit') await controller.disconnect();
      }
      engine.ack.complete();
      await checking;
      expect(engine.committed, action.endsWith('AfterCommit'));
      if (action.startsWith('disconnect')) {
        expect(controller.state, TunnelState.disconnected);
        expect(engine.startedConfigs, hasLength(1));
      } else {
        expect(controller.state, TunnelState.connected);
        expect(controller.node?.dcId, action == 'disableAfterCommit' ? 2 : 1);
        expect(engine.stops, 0);
      }
    });
  }

  test('two timeouts followed by recovery keep the current tunnel even without candidates', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe, timeoutProbe, timeoutProbe, okProbe]);
    final controller = TunnelController(
      provider: provider, engine: engine, store: store,
      initialAutoSwitchEnabled: true, confirmDelay: Duration.zero,
      findReplacementCandidates: ({required session, required excludeDcId,
          required cooldowns, required ports, required excludeTunIp}) async => [],
    );
    addTearDown(controller.dispose);
    await controller.connect(session: testSession, node: makeNode());
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.connected);
    expect(controller.probe?.ok, isTrue);
    expect(engine.stops, 0);
    expect(engine.reloadedConfigs, isEmpty);
  });

  test('switchServer uses in-place reload when already connected', () async {
    final engine = FakeTunnelEngine(probeResults: const [okProbe, okProbe]);
    final controller = build(engine);
    await controller.connect(session: testSession, node: makeNode(host: 'a.example.com'));
    expect(engine.reloadedConfigs, isEmpty);

    await controller.switchServer(session: testSession, node: makeNode(dcId: 2, host: 'b.example.com'));
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'b.example.com');
    expect(engine.reloadedConfigs.length, 1);
    expect(engine.reloadedConfigs.single, contains('b.example.com'));
    controller.dispose();
  });

  test('auto-switch ignores single blip, switches on confirmed traffic loss, and respects manual disconnect', () async {
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe, // initial connect probe
      timeoutProbe, // first health check blip
      okProbe, // secondary confirmation succeeds -> NO switch!
      timeoutProbe, // next health check fails
      timeoutProbe, // confirmation also fails -> REAL traffic loss!
      timeoutProbe, // active path still fails after search
      okProbe, // switched replacement probe passes
    ]);
    final backup = makeNode(dcId: 2, host: 'backup.example.com');
    int finderCalls = 0;
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: Duration.zero,
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) async {
        finderCalls++;
        expect(excludeDcId, 1);
        return <ServerCandidate>[(node: backup, siblings: <ServerNode>[backup])];
      },
    );
    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'primary.example.com'));
    expect(controller.state, TunnelState.connected);

    // First check: blip confirmed healthy on secondary target -> no switch.
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'primary.example.com');
    expect(finderCalls, 0);

    // Second check: both targets fail -> confirmed loss -> switches via reload.
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'backup.example.com');
    expect(controller.snapshot.lastSwitchReason, 'traffic_lost');
    expect(controller.snapshot.lastSwitchFromDcId, 1);
    expect(finderCalls, 1);
    expect(engine.reloadedConfigs.length, 1);

    // Manual disconnect stops everything and subsequent health check is a no-op.
    await controller.disconnect();
    expect(controller.state, TunnelState.disconnected);
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.disconnected);
    expect(finderCalls, 1);
    controller.dispose();
  });

  test('auto-switch circuit breaker pauses after 3 switches without looping', () async {
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe,
      timeoutProbe,
      timeoutProbe,
      timeoutProbe,
      okProbe,
      timeoutProbe,
      timeoutProbe,
      timeoutProbe,
      okProbe,
      timeoutProbe,
      timeoutProbe,
      timeoutProbe,
      okProbe,
      timeoutProbe,
      timeoutProbe,
    ]);
    var nextDc = 2;
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: Duration.zero,
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) async {
        final dc = nextDc++;
        final replacement = makeNode(dcId: dc, host: 'dc$dc.example.com');
        return <ServerCandidate>[(node: replacement, siblings: <ServerNode>[replacement])];
      },
    );
    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'dc1.example.com'));
    await controller.runHealthCheckForTest();
    await controller.runHealthCheckForTest();
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc4.example.com');

    // The fourth failure pauses changes and leaves protected routes installed.
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.connected);
    expect(engine.stops, 0);
    expect(engine.reloadedConfigs, hasLength(3));
    controller.dispose();
  });

  test('cancel aborts an in-flight connect cleanly without reconnecting', () async {
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[okProbe]);
    final slowStore = InMemoryCredentialStore();
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: slowStore,
      initialAutoSwitchEnabled: true,
    );
    final future = controller.connect(session: testSession, node: makeNode());
    expect(controller.snapshot.canCancel, isTrue);
    await controller.cancel();
    await future;
    expect(controller.state, TunnelState.disconnected);
    expect(controller.activeHost, isNull);
    expect(controller.snapshot.isCancelling, isFalse);
    await controller.runHealthCheckForTest();
    expect(controller.state, TunnelState.disconnected);
    controller.dispose();
  });

  test('network lost and restored during Auto-switch resumes cleanly instead of sticking in reconnecting', () async {
    final finderStarted = Completer<void>();
    final finderGate = Completer<List<ServerCandidate>>();
    var finderCalls = 0;

    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe, // initial connect
      timeoutProbe, // first health check
      timeoutProbe, // secondary confirmation
      okProbe, // original connection recovered
    ]);
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: Duration.zero,
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) async {
        finderCalls++;
        if (finderCalls == 1) {
          finderStarted.complete();
          return finderGate.future;
        }
        return <ServerCandidate>[
          (node: makeNode(dcId: 2, host: 'dc2.example.com'), siblings: const <ServerNode>[]),
        ];
      },
    );

    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'dc1.example.com'));
    final hcFuture = controller.runHealthCheckForTest();
    await finderStarted.future;
    expect(controller.state, TunnelState.reconnecting);

    // Drop network while replacement lookup is in flight.
    engine.emitEvent(const EngineEvent(kind: 'network_changed', message: 'lost'));
    finderGate.complete(const <ServerCandidate>[]);
    await hcFuture;
    expect(controller.state, TunnelState.reconnecting);

    // Network comes back -> Auto-switch resumes automatically and reconnects.
    engine.emitEvent(const EngineEvent(kind: 'network_changed', message: 'available'));
    for (var i = 0; i < 20 && controller.state != TunnelState.connected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(finderCalls, 1);
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc1.example.com');
    controller.dispose();
  });

  test('network lost, Auto-switch turned off, then network restored exits reconnecting cleanly', () async {
    final finderStarted = Completer<void>();
    final finderGate = Completer<List<ServerCandidate>>();

    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe,
      timeoutProbe,
      timeoutProbe,
    ]);
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: Duration.zero,
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) {
        finderStarted.complete();
        return finderGate.future;
      },
    );

    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'dc1.example.com'));
    final hcFuture = controller.runHealthCheckForTest();
    await finderStarted.future;
    expect(controller.state, TunnelState.reconnecting);

    engine.emitEvent(const EngineEvent(kind: 'network_changed', message: 'lost'));
    await Future<void>.delayed(Duration.zero);
    controller.updateAutoSwitch(enabled: false, intervalSeconds: 15);
    finderGate.complete(const <ServerCandidate>[]);
    await hcFuture;

    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc1.example.com');
    expect(controller.node?.dcId, 1);

    // Restoring network afterwards keeps the tunnel connected (no stuck reconnecting).
    engine.emitEvent(const EngineEvent(kind: 'network_changed', message: 'available'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc1.example.com');
    controller.dispose();
  });

  test('turning Auto-switch off mid-health-check aborts pending switch', () async {
    var finderCalls = 0;
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe,
      timeoutProbe,
      timeoutProbe,
    ]);
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: const Duration(milliseconds: 60),
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) async {
        finderCalls++;
        return <ServerCandidate>[
          (node: makeNode(dcId: 2, host: 'dc2.example.com'), siblings: const <ServerNode>[]),
        ];
      },
    );

    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'dc1.example.com'));
    final hcFuture = controller.runHealthCheckForTest();
    // Wait until the first probe failed and confirmation delay is in progress.
    await Future<void>.delayed(const Duration(milliseconds: 15));
    controller.updateAutoSwitch(enabled: false, intervalSeconds: 15);
    await hcFuture;

    expect(finderCalls, 0);
    expect(engine.reloadedConfigs, isEmpty);
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc1.example.com');
    controller.dispose();
  });

  test('turning Auto-switch off while finding replacements aborts immediately and keeps original node', () async {
    final finderStarted = Completer<void>();
    final finderGate = Completer<List<ServerCandidate>>();
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      okProbe,
      timeoutProbe,
      timeoutProbe,
    ]);
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      initialAutoSwitchEnabled: true,
      initialAutoSwitchIntervalSeconds: 5,
      confirmDelay: Duration.zero,
      autoSwitchCooldownOverride: Duration.zero,
      findReplacementCandidates: ({
        required session,
        required excludeDcId,
        required cooldowns,
        required ports,
        required excludeTunIp,
      }) {
        finderStarted.complete();
        return finderGate.future;
      },
    );

    await controller.connect(session: testSession, node: makeNode(dcId: 1, host: 'dc1.example.com'));
    final hcFuture = controller.runHealthCheckForTest();
    await finderStarted.future;
    expect(controller.state, TunnelState.reconnecting);

    controller.updateAutoSwitch(enabled: false, intervalSeconds: 15);
    expect(controller.state, TunnelState.connected);
    expect(controller.node?.dcId, 1);

    // Late finder result MUST NOT trigger a switch.
    finderGate.complete(<ServerCandidate>[
      (node: makeNode(dcId: 2, host: 'dc2.example.com'), siblings: const <ServerNode>[]),
    ]);
    await hcFuture;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(engine.reloadedConfigs, isEmpty);
    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'dc1.example.com');
    expect(controller.node?.dcId, 1);
    controller.dispose();
  });
}
