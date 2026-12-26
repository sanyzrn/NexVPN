import 'package:nexvpn/core/config/singbox_config_builder.dart';
import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/connection_state.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/engine/latency_service.dart';
import 'package:nexvpn/engine/tunnel_controller.dart';
import 'package:nexvpn/state/auth_controller.dart';
import 'package:nexvpn/state/providers.dart';
import 'package:nexvpn/state/server_cache.dart';
import 'package:nexvpn/state/settings_controller.dart';
import 'package:nexvpn/state/tunnel_provider.dart';
import 'package:nexvpn/providers/windscribe/windscribe_api_client.dart';
import 'package:nexvpn/providers/windscribe/windscribe_provider.dart';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

ServerNode node({
  int dcId = 1,
  String host = 'de1.example.com',
  bool isPro = false,
  bool locked = false,
}) =>
    ServerNode(
      dcId: dcId,
      city: 'Frankfurt',
      nick: 'fra',
      countryCode: 'DE',
      countryName: 'Germany',
      hostname: host,
      weight: 5,
      health: 2,
      isPro: isPro,
      locked: locked,
    );

class _ConfigurableProvider extends FakeVpnProvider {
  _ConfigurableProvider({
    super.session,
    super.nodes,
  });

  AppError? restoreError;
  AppError? refreshError;
  AppError? serversError;
  AppError? credentialsError;
  bool returnEmptyServers = false;

  @override
  Future<AuthSession?> restoreSession() async {
    if (restoreError != null) throw restoreError!;
    return session;
  }

  @override
  Future<AuthSession> refreshSession(AuthSession session) async {
    if (refreshError != null) throw refreshError!;
    return this.session;
  }

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async {
    if (serversError != null) throw serversError!;
    if (returnEmptyServers) return const <ServerNode>[];
    return nodes;
  }

  @override
  Future<ProxyCredentials> fetchProxyCredentials(AuthSession session) async {
    credentialFetches++;
    if (credentialsError != null) throw credentialsError!;
    return credentials;
  }
}

class _CountingLatencyProber implements HostLatencyProber {
  _CountingLatencyProber(this.responder);
  final HostLatencyEntry Function(String host) responder;
  final List<List<String>> calls = <List<String>>[];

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
    calls.add(List<String>.from(hosts));
    final out = <HostLatencyEntry>[];
    for (final h in hosts) {
      final e = responder(h);
      out.add(e);
      onResult?.call(e);
    }
    return out;
  }
}

Future<ProviderContainer> makeContainer({
  required SharedPreferences prefs,
  required VpnProvider provider,
  required CredentialStore store,
  FakeTunnelEngine? engine,
  HostLatencyProber? latencyProber,
}) async {
  return ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      vpnProviderProvider.overrideWithValue(provider),
      credentialStoreProvider.overrideWithValue(store),
      tunnelEngineProvider.overrideWithValue(engine ?? FakeTunnelEngine()),
      if (latencyProber != null) latencyProberProvider.overrideWithValue(latencyProber),
    ],
  );
}

class _SlowCatalog extends FakeVpnProvider {
  final requests = <Completer<List<ServerNode>>>[];
  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) {
    final request = Completer<List<ServerNode>>();
    requests.add(request);
    return request.future;
  }
}

class _DelayedLogin extends FakeVpnProvider {
  final login = Completer<LoginResult>();
  @override
  Future<LoginResult> startLogin({required String username, required String password, String? twoFactorCode}) =>
      login.future;
}

void main() {
  test('a cancelled login cannot restore credentials after its result arrives', () async {
    SharedPreferences.setMockInitialValues({});
    final store = InMemoryCredentialStore();
    final api = _DelayedLogin();
    final container = await makeContainer(
      prefs: await SharedPreferences.getInstance(), provider: api, store: store,
    );
    addTearDown(container.dispose);
    final auth = container.read(authProvider.notifier);
    final pending = auth.signIn('test', 'test');
    auth.cancelChallenge();
    api.login.complete(const LoginResult(outcome: LoginOutcome.authenticated, session: testSession));
    await pending;
    expect(container.read(authProvider).session, isNull);
    expect(await store.readSessionAuthHash(), isNull);
  });

  test('late Windscribe account and proxy responses cannot overwrite a new account', () async {
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    await store.writeProxyCredentials(testCredentials);
    final gate = Completer<void>();
    final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = FakeAdapter((req) async {
      await gate.future;
      return req.uri.path.endsWith('/Session')
          ? jsonResponse({'data': {...testSession.toJson(), 'is_premium': 0}})
          : jsonResponse({'data':{'username':'dQ==', 'password':'cA=='}});
    }));
    final api = WindscribeProvider(client: client, store: store);
    final account = api.refreshSession(testSession);
    final creds = api.fetchProxyCredentials(testSession);
    await store.writeCachedSession(AuthSession.fromJson({...testSession.toJson(), 'session_auth_hash':'new'})!);
    gate.complete();
    await account;
    await creds;
    expect((await store.readCachedSession())?.sessionAuthHash, 'new');
    expect(await store.readProxyCredentials(), isNull);
  });

  test('a malformed Session success cannot replace cached account metadata', () async {
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = FakeAdapter((_) async =>
      jsonResponse({'data': <String, dynamic>{}})));
    final api = WindscribeProvider(client: client, store: store);
    await expectLater(api.restoreSession(), throwsA(isA<AppError>()
        .having((e) => e.code, 'code', AppErrorCode.serverUnavailable)));
    expect((await store.readCachedSession())?.username, testSession.username);
  });

  test('all probes timing out still allow one permitted Autopilot DC', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    await store.writeProxyCredentials(testCredentials);
    final engine = FakeTunnelEngine();
    final api = FakeVpnProvider(nodes: [node(), node(dcId: 2, locked: true, host: 'locked.example.com')]);
    final prober = _CountingLatencyProber((host) => HostLatencyEntry(host: host,
        port: 443, state: HostLatencyState.unreachable, status: ProbeStatus.timeout,
        measuredAt: DateTime.now()));
    final container = await makeContainer(prefs: prefs, provider: api, store: store,
        engine: engine, latencyProber: prober);
    addTearDown(container.dispose);
    container.read(authProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await container.read(tunnelProvider.notifier).connectAutopilot(), isTrue);
    expect(engine.startedConfigs.single, isNot(contains('locked.example.com')));
    expect(engine.probeCalls, 1);
  });

  test('cold restore rebuild joins slow catalog and ignores late prior account', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    final api = _SlowCatalog();
    final container = await makeContainer(prefs: prefs, provider: api, store: store);
    addTearDown(container.dispose);
    container.listen(serversStateProvider, (_, _) {}, fireImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(serversStateProvider).isLoading, isTrue);
    final old = container.read(serversStateProvider.notifier).ensureLoaded();
    await container.pump();
    expect(api.requests, hasLength(1));
    api.session = AuthSession.fromJson({...testSession.toJson(),
      'username': 'second', 'session_auth_hash': 'second-hash'})!;
    await container.read(authProvider.notifier).signIn('second', 'password');
    await container.pump();
    expect(container.read(authProvider).session?.username, "second");
    expect(container.read(serversStateProvider).isLoading, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(api.requests, hasLength(2));
    api.requests.last.complete([node(host: 'new.example.com')]);
    await container.pump();
    api.requests.first.complete([node(host: 'old.example.com')]);
    expect(await old, isEmpty);
    expect(container.read(serversStateProvider).nodes.single.hostname, 'new.example.com');
    expect(ServerCatalogCache(prefs).readServers(testSession), isNull);
  });

  test('watch before restore without cache recovers after temporary API failure', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    final api = _ConfigurableProvider(nodes: [node()])
      ..serversError = const AppError(AppErrorCode.timeout);
    final container = await makeContainer(prefs: prefs, provider: api, store: store);
    addTearDown(container.dispose);
    container.listen(serversStateProvider, (_, _) {}, fireImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(serversStateProvider).error?.code, AppErrorCode.timeout);
    api.serversError = null;
    await container.read(serversStateProvider.notifier).refreshIfStale();
    expect(container.read(serversStateProvider).nodes, hasLength(1));
  });

  test('offline startup keeps valid cached session, proxy creds, and cached servers', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    await store.writeProxyCredentials(testCredentials);
    final cache = ServerCatalogCache(prefs);
    await cache.writeServers(testSession, <ServerNode>[node(host: 'de1.example.com')]);

    final provider = _ConfigurableProvider(
      session: testSession,
      nodes: <ServerNode>[node(host: 'de2.example.com')],
    )..restoreError = const AppError(AppErrorCode.network);

    final container = await makeContainer(prefs: prefs, provider: provider, store: store);
    addTearDown(container.dispose);

    // Trigger auth restore and wait for microtasks.
    container.read(authProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final auth = container.read(authProvider);
    expect(auth.session, isNotNull);
    expect(auth.session?.username, testSession.username);
    expect(auth.sessionStale, isTrue);
    expect(auth.restoreFailed, isTrue);
    expect(await store.readSessionAuthHash(), testSession.sessionAuthHash);
    expect(await store.readProxyCredentials(), isNotNull);

    // Server cache remains intact and usable while offline.
    final servers = container.read(serversStateProvider);
    expect(servers.nodes.map((n) => n.hostname).toList(), <String>['de1.example.com']);

    // Simulate connectivity returning: automatic/manual recovery refreshes both.
    provider.restoreError = null;
    provider.refreshError = null;
    await container.read(authProvider.notifier).refreshIfStale(force: true);
    await container.read(serversStateProvider.notifier).refresh();

    final recoveredAuth = container.read(authProvider);
    expect(recoveredAuth.sessionStale, isFalse);
    expect(recoveredAuth.restoreFailed, isFalse);
    expect(
      container.read(serversStateProvider).nodes.map((n) => n.hostname).toList(),
      <String>['de2.example.com'],
    );
  });

  test('failed manual server refresh and empty API response preserve last-known-good cache', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    final cache = ServerCatalogCache(prefs);
    await cache.writeServers(testSession, <ServerNode>[node(host: 'saved.example.com')]);

    final provider = _ConfigurableProvider(
      session: testSession,
      nodes: <ServerNode>[node(host: 'new.example.com')],
    );
    final container = await makeContainer(prefs: prefs, provider: provider, store: store);
    addTearDown(container.dispose);

    container.read(authProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(serversStateProvider).nodes.single.hostname, 'saved.example.com');

    // TLS error on refresh must NOT clear cached servers.
    provider.serversError = const AppError(AppErrorCode.tlsError);
    await container.read(serversStateProvider.notifier).refresh();
    var state = container.read(serversStateProvider);
    expect(state.nodes.single.hostname, 'saved.example.com');
    expect(state.isStale, isTrue);
    expect(state.error?.code, AppErrorCode.tlsError);
    expect(cache.readServers(testSession, allowStale: true)?.single.hostname, 'saved.example.com');

    // Timeout on refresh must NOT clear cached servers.
    provider.serversError = const AppError(AppErrorCode.timeout);
    await container.read(serversStateProvider.notifier).refresh();
    state = container.read(serversStateProvider);
    expect(state.nodes.single.hostname, 'saved.example.com');
    expect(state.error?.code, AppErrorCode.timeout);

    // Empty server list response must NOT wipe cached servers.
    provider.serversError = null;
    provider.returnEmptyServers = true;
    await container.read(serversStateProvider.notifier).refresh();
    state = container.read(serversStateProvider);
    expect(state.nodes.single.hostname, 'saved.example.com');
    expect(state.isStale, isTrue);
  });

  test('server cache is strictly account-specific and enforces entitlements on read', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final cache = ServerCatalogCache(prefs);

    const freeA = testSession;
    const freeB = AuthSession(
      username: 'other_user',
      sessionAuthHash: 'hash-b',
      isPremium: false,
      status: 1,
      trafficUsed: 0,
      trafficMax: 1000,
      locHash: 'ab12',
      alc: <String>['us'],
    );
    await cache.writeServers(freeA, <ServerNode>[
      node(host: 'pro.example.com', isPro: true, locked: false),
      node(host: 'free.example.com', isPro: false, locked: false),
    ]);

    // Account B must not receive Account A's cached list even with identical tier/locHash/alc.
    expect(cache.readServers(freeB, allowStale: true), isNull);

    // Free account A must see Pro node enforced as locked even if stored JSON had locked=false.
    final readA = cache.readServers(freeA, allowStale: true)!;
    expect(readA.firstWhere((n) => n.hostname == 'pro.example.com').locked, isTrue);
    expect(readA.firstWhere((n) => n.hostname == 'free.example.com').locked, isFalse);
  });

  test('genuine session expiration and revocation clear session and account cache', () async {
    for (final fatalCode in <AppErrorCode>[AppErrorCode.sessionExpired, AppErrorCode.sessionInvalid]) {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final store = InMemoryCredentialStore();
      await store.writeCachedSession(testSession);
      await store.writeProxyCredentials(testCredentials);
      final cache = ServerCatalogCache(prefs);
      await cache.writeServers(testSession, <ServerNode>[node(host: 'saved.example.com')]);

      final provider = _ConfigurableProvider(session: testSession)..restoreError = AppError(fatalCode);
      final container = await makeContainer(prefs: prefs, provider: provider, store: store);
      addTearDown(container.dispose);

      container.read(authProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(container.read(authProvider).session, isNull);
      expect(container.read(authProvider).error?.code, fatalCode);
      expect(await store.readSessionAuthHash(), isNull);
      expect(await store.readCachedSession(), isNull);
      expect(await store.readProxyCredentials(), isNull);
      expect(cache.readServers(testSession, allowStale: true), isNull);
    }
  });

  test('explicit sign-out stops tunnel and clears credentials and server cache', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    await store.writeCachedSession(testSession);
    await store.writeProxyCredentials(testCredentials);
    final cache = ServerCatalogCache(prefs);
    await cache.writeServers(testSession, <ServerNode>[node(host: 'saved.example.com')]);

    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 30, target: 'cp.cloudflare.com:443'),
    ]);
    final provider = _ConfigurableProvider(session: testSession);
    final container = await makeContainer(prefs: prefs, provider: provider, store: store, engine: engine);
    addTearDown(container.dispose);

    container.read(authProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await container.read(tunnelProvider.notifier).connect(node(host: 'saved.example.com'));
    expect(container.read(tunnelProvider).state, TunnelState.connected);

    await container.read(authProvider.notifier).signOut();
    expect(container.read(authProvider).session, isNull);
    expect(container.read(tunnelProvider).state, TunnelState.disconnected);
    expect(await store.readSessionAuthHash(), isNull);
    expect(await store.readProxyCredentials(), isNull);
    expect(cache.readServers(testSession, allowStale: true), isNull);
    expect(provider.logouts, 1);
  });

  test('network_changed event preserves connected tunnel and 407 fatal refresh notifies auth', () async {
    final store = InMemoryCredentialStore();
    await store.writeProxyCredentials(testCredentials);
    final provider = _ConfigurableProvider(session: testSession);
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 40, target: 'cp.cloudflare.com:443'),
    ]);
    String? networkReason;
    AppError? fatal;
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      extraRemoteDomains: () => const <String>['api.ws-dynamic.org'],
      onNetworkChanged: (r) => networkReason = r,
      onSessionFatal: (e) => fatal = e,
    );
    addTearDown(controller.dispose);

    await controller.connect(session: testSession, node: node(host: 'a.example.com'));
    expect(controller.state, TunnelState.connected);
    expect(engine.startedConfigs.single, contains('api.ws-dynamic.org'));

    engine.emitEvent(const EngineEvent(kind: 'network_changed', message: 'switched'));
    await Future<void>.delayed(Duration.zero);
    expect(networkReason, 'switched');
    expect(controller.state, TunnelState.connected);

    // Simulate credential renewal encountering revoked session (701).
    provider.credentialsError = const AppError(AppErrorCode.sessionInvalid);
    engine.probeResults = const <ProbeResult>[
      ProbeResult(ok: false, status: ProbeStatus.proxyAuthRequired, error: '407'),
    ];
    await controller.connect(session: testSession, node: node(host: 'b.example.com'));
    expect(fatal?.code, AppErrorCode.sessionInvalid);
    expect(controller.state, TunnelState.error);
  });

  test('controller probes only unfresh hosts inside top-6 pool and skips dead DC for fallback', () async {
    final now = DateTime.now();
    final store = InMemoryCredentialStore();
    await store.writeProxyCredentials(testCredentials);
    final provider = _ConfigurableProvider(session: testSession);
    final engine = FakeTunnelEngine(probeResults: const <ProbeResult>[
      ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 55, target: 'cp.cloudflare.com:443'),
    ]);
    final prober = _CountingLatencyProber((host) {
      if (host.startsWith('dead-')) {
        return HostLatencyEntry(host: host, state: HostLatencyState.unreachable, measuredAt: now);
      }
      return HostLatencyEntry(host: host, state: HostLatencyState.reachable, rttMs: 55, measuredAt: now);
    });
    final cachedLatency = <String, HostLatencyEntry>{
      for (var i = 1; i <= 6; i++)
        'dead-$i.example.com': HostLatencyEntry(
          host: 'dead-$i.example.com',
          port: 443,
          state: HostLatencyState.unreachable,
          measuredAt: now,
        ),
    };
    final controller = TunnelController(
      provider: provider,
      initialPortMode: ProxyPortMode.port443,
      engine: engine,
      store: store,
      latencyProber: prober,
      latencySnapshot: () => cachedLatency,
    );
    addTearDown(controller.dispose);

    final primaryPool = <ServerNode>[
      for (var i = 1; i <= 8; i++) node(dcId: 1, host: 'dead-$i.example.com'),
    ];
    final fallback = node(dcId: 2, host: 'ok.example.com');
    await controller.connect(
      session: testSession,
      node: primaryPool.first,
      siblings: primaryPool,
      fallbackCandidates: <({ServerNode node, List<ServerNode> siblings})>[
        (node: fallback, siblings: <ServerNode>[fallback]),
      ],
    );

    expect(controller.state, TunnelState.connected);
    expect(controller.activeHost, 'ok.example.com');
    // Dead pool (top 6 already fresh+unreachable) was skipped without probing or starting TUN.
    expect(engine.startedConfigs.length, 1);
    expect(engine.startedConfigs.single, contains('ok.example.com'));
    expect(prober.calls.single, <String>['ok.example.com']);
  });

  test('WindscribeProvider clears consumed secure_token on 1340 and acquires a fresh token on 2FA submit (fixes 708)', () async {
    var tokenSeq = 0;
    final issuedTokens = <String>[];
    final sessionTokens = <String?>[];
    final session2fa = <String?>[];

    final adapter = FakeAdapter((options) async {
      if (options.uri.path.endsWith('AuthToken/login')) {
        final tok = 'tok-${++tokenSeq}';
        issuedTokens.add(tok);
        return jsonResponse(<String, dynamic>{'data': <String, dynamic>{'token': tok}});
      }
      if (options.uri.path.endsWith('/Session') && options.method == 'POST') {
        final raw = options.data is Map ? options.data as Map : const <String, dynamic>{};
        final tok = raw['secure_token']?.toString();
        final code = raw['2fa_code']?.toString();
        sessionTokens.add(tok);
        session2fa.add(code);
        if (code == null) {
          return jsonResponse(<String, dynamic>{'errorCode': 1340, 'errorMessage': '2FA required'});
        }
        // Reject reused token with error 708 just like the real Windscribe API.
        if (tok == 'tok-1') {
          return jsonResponse(<String, dynamic>{'errorCode': 708, 'errorMessage': 'Invalid token'});
        }
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{
            'session_auth_hash': 'fresh-hash',
            'username': 'tester',
            'is_premium': 1,
            'status': 1,
            'traffic_used': 0,
            'traffic_max': -1,
            'loc_hash': 'loc1',
            'alc': <String>[],
          },
        });
      }
      if (options.uri.path.endsWith('/Session') && options.method == 'GET') {
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{
            'session_auth_hash': 'fresh-hash',
            'username': 'tester',
            'is_premium': 1,
            'status': 1,
            'traffic_used': 42,
            'traffic_max': -1,
            'loc_hash': 'loc1',
            'alc': <String>[],
          },
        });
      }
      return jsonResponse(<String, dynamic>{'data': <dynamic>[]});
    });

    final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter);
    final store = InMemoryCredentialStore();
    final wsProvider = WindscribeProvider(client: client, store: store);

    final first = await wsProvider.startLogin(username: 'tester', password: 'secret');
    expect(first.outcome, LoginOutcome.requiresTwoFactor);
    expect(first.secureToken, isNull, reason: 'consumed secure_token must never be returned');

    final second = await wsProvider.startLogin(
      username: 'tester',
      password: 'secret',
      twoFactorCode: '654321',
    );
    expect(second.outcome, LoginOutcome.authenticated);
    expect(issuedTokens, <String>['tok-1', 'tok-2']);
    expect(sessionTokens, <String?>['tok-1', 'tok-2']);
    expect(session2fa, <String?>[null, '654321']);

    // Now test through AuthNotifier to verify post-login account + server refresh.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final cache = ServerCatalogCache(prefs);
    await cache.writeServers(
      const AuthSession(
        username: 'tester',
        sessionAuthHash: 'old-hash',
        isPremium: true,
        status: 1,
        trafficUsed: 0,
        trafficMax: -1,
        locHash: 'loc1',
      ),
      <ServerNode>[node(host: 'stale-cache.example.com')],
    );

    final authProv = _TwoFactorThenRefreshProvider();
    final container = await makeContainer(prefs: prefs, provider: authProv, store: store);
    addTearDown(container.dispose);

    await container.read(authProvider.notifier).signIn('tester', 'secret');
    expect(container.read(authProvider).requiresTwoFactor, isTrue);
    expect(container.read(authProvider).secureToken, isNull);

    await container.read(authProvider.notifier).submitTwoFactor('654321');
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(container.read(authProvider).session?.username, 'tester');
    expect(authProv.startLoginCalls, 2, reason: '2FA submit must call AuthToken/login for fresh token');
    expect(authProv.refreshSessionCalls, 1, reason: 'account info must refresh immediately after login');
    // Reading serversStateProvider triggers its build(), which observes loginRevision
    // and immediately refreshes allowed servers without overwriting valid cache first.
    expect(container.read(serversStateProvider).isRefreshing, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(
      authProv.fetchServersCalls,
      1,
      reason: 'allowed servers must refresh immediately after login',
    );
    expect(container.read(serversStateProvider).nodes.single.hostname, 'fresh-post-login.example.com');
  });

  test('2FA + CAPTCHA combined flow preserves twoFactorCode across challenge', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final store = InMemoryCredentialStore();
    final provider = _TwoFactorPlusCaptchaProvider();
    final container = await makeContainer(prefs: prefs, provider: provider, store: store);
    addTearDown(container.dispose);

    await container.read(authProvider.notifier).signIn('tester', 'secret');
    expect(container.read(authProvider).requiresTwoFactor, isTrue);

    await container.read(authProvider.notifier).submitTwoFactor('112233');
    expect(container.read(authProvider).requiresCaptcha, isTrue);
    expect(container.read(authProvider).secureToken, 'tok-captcha-2');

    await container.read(authProvider.notifier).submitCaptcha(
      88,
      const CaptchaTrail(x: <int>[10, 88], y: <int>[20, 20]),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.lastCreateTwoFactor, '112233');
    expect(provider.lastCreateToken, 'tok-captcha-2');
    expect(provider.lastCreateCaptchaSolution, 88);
    expect(container.read(authProvider).session?.username, 'tester');
  });
}

class _TwoFactorThenRefreshProvider extends FakeVpnProvider {
  _TwoFactorThenRefreshProvider()
      : super(
          session: const AuthSession(
            username: 'tester',
            sessionAuthHash: 'new-hash',
            isPremium: true,
            status: 1,
            trafficUsed: 128,
            trafficMax: -1,
            locHash: 'loc1',
          ),
          nodes: <ServerNode>[node(host: 'fresh-post-login.example.com')],
        );

  int startLoginCalls = 0;
  int refreshSessionCalls = 0;
  int fetchServersCalls = 0;

  @override
  Future<AuthSession?> restoreSession() async => null;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    startLoginCalls++;
    if (twoFactorCode == null) {
      return const LoginResult(outcome: LoginOutcome.requiresTwoFactor, secureToken: null);
    }
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }

  @override
  Future<AuthSession> refreshSession(AuthSession session) async {
    refreshSessionCalls++;
    return session;
  }

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async {
    fetchServersCalls++;
    return nodes;
  }
}

class _TwoFactorPlusCaptchaProvider extends FakeVpnProvider {
  String? lastCreateTwoFactor;
  String? lastCreateToken;
  int? lastCreateCaptchaSolution;

  @override
  Future<AuthSession?> restoreSession() async => null;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    if (twoFactorCode == null) {
      return const LoginResult(outcome: LoginOutcome.requiresTwoFactor, secureToken: null);
    }
    return const LoginResult(
      outcome: LoginOutcome.requiresCaptcha,
      captcha: CaptchaChallenge(background: null, slider: null, top: 30),
      secureToken: 'tok-captcha-2',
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
  }) async {
    lastCreateTwoFactor = twoFactorCode;
    lastCreateToken = secureToken;
    lastCreateCaptchaSolution = captchaSolution;
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }
}
