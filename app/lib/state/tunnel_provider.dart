import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/app_error.dart';
import '../core/domain/connection_state.dart';
import '../core/domain/provider_metadata.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/storage/secure_credential_store.dart';
import '../engine/android_tunnel_engine.dart';
import '../engine/autopilot.dart';
import '../engine/latency_service.dart';
import '../engine/tunnel_controller.dart';
import '../engine/windows_tunnel_engine.dart';
import 'auth_controller.dart';
import 'catalog.dart';
import 'latency_provider.dart';
import 'providers.dart';
import 'server_cache.dart';
import 'settings_controller.dart';

final serverCacheProvider = Provider<ServerCatalogCache>(
  (ref) => ServerCatalogCache(ref.watch(sharedPreferencesProvider)),
);

/// Stale-while-revalidate state for the account's server catalog.
///
/// Last-known-good cached servers stay visible and usable across offline
/// restarts, blocked APIs, DNS/TLS errors, timeouts, and failed manual
/// refreshes.
class ServersState {
  const ServersState({
    this.nodes = const <ServerNode>[],
    this.isLoading = false,
    this.isRefreshing = false,
    this.isStale = false,
    this.lastUpdatedAt,
    this.error,
  });

  final List<ServerNode> nodes;
  final bool isLoading;
  final bool isRefreshing;
  final bool isStale;
  final DateTime? lastUpdatedAt;
  final AppError? error;

  bool get hasNodes => nodes.isNotEmpty;

  ServersState copyWith({
    List<ServerNode>? nodes,
    bool? isLoading,
    bool? isRefreshing,
    bool? isStale,
    DateTime? lastUpdatedAt,
    AppError? error,
    bool clearError = false,
  }) =>
      ServersState(
        nodes: nodes ?? this.nodes,
        isLoading: isLoading ?? this.isLoading,
        isRefreshing: isRefreshing ?? this.isRefreshing,
        isStale: isStale ?? this.isStale,
        lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
        error: clearError ? null : (error ?? this.error),
      );
}

class ServersNotifier extends Notifier<ServersState> {
  ServersNotifier({this.secondary = false});
  final bool secondary;
  NotifierProvider<AuthNotifier, AuthState> get _auth => secondary ? otherAuthProvider : authProvider;
  int _loadGen = 0;
  int _lastForcedLoginRevision = 0;
  bool _disposed = false;
  Future<List<ServerNode>>? _pending;
  DateTime? _lastAutoRefresh;
  static const Duration _autoRefreshCooldown = Duration(seconds: 15);

  @override
  ServersState build() {
    // Riverpod reuses this notifier across dependency rebuilds.
    _disposed = false;
    _pending = null;
    _lastAutoRefresh = null;
    ++_loadGen;
    ref.onDispose(() {
      _disposed = true;
      _loadGen++;
    });
    // Watch only account identity, entitlement fields, and interactive login
    // revision so refreshing quota metadata never cancels an in-flight fetch,
    // while every successful login immediately refreshes allowed servers.
    final cacheIdentity = ref.watch(_auth.select((s) {
      final sess = s.session;
      if (sess == null) return null;
      final alc = [...sess.alc]..sort();
      return (sess.sessionAuthHash, '${sess.accountKey}|${sess.isPremium ? 1 : 0}|${sess.locHash}|${alc.join(',')}');
    }));
    final loginRevision = ref.watch(_auth.select((s) => s.loginRevision));
    final session = ref.read(_auth).session;
    if (cacheIdentity == null || session == null) {
      return const ServersState();
    }
    final forceAfterLogin =
        loginRevision > 0 && loginRevision != _lastForcedLoginRevision;
    if (forceAfterLogin) {
      _lastForcedLoginRevision = loginRevision;
    }
    final cache = ref.watch(serverCacheProvider);
    final cached = cache.readEntry(session, allowStale: true);
    if (cached != null) {
      if (!cached.isFresh || forceAfterLogin) {
        final gen = ++_loadGen;
        _pending = Future.microtask(() => _fetch(session, gen: gen, preserveExisting: true));
      }
      return ServersState(
        nodes: cached.nodes,
        isRefreshing: !cached.isFresh || forceAfterLogin,
        isStale: !cached.isFresh,
        lastUpdatedAt: cached.cachedAt,
      );
    }
    final gen = ++_loadGen;
    _pending = Future.microtask(() => _fetch(session, gen: gen, preserveExisting: false));
    return const ServersState(isLoading: true);
  }

  Future<List<ServerNode>> _fetch(
    AuthSession session, {
    required int gen,
    required bool preserveExisting,
  }) async {
    if (_disposed || gen != _loadGen) return const [];

    final provider = ref.read(secondary ? otherVpnProvider : vpnProviderProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    try {
      final nodes = await provider.fetchServers(session);
      if (_disposed || gen != _loadGen) return const [];
      if (nodes.isNotEmpty) {
        try {
          await cache.writeServers(session, nodes);
        } catch (_) {
          logger.warn('catalog persistence failed');
        }
        if (_disposed || gen != _loadGen) return const [];
        final now = DateTime.now();
        state = ServersState(
          nodes: nodes,
          isLoading: false,
          isRefreshing: false,
          isStale: false,
          lastUpdatedAt: now,
        );
        return nodes;
      }
      // Never replace a good cached list with an empty response.
      if (preserveExisting && state.nodes.isNotEmpty) {
        logger.warn('server list refresh returned empty; keeping cached servers');
        state = state.copyWith(
          isLoading: false,
          isRefreshing: false,
          isStale: true,
          error: const AppError(AppErrorCode.serverUnavailable),
        );
        return state.nodes;
      }
      state = const ServersState(
        error: AppError(AppErrorCode.serverUnavailable),
      );
      return const <ServerNode>[];
    } on AppError catch (err) {
      if (_disposed || gen != _loadGen) return const [];
      if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
        unawaited(ref.read(_auth.notifier).handleFatalSessionError(err));
        return const <ServerNode>[];
      }
      final fallback = state.nodes.isNotEmpty
          ? state.nodes
          : (cache.readEntry(session, allowStale: true)?.nodes ?? const <ServerNode>[]);
      if (fallback.isNotEmpty) {
        logger.warn('server list refresh failed (${err.code.name}); keeping cached servers');
        state = state.copyWith(
          nodes: fallback,
          isLoading: false,
          isRefreshing: false,
          isStale: true,
          error: err,
        );
        return fallback;
      }
      state = ServersState(error: err);
      return const <ServerNode>[];
    } catch (_) {
      if (_disposed || gen != _loadGen) return const [];
      final fallback = state.nodes.isNotEmpty
          ? state.nodes
          : (cache.readEntry(session, allowStale: true)?.nodes ?? const <ServerNode>[]);
      if (fallback.isNotEmpty) {
        state = state.copyWith(
          nodes: fallback,
          isLoading: false,
          isRefreshing: false,
          isStale: true,
          error: const AppError(AppErrorCode.network),
        );
        return fallback;
      }
      state = const ServersState(error: AppError(AppErrorCode.network));
      return const <ServerNode>[];
    } finally {
      if (gen == _loadGen) {
        _pending = null;
      }
    }
  }

  /// Manual refresh that NEVER clears the existing last-known-good cache
  /// before fetching. On failure, cached servers remain visible and usable.
  Future<List<ServerNode>> refresh() async {
    final session = ref.read(_auth).session;
    if (session == null) return const <ServerNode>[];
    final pending = _pending;
    if (pending != null) return pending;
    final gen = ++_loadGen;
    final hasExisting = state.nodes.isNotEmpty;
    state = state.copyWith(
      isLoading: !hasExisting,
      isRefreshing: hasExisting,
      clearError: true,
    );
    return _pending = _fetch(session, gen: gen, preserveExisting: hasExisting);
  }

  /// Automatic non-destructive refresh when connectivity returns (tunnel
  /// established, app resumed, or network switched).
  Future<void> refreshIfStale({bool force = false}) async {
    final session = ref.read(_auth).session;
    if (session == null || _pending != null) return;
    if (!state.isStale && state.nodes.isNotEmpty && !force) return;
    final now = DateTime.now();
    if (!force &&
        _lastAutoRefresh != null &&
        now.difference(_lastAutoRefresh!) < _autoRefreshCooldown) {
      return;
    }
    _lastAutoRefresh = now;
    await refresh();
  }

  /// Ensures callers like Autopilot have nodes (returning fresh/cached nodes
  /// immediately or awaiting one bounded fetch when cache is empty).
  Future<List<ServerNode>> ensureLoaded() async {
    if (state.nodes.isNotEmpty) return state.nodes;
    final session = ref.read(_auth).session;
    if (session == null) return const <ServerNode>[];
    final cached = ref.read(serverCacheProvider).readEntry(session, allowStale: true);
    if (cached != null && cached.nodes.isNotEmpty) {
      state = ServersState(
        nodes: cached.nodes,
        isStale: !cached.isFresh,
        lastUpdatedAt: cached.cachedAt,
      );
      return cached.nodes;
    }
    return refresh();
  }
}

final serversStateProvider = NotifierProvider<ServersNotifier, ServersState>(
  ServersNotifier.new,
);

final otherServersProvider = NotifierProvider<ServersNotifier, ServersState>(() => ServersNotifier(secondary: true));

class TunnelNotifier extends Notifier<TunnelSnapshot> {
  late TunnelController controller;
  bool _disposed = false;
  TunnelState? _lastState;
  int _intent = 0;
  int _wave = 0;
  TunnelController? _current;

  @override
  TunnelSnapshot build() {
    _disposed = false;
    final engine = ref.watch(tunnelEngineProvider);
    final provider = ref.read(vpnProviderProvider);
    final previous = _current;
    if (previous != null) {
      previous.onChanged = null;
      previous.dispose();
      unawaited(previous.reset().catchError((_) {}));
    }
    String? lastNotification;
    final initialSettings = ref.read(settingsProvider);
    controller = TunnelController(
      provider: provider,
      engine: engine,
      store: ref.watch(credentialStoreProvider),
      latencyProber: ref.watch(latencyProberProvider),
      initialPortMode: initialSettings.proxyPortMode,
      initialAutoSwitchEnabled: initialSettings.autoSwitchEnabled,
      initialAutoSwitchIntervalSeconds: initialSettings.autoSwitchIntervalSeconds,
      onHostsMeasured: (entries) {
        if (!_disposed) {
          ref.read((_usingSecondary ? otherLatencyProvider : latencyProvider).notifier).recordEntries(entries);
        }
      },
      latencySnapshot: () => _disposed ? const <String, HostLatencyEntry>{} : ref.read(_usingSecondary ? otherLatencyProvider : latencyProvider).byHost,
      extraRemoteDomains: () => ref.read(vpnProviderProvider).extraRemoteDomains,
      findReplacementCandidates: _findHealthyReplacements,
      onSessionFatal: (err) {
        if (!_disposed) {
          unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
        }
      },
      onNetworkChanged: (reason) {
        if (_disposed) return;
        ref.read(latencyProvider.notifier).markAllStale();
        ref.read(otherLatencyProvider.notifier).markAllStale();
        if (ref.read(vpnProviderProvider).providerId == VpnProviderId.windscribe) {
          ref.read(apiClientProvider).resetWorkingDomain();
        }
        if (reason != 'lost') {
          unawaited(ref.read(authProvider.notifier).refreshIfStale());
          unawaited(ref.read(serversStateProvider.notifier).refreshIfStale());
          unawaited(ref.read(otherAuthProvider.notifier).refreshIfStale());
          unawaited(ref.read(otherServersProvider.notifier).refreshIfStale());
        }
      },
      logger: ref.watch(loggerProvider),
    );
    if (engine is WindowsTunnelEngine || engine is AndroidTunnelEngine) {
      Set<ConnectivityResult>? previous;
      final subscription = Connectivity().onConnectivityChanged.listen((event) {
        final next = event.where((e) => e != ConnectivityResult.vpn).toSet();
        final before = previous;
        previous = next;
        if (_disposed || before == null || next.isEmpty ||
            (before.length == next.length && before.containsAll(next))) {
          return;
        }
        // The VPN service tracks physical network identity while Android is connected.
        if (engine is AndroidTunnelEngine && state.activeHost != null) return;
        controller.networkChanged(next.contains(ConnectivityResult.none) ? 'lost' :
            before.contains(ConnectivityResult.none) ? 'available' : 'switched');
      }, onError: (_) {});
      ref.onDispose(subscription.cancel);
    }
    ref.listen(activeProviderIdProvider, (_, next) {
      controller.selectIdleProvider(ref.read(vpnProviderProvider));
    });
    ref.listen<SettingsState>(settingsProvider, (prev, next) {
      if (_disposed) return;
      if (prev?.proxyPortMode != next.proxyPortMode) {
        _intent++;
        controller.updatePortMode(next.proxyPortMode);
        ref.read(otherLatencyProvider.notifier).markAllStale();
        ref.read(latencyProvider.notifier).markAllStale();
      }
      if (prev?.autoSwitchEnabled != next.autoSwitchEnabled ||
          prev?.autoSwitchIntervalSeconds != next.autoSwitchIntervalSeconds) {
        controller.updateAutoSwitch(
          enabled: next.autoSwitchEnabled,
          intervalSeconds: next.autoSwitchIntervalSeconds,
        );
      }
    });
    final builtController = controller;
    _current = builtController;
    builtController.onChanged = () {
      if (_disposed) return;
      final snap = controller.snapshot;
      if (_usingSecondary && snap.state == TunnelState.connected && controller.serviceId != ref.read(activeProviderIdProvider)) {
        unawaited(ref.read(settingsProvider.notifier).setProvider(controller.serviceId));
      }
      if (snap.state != _lastState && (snap.state == TunnelState.disconnected ||
          snap.state == TunnelState.disconnecting || snap.state == TunnelState.error)) {
        _intent++;
      }
      if (engine is AndroidTunnelEngine) {
        final node = snap.node;
        final status = switch (snap.state) {
          TunnelState.connected => 'Connected',
          TunnelState.switching => 'Switching',
          TunnelState.reconnecting => 'Checking connection',
          TunnelState.connecting => 'Connecting',
          TunnelState.error => 'Connection unavailable',
          _ => '',
        };
        final location = node == null ? '' : [node.countryName, node.city, node.nick]
            .where((part) => part.isNotEmpty).join(' · ');
        final key = '$status/$location';
        if (key != lastNotification && status.isNotEmpty) {
          unawaited(engine.updateNotification(status, location));
        }
        lastNotification = key;
      }
      final prevState = _lastState;
      _lastState = snap.state;
      if (snap.state == TunnelState.connected && snap.node != null) {
        final session = controller.connectedSession;
        unawaited(ref.read(serverCacheProvider).writeLastConnectedDcId(
              snap.node!.dcId,
              session: session,
            ));
        // Once the VPN tunnel is up, Windscribe API is reachable even on ISPs
        // that block direct access — refresh stale session & server cache now.
        if (prevState != TunnelState.connected) {
          unawaited(ref.read(authProvider.notifier).refreshIfStale());
          unawaited(ref.read(serversStateProvider.notifier).refreshIfStale());
        }
      }
      state = snap;
    };
    ref.onDispose(() {
      if (!identical(_current, builtController)) return;
      _disposed = true;
      _intent++;
      _current = null;
      builtController.dispose();
    });
    return controller.snapshot;
  }

  List<int> _portsForNode(ServerNode node) => controller.candidatePortsFor(node);

  /// Returns cached proxy credentials only while they are still usable. A
  /// stale Firefox bearer JWT triggers one provider fetch instead of probing
  /// with a dead token.
  Future<ProxyCredentials> _probeCredentials({
    required AuthSession session,
    required VpnProvider provider,
    required CredentialStore store,
  }) async {
    final cached = await store.readProxyCredentials(provider: session.providerId);
    if (cached != null && proxyCredentialsUsable(cached)) return cached;
    return provider.fetchProxyCredentials(session);
  }

  /// Probes each node on its own candidate port, grouping hostnames by port so
  /// mixed-port server lists never send a 443-only node to port 2499 (or the
  /// reverse). Results are returned as one flat list keyed by host and port.
  Future<List<HostLatencyEntry>> _probePortJobs({
    required List<({ServerNode node, int port})> jobs,
    required ProxyCredentials credentials,
    required bool Function() cancelled,
    String? excludeTunIp,
  }) async {
    if (jobs.isEmpty) return const <HostLatencyEntry>[];
    final byPort = <int, List<String>>{};
    for (final job in jobs) {
      final hosts = byPort.putIfAbsent(job.port, () => <String>[]);
      if (!hosts.contains(job.node.hostname)) hosts.add(job.node.hostname);
    }
    final prober = ref.read(latencyProberProvider);
    final out = <HostLatencyEntry>[];
    for (final entry in byPort.entries) {
      if (cancelled()) break;
      final results = await prober.probeHosts(
        hosts: entry.value,
        credentials: credentials,
        port: entry.key,
        timeoutMs: 4500,
        concurrency: 6,
        excludeTunIp: excludeTunIp,
        isCancelled: cancelled,
      );
      if (cancelled()) break;
      out.addAll(results);
    }
    return out;
  }

  Future<List<ServerCandidate>> _findHealthyReplacements({
    required AuthSession session,
    required int excludeDcId,
    required Map<int, DateTime> cooldowns,
    required List<int> ports,
    required String? excludeTunIp,
  }) async {
    final network = controller.networkEpoch;
    final watch = Stopwatch()..start();
    bool cancelled() => _disposed || controller.networkEpoch != network ||
        controller.snapshot.phase != TunnelPhase.findingHealthyServer ||
        ref.read(authProvider).session?.sessionAuthHash != session.sessionAuthHash ||
        watch.elapsed >= const Duration(seconds: 16);
    final servers = await ref.read(serversStateProvider.notifier).ensureLoaded();
    if (cancelled()) return [];
    final shortlist = buildAutopilotShortlist(
      servers: servers,
      latencyByHost: ref.read(latencyProvider).byHost,
      apiBestDcId: ref.read(serverCacheProvider).readCachedBestDcId(session: session),
      excludeDcIds: {excludeDcId},
      dcCooldowns: cooldowns,
      portsForNode: _portsForNode,
      maxCandidates: 24,
    );
    if (shortlist.isEmpty) return [];
    final store = ref.read(credentialStoreProvider);
    final provider = ref.read(vpnProviderProvider);
    final logger = ref.read(loggerProvider);
    late ProxyCredentials creds;
    try {
      creds = await _probeCredentials(session: session, provider: provider, store: store);
    } on AppError catch (err) {
      if (!cancelled() && (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended)) {
        unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
      }
      return [];
    }
    if (cancelled()) return [];
    // Rotate the starting DC and sibling. Each search does at most three
    // waves of six. Only positive results from this search can authorize a
    // switch. Every node is probed on one of its own candidate ports.
    final wave = _wave++;
    final offset = (wave * 6) % shortlist.length;
    final groups = [...shortlist.skip(offset), ...shortlist.take(offset)];
    final hits = <String, HostLatencyEntry>{};

    ({ServerNode node, int port})? jobFor(List<ServerNode> group, int index) {
      if (group.isEmpty) return null;
      final node = group[index % group.length];
      final nodePorts = _portsForNode(node);
      if (nodePorts.isEmpty) {
        if (ports.isEmpty) return null;
        return (node: node, port: ports.first);
      }
      return (node: node, port: nodePorts.first);
    }

    List<({ServerNode node, int port})> uniqueJobs(Iterable<({ServerNode node, int port})?> raw) {
      final result = <({ServerNode node, int port})>[];
      final seen = <String>{};
      for (final job in raw) {
        if (job == null) continue;
        final key = '${job.node.hostname}:${job.port}';
        if (seen.add(key)) result.add(job);
      }
      return result;
    }

    Future<void> runBatch(
      List<({ServerNode node, int port})> jobs, {
      bool allowAltPorts = false,
      bool retryAuth = true,
    }) async {
      if (cancelled() || jobs.isEmpty) return;
      final start = watch.elapsedMilliseconds;
      var measured = await _probePortJobs(
        jobs: jobs,
        credentials: creds,
        cancelled: cancelled,
        excludeTunIp: excludeTunIp,
      );
      if (cancelled()) return;
      if (retryAuth &&
          measured.isNotEmpty &&
          measured.every((e) => e.state == HostLatencyState.authError)) {
        logger.warn('replacement probe returned 407; refreshing credentials once');
        try {
          creds = await provider.fetchProxyCredentials(session);
        } on AppError catch (err) {
          if (!cancelled() &&
              (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended)) {
            unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
          }
          return;
        }
        if (cancelled()) return;
        measured = await _probePortJobs(
          jobs: jobs,
          credentials: creds,
          cancelled: cancelled,
          excludeTunIp: excludeTunIp,
        );
        if (cancelled()) return;
      }
      final jobPorts = <String, Set<int>>{};
      for (final job in jobs) {
        jobPorts.putIfAbsent(job.node.hostname, () => <int>{}).add(job.port);
      }
      final valid = measured.where((e) {
        final portsForHost = jobPorts[e.host];
        if (portsForHost == null) return false;
        if (e.port != null && !portsForHost.contains(e.port)) return false;
        return e.isFresh();
      }).toList();
      ref.read(latencyProvider.notifier).recordEntries(valid);
      for (final e in valid) {
        if (e.state == HostLatencyState.reachable && (e.rttMs ?? 0) > 0) hits[e.host] = e;
      }
      final counts = <String, int>{};
      for (final e in valid) {
        counts.update(e.status?.name ?? e.state.name, (n) => n + 1, ifAbsent: () => 1);
      }
      logger.info('replacement ports=${jobPorts.values.expand((p) => p).toSet().join(",")} '
          'tested=${jobs.length} results=$counts ms=${watch.elapsedMilliseconds - start}');
      if (!allowAltPorts || hits.isNotEmpty) return;
      final retryJobs = uniqueJobs([
        for (final job in jobs)
          for (final alt in _portsForNode(job.node).where((p) => p != job.port).take(1))
            (node: job.node, port: alt),
      ]);
      if (retryJobs.isEmpty) return;
      await runBatch(retryJobs, allowAltPorts: false, retryAuth: false);
    }

    final first = uniqueJobs([
      for (final g in groups.take(6)) jobFor(g, wave),
    ]);
    await runBatch(first, allowAltPorts: true);
    if (hits.isEmpty && !cancelled()) {
      final extra = uniqueJobs([
        for (final g in groups.skip(6).take(6)) jobFor(g, 0),
        for (final g in groups.take(6)) if (g.length > 1) jobFor(g, wave + 1),
      ]).take(6).toList();
      await runBatch(extra, allowAltPorts: true);
    }
    if (cancelled()) return [];
    final current = ref.read(serversStateProvider).nodes;
    final ranked = rankAutopilotCandidates(
      shortlist: groups,
      latencyByHost: hits,
      portsForNode: _portsForNode,
    );
    return [
      for (final c in ranked)
        if (hits.containsKey(c.primary.hostname) && current.any((n) => !n.locked &&
            n.dcId == c.primary.dcId && n.hostname == c.primary.hostname &&
            n.port == c.primary.port))
          (node: c.primary, siblings: c.siblings),
    ].take(3).toList();
  }

  bool _usingSecondary = false;
  void cancelSecondary() {
    if (_usingSecondary) unawaited(cancel());
  }

  Future<bool> connectEntry(CatalogEntry entry, {bool exactHost = false}) async {
    if (controller.isBusy || _usingSecondary) return false;
    final secondary = entry.service != ref.read(vpnProviderProvider).providerId;
    final service = ref.read(secondary ? otherVpnProvider : vpnProviderProvider);
    final session = ref.read(secondary ? otherAuthProvider : authProvider).session;
    if (session == null || !session.isActive || session.accountKey != entry.account ||
        service.providerId != entry.service || session.providerId != entry.service) { return false; }
    final group = ref.read(secondary ? otherServersProvider : serversStateProvider).nodes
        .where((n) => !n.locked && n.dcId == entry.node.dcId).toList();
    final selected = group.where((n) => n.hostname == entry.node.hostname && n.port == entry.node.port).firstOrNull;
    if (selected == null) return false;
    ++_intent;
    _usingSecondary = secondary;
    try {
      await controller.connect(service: service, session: session, node: selected, siblings: exactHost ? const [] : group);
      return !_disposed && controller.state == TunnelState.connected &&
          controller.error == null && controller.serviceId == entry.service &&
          controller.node?.dcId == selected.dcId;
    } finally {
      _usingSecondary = false;
    }
  }

  Future<bool> fastestSwitch() async {
    final current = controller.snapshot;
    final best = ref.read(fasterAlternativeProvider((current.activeHost, current.rttMs)));
    if (best == null || current.state != TunnelState.connected || current.rttMs == null ||
        best.ms >= current.rttMs! || current.activeHost == best.entry.node.hostname) { return false; }
    final intent = ++_intent;
    final epoch = controller.networkEpoch;
    final secondary = best.entry.service != controller.serviceId;
    final service = ref.read(secondary ? otherVpnProvider : vpnProviderProvider);
    final session = ref.read(secondary ? otherAuthProvider : authProvider).session;
    if (session == null || !session.isActive || session.providerId != service.providerId ||
        session.accountKey != best.entry.account) { return false; }
    final sample = ref.read(secondary ? otherLatencyProvider : latencyProvider).byHost[best.entry.node.hostname];
    if (sample?.port == null || !sample!.isFresh()) return false;
    bool cancelled() => _disposed || intent != _intent || epoch != controller.networkEpoch ||
        controller.state != TunnelState.connected || controller.activeHost != current.activeHost ||
        ref.read(secondary ? otherAuthProvider : authProvider).session?.sessionAuthHash != session.sessionAuthHash;
    try {
      final creds = await _probeCredentials(session: session, provider: service, store: ref.read(credentialStoreProvider));
      if (cancelled()) return false;
      final results = await ref.read(latencyProberProvider).probeHosts(
        hosts: [best.entry.node.hostname], credentials: creds, port: sample.port!,
        excludeTunIp: current.tunAddress, isCancelled: cancelled);
      if (cancelled()) return false;
      final hit = results.where((e) => e.host == best.entry.node.hostname && e.port == sample.port).firstOrNull;
      if (hit == null) return false;
      ref.read((secondary ? otherLatencyProvider : latencyProvider).notifier).recordEntries([hit]);
      if (hit.state != HostLatencyState.reachable || (hit.rttMs ?? 0) <= 0 || !hit.isFresh()) return false;
      final live = await controller.probeNow(detailed: false);
      if (cancelled() || live?.ok != true || (live?.rttMs ?? 0) <= hit.rttMs!) return false;
      return await connectEntry(best.entry, exactHost: true);
    } catch (_) {
      return false;
    }
  }

  Future<void> connect(
    ServerNode node, {
    List<ServerNode> siblings = const <ServerNode>[],
    List<({ServerNode node, List<ServerNode> siblings})> fallbackCandidates =
        const <({ServerNode node, List<ServerNode> siblings})>[],
  }) async {
    _intent++;
    final session = ref.read(authProvider).session;
    if (session == null || !session.isActive || node.locked) return;
    final allowed = ref.read(serversStateProvider).nodes.where((n) => !n.locked);
    bool permitted(ServerNode n) =>
        allowed.any((a) => a.dcId == n.dcId && a.hostname == n.hostname && a.port == n.port);
    if (!permitted(node)) return;
    await controller.connect(
      session: session,
      node: node,
      siblings: siblings.where(permitted).toList(),
      fallbackCandidates: [
        for (final f in fallbackCandidates)
          if (permitted(f.node)) (node: f.node, siblings: f.siblings.where(permitted).toList()),
      ],
    );
  }

  /// Selects a genuinely reachable and fast server using bounded parallel
  /// probes across diverse unlocked datacenters (with cached results +
  /// BestLocation API hint + automatic fallback DC).
  Future<bool> connectAutopilot() async {
    final session = ref.read(authProvider).session;
    if (controller.isBusy) return false;
    if (ref.read(otherAuthProvider).session?.isActive == true) {
      final best = ref.read(fastestProvider);
      if (best != null) return connectEntry(best.entry);
      if (session?.isActive != true) {
        final node = ref.read(catalogProvider).firstOrNull;
        return node != null && await connectEntry(node);
      }
    }
    if (session == null || !session.isActive) return false;
    final intent = ++_intent;
    final network = controller.networkEpoch;
    bool cancelled() => _disposed || _intent != intent || controller.networkEpoch != network ||
        ref.read(authProvider).session?.sessionAuthHash != session.sessionAuthHash;
    final logger = ref.read(loggerProvider);
    final cache = ref.read(serverCacheProvider);
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);

    final servers = await ref.read(serversStateProvider.notifier).ensureLoaded();
    if (cancelled()) return false;
    if (servers.where((n) => !n.locked).isEmpty) return false;

    // BestLocation API is strictly a hint with a tight 2.5s budget + 5m cache.
    int? apiBestDcId = cache.readCachedBestDcId(session: session);
    if (apiBestDcId == null) {
      try {
        final best = await provider
            .fetchBestLocation(session)
            .timeout(const Duration(milliseconds: 2500));
        if (cancelled()) return false;
        if (best != null && best.dcId > 0) {
          apiBestDcId = best.dcId;
          unawaited(cache.writeCachedBestDcId(best.dcId, session: session));
        }
      } catch (_) {}
    }

    if (cancelled()) return false;
    final existingLatency = <String, HostLatencyEntry>{
      for (final e in ref.read(latencyProvider).byHost.entries)
        if (e.value.isFresh()) e.key: e.value,
    };
    final shortlist = buildAutopilotShortlist(
      servers: servers,
      latencyByHost: existingLatency,
      apiBestDcId: apiBestDcId,
      lastConnectedDcId: cache.readLastConnectedDcId(session: session),
      portsForNode: _portsForNode,
      maxCandidates: 6,
    );
    if (shortlist.isEmpty) return false;

    // Pick one representative per datacenter and port, then probe each one on
    // its own port. This supports mixed 443/2499 server lists without sending
    // a 443-only host to 2499 or a 2499 host to 443.
    final initialJobs = <({ServerNode node, int port})>[];
    final seenJobKeys = <String>{};
    for (final group in shortlist) {
      final seenPorts = <int>{};
      for (final node in group) {
        final nodePorts = _portsForNode(node);
        if (nodePorts.isEmpty) continue;
        final primaryPort = nodePorts.first;
        if (!seenPorts.add(primaryPort)) continue;
        final key = '${node.hostname}:$primaryPort';
        if (seenJobKeys.add(key)) {
          initialJobs.add((node: node, port: primaryPort));
        }
      }
    }
    final toProbe = initialJobs
        .where((job) =>
            !(existingLatency[job.node.hostname]?.isFresh(expectedPort: job.port) ?? false))
        .toList(growable: false);
    final probedPorts = <String, Set<int>>{};
    void addProbedPorts(Iterable<({ServerNode node, int port})> jobs) {
      for (final job in jobs) {
        probedPorts.putIfAbsent(job.node.hostname, () => <int>{}).add(job.port);
      }
    }
    addProbedPorts(toProbe);
    Map<String, HostLatencyEntry> mergedLatency = existingLatency;
    if (toProbe.isNotEmpty) {
      try {
        var creds = await _probeCredentials(session: session, provider: provider, store: store);
        if (cancelled()) return false;
        logger.info('autopilot probing ${toProbe.length} candidate(s) on '
            'ports ${toProbe.map((j) => j.port).toSet().join(",")}');
        var measured = await _probePortJobs(
          jobs: toProbe,
          credentials: creds,
          cancelled: cancelled,
          excludeTunIp: state.tunAddress,
        );
        if (cancelled()) return false;
        if (measured.isNotEmpty && measured.every((e) => e.state == HostLatencyState.authError)) {
          logger.warn('autopilot probe returned 407; refreshing credentials once');
          creds = await provider.fetchProxyCredentials(session);
          if (cancelled()) return false;
          measured = await _probePortJobs(
            jobs: toProbe,
            credentials: creds,
            cancelled: cancelled,
            excludeTunIp: state.tunAddress,
          );
          if (cancelled()) return false;
        }
        HostLatencyEntry? resultForJob(({ServerNode node, int port}) job) {
          for (final e in measured) {
            if (e.host == job.node.hostname && (e.port == null || e.port == job.port)) return e;
          }
          return null;
        }
        if (measured.isNotEmpty &&
            !measured.any((e) => e.state == HostLatencyState.reachable)) {
          final retryJobs = <({ServerNode node, int port})>[];
          for (final job in toProbe) {
            final e = resultForJob(job);
            if (e == null ||
                e.state != HostLatencyState.unreachable ||
                e.status == ProbeStatus.dnsError ||
                e.status == ProbeStatus.tlsError ||
                e.status == ProbeStatus.proxyAuthRequired) {
              continue;
            }
            final altPorts = _portsForNode(job.node).where((p) => p != job.port);
            if (altPorts.isNotEmpty) {
              retryJobs.add((node: job.node, port: altPorts.first));
            }
          }
          if (retryJobs.isNotEmpty) {
            addProbedPorts(retryJobs);
            logger.info('autopilot retrying ${retryJobs.length} candidate(s) on '
                'alternate ports ${retryJobs.map((j) => j.port).toSet().join(",")}');
            final altMeasured = await _probePortJobs(
              jobs: retryJobs,
              credentials: creds,
              cancelled: cancelled,
              excludeTunIp: state.tunAddress,
            );
            if (altMeasured.isNotEmpty) {
              measured = <HostLatencyEntry>[...measured, ...altMeasured];
            }
          }
        }
        if (cancelled()) return false;
        if (measured.isNotEmpty) {
          final valid = measured.where((e) {
            final portsForHost = probedPorts[e.host];
            if (portsForHost == null) return false;
            if (e.port != null && !portsForHost.contains(e.port)) return false;
            return e.isFresh();
          }).toList(growable: false);
          ref.read(latencyProvider.notifier).recordEntries(valid);
          mergedLatency = <String, HostLatencyEntry>{
            ...existingLatency,
            for (final e in valid) e.host: e,
          };
        }
      } on AppError catch (err) {
        if (cancelled()) return false;
        if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
          unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
          return false;
        }
      } catch (_) {}
    }

    final ranked = rankAutopilotCandidates(
      shortlist: shortlist,
      latencyByHost: mergedLatency,
      portsForNode: _portsForNode,
    );
    if (cancelled()) return false;
    if (ranked.isEmpty) {
      final safe = shortlist.expand((g) => g).where((n) =>
          !n.locked && mergedLatency[n.hostname]?.state != HostLatencyState.authError &&
          mergedLatency[n.hostname]?.status != ProbeStatus.tlsError);
      if (safe.isEmpty) return false;
      logger.info('ranking inconclusive; one permitted DC will be verified');
      await connect(safe.first);
      return state.state == TunnelState.connected && state.error == null;
    }

    final primary = ranked.first;
    final fallbacks = ranked
        .skip(1)
        .where((c) => c.latencyMs != null)
        .take(2)
        .map((c) => (node: c.primary, siblings: c.siblings))
        .toList(growable: false);
    logger.info(
      'autopilot picked dc=${primary.primary.dcId} (${primary.primary.city}) '
      'rtt=${primary.latencyMs ?? -1}ms fallbacks=${fallbacks.length}',
    );
    await connect(
      primary.primary,
      siblings: primary.siblings,
      fallbackCandidates: fallbacks,
    );
    return state.state == TunnelState.connected && state.error == null;
  }

  Future<void> cancel() {
    _intent++;
    return controller.cancel();
  }

  Future<void> disconnect() {
    _intent++;
    return controller.disconnect();
  }

  Future<void> reset() {
    _intent++;
    return controller.reset();
  }

  Future<ProbeResult?> probeNow({bool detailed = true}) =>
      controller.probeNow(detailed: detailed);
}

final tunnelProvider = NotifierProvider<TunnelNotifier, TunnelSnapshot>(
  TunnelNotifier.new,
);
