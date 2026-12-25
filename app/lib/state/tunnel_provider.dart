import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/app_error.dart';
import '../core/domain/connection_state.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../engine/autopilot.dart';
import '../engine/latency_service.dart';
import '../engine/tunnel_controller.dart';
import 'auth_controller.dart';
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
  int _loadGen = 0;
  bool _disposed = false;
  bool _refreshInFlight = false;
  DateTime? _lastAutoRefresh;
  static const Duration _autoRefreshCooldown = Duration(seconds: 15);

  @override
  ServersState build() {
    ref.onDispose(() {
      _disposed = true;
      _loadGen++;
    });
    // Watch only account identity and entitlement fields so refreshing
    // lastVerifiedAt/quota metadata never rebuilds the notifier or cancels
    // an in-flight server list refresh.
    final cacheIdentity = ref.watch(authProvider.select((s) {
      final sess = s.session;
      if (sess == null) return null;
      final alc = [...sess.alc]..sort();
      return '${sess.accountKey}|${sess.isPremium ? 1 : 0}|${sess.locHash}|${alc.join(',')}';
    }));
    final session = ref.read(authProvider).session;
    if (cacheIdentity == null || session == null) {
      return const ServersState();
    }
    final cache = ref.watch(serverCacheProvider);
    final cached = cache.readEntry(session, allowStale: true);
    if (cached != null) {
      if (!cached.isFresh) {
        final gen = ++_loadGen;
        Future.microtask(() => _fetch(session, gen: gen, preserveExisting: true));
      }
      return ServersState(
        nodes: cached.nodes,
        isRefreshing: !cached.isFresh,
        isStale: !cached.isFresh,
        lastUpdatedAt: cached.cachedAt,
      );
    }
    final gen = ++_loadGen;
    Future.microtask(() => _fetch(session, gen: gen, preserveExisting: false));
    return const ServersState(isLoading: true);
  }

  Future<List<ServerNode>> _fetch(
    AuthSession session, {
    required int gen,
    required bool preserveExisting,
  }) async {
    if (_disposed || gen != _loadGen) return state.nodes;
    _refreshInFlight = true;
    final provider = ref.read(vpnProviderProvider);
    final cache = ref.read(serverCacheProvider);
    final logger = ref.read(loggerProvider);
    try {
      final nodes = await provider.fetchServers(session);
      if (_disposed || gen != _loadGen) return state.nodes;
      if (nodes.isNotEmpty) {
        await cache.writeServers(session, nodes);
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
      if (_disposed || gen != _loadGen) return state.nodes;
      if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
        unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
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
      if (_disposed || gen != _loadGen) return state.nodes;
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
        _refreshInFlight = false;
      }
    }
  }

  /// Manual refresh that NEVER clears the existing last-known-good cache
  /// before fetching. On failure, cached servers remain visible and usable.
  Future<List<ServerNode>> refresh() async {
    final session = ref.read(authProvider).session;
    if (session == null) return const <ServerNode>[];
    final gen = ++_loadGen;
    final hasExisting = state.nodes.isNotEmpty;
    state = state.copyWith(
      isLoading: !hasExisting,
      isRefreshing: hasExisting,
      clearError: true,
    );
    return _fetch(session, gen: gen, preserveExisting: hasExisting);
  }

  /// Automatic non-destructive refresh when connectivity returns (tunnel
  /// established, app resumed, or network switched).
  Future<void> refreshIfStale({bool force = false}) async {
    final session = ref.read(authProvider).session;
    if (session == null || _refreshInFlight) return;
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
    final session = ref.read(authProvider).session;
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

class TunnelNotifier extends Notifier<TunnelSnapshot> {
  late TunnelController controller;
  bool _disposed = false;
  TunnelState? _lastState;

  @override
  TunnelSnapshot build() {
    controller = TunnelController(
      provider: ref.watch(vpnProviderProvider),
      engine: ref.watch(tunnelEngineProvider),
      store: ref.watch(credentialStoreProvider),
      configBuilder: ref.watch(configBuilderProvider),
      latencyProber: ref.watch(latencyProberProvider),
      onHostsMeasured: (entries) {
        if (!_disposed) {
          ref.read(latencyProvider.notifier).recordEntries(entries);
        }
      },
      latencySnapshot: () => _disposed ? const <String, HostLatencyEntry>{} : ref.read(latencyProvider).byHost,
      extraRemoteDomains: () => ref.read(apiClientProvider).activeExtraApiDomains,
      onSessionFatal: (err) {
        if (!_disposed) {
          unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
        }
      },
      onNetworkChanged: (reason) {
        if (_disposed) return;
        ref.read(latencyProvider.notifier).markAllStale();
        ref.read(apiClientProvider).resetWorkingDomain();
        if (reason != 'lost') {
          unawaited(ref.read(authProvider.notifier).refreshIfStale());
          unawaited(ref.read(serversStateProvider.notifier).refreshIfStale());
        }
      },
      logger: ref.watch(loggerProvider),
    );
    controller.onChanged = () {
      if (_disposed) return;
      final snap = controller.snapshot;
      final prevState = _lastState;
      _lastState = snap.state;
      if (snap.state == TunnelState.connected && snap.node != null) {
        final session = ref.read(authProvider).session;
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
      _disposed = true;
      controller.dispose();
    });
    return controller.snapshot;
  }

  Future<void> connect(
    ServerNode node, {
    List<ServerNode> siblings = const <ServerNode>[],
    List<({ServerNode node, List<ServerNode> siblings})> fallbackCandidates =
        const <({ServerNode node, List<ServerNode> siblings})>[],
  }) async {
    final session = ref.read(authProvider).session;
    if (session == null) return;
    await controller.connect(
      session: session,
      node: node,
      siblings: siblings,
      fallbackCandidates: fallbackCandidates,
    );
  }

  /// Selects a genuinely reachable and fast server using bounded parallel
  /// probes across diverse unlocked datacenters (with cached results +
  /// BestLocation API hint + automatic fallback DC).
  Future<bool> connectAutopilot() async {
    final session = ref.read(authProvider).session;
    if (session == null || controller.isBusy) return false;
    final logger = ref.read(loggerProvider);
    final cache = ref.read(serverCacheProvider);
    final provider = ref.read(vpnProviderProvider);
    final store = ref.read(credentialStoreProvider);

    final servers = await ref.read(serversStateProvider.notifier).ensureLoaded();
    if (servers.where((n) => !n.locked).isEmpty) return false;

    // BestLocation API is strictly a hint with a tight 2.5s budget + 5m cache.
    int? apiBestDcId = cache.readCachedBestDcId(session: session);
    if (apiBestDcId == null) {
      try {
        final best = await provider
            .fetchBestLocation(session)
            .timeout(const Duration(milliseconds: 2500));
        if (best != null && best.dcId > 0) {
          apiBestDcId = best.dcId;
          unawaited(cache.writeCachedBestDcId(best.dcId, session: session));
        }
      } catch (_) {}
    }

    final existingLatency = ref.read(latencyProvider).byHost;
    final shortlist = buildAutopilotShortlist(
      servers: servers,
      latencyByHost: existingLatency,
      apiBestDcId: apiBestDcId,
      lastConnectedDcId: cache.readLastConnectedDcId(session: session),
      maxCandidates: 6,
    );
    if (shortlist.isEmpty) return false;

    // Probe unmeasured/stale shortlist representatives in parallel (zero TUN).
    final toProbe = <String>[];
    for (final group in shortlist) {
      final host = group.first.hostname;
      if (!(existingLatency[host]?.isFresh() ?? false)) {
        toProbe.add(host);
      }
    }
    Map<String, HostLatencyEntry> mergedLatency = existingLatency;
    if (toProbe.isNotEmpty) {
      try {
        var creds = await store.readProxyCredentials() ??
            await provider.fetchProxyCredentials(session);
        logger.info('autopilot probing ${toProbe.length} candidate location(s)');
        var measured = await ref.read(latencyProberProvider).probeHosts(
              hosts: toProbe,
              credentials: creds,
              timeoutMs: 3200,
              concurrency: 6,
            );
        if (measured.isNotEmpty && measured.every((e) => e.state == HostLatencyState.authError)) {
          logger.warn('autopilot probe returned 407; refreshing credentials once');
          creds = await provider.fetchProxyCredentials(session);
          measured = await ref.read(latencyProberProvider).probeHosts(
                hosts: toProbe,
                credentials: creds,
                timeoutMs: 3200,
                concurrency: 6,
              );
        }
        if (measured.isNotEmpty) {
          ref.read(latencyProvider.notifier).recordEntries(measured);
          mergedLatency = <String, HostLatencyEntry>{
            ...existingLatency,
            for (final e in measured) e.host: e,
          };
        }
      } on AppError catch (err) {
        if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
          unawaited(ref.read(authProvider.notifier).handleFatalSessionError(err));
          return false;
        }
      } catch (_) {}
    }

    final ranked = rankAutopilotCandidates(
      shortlist: shortlist,
      latencyByHost: mergedLatency,
    );
    if (ranked.isEmpty) return false;

    final primary = ranked.first;
    final fallbacks = ranked
        .skip(1)
        .take(1)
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
    return state.state == TunnelState.connected;
  }

  Future<void> disconnect() => controller.disconnect();

  Future<void> reset() => controller.reset();

  Future<ProbeResult?> probeNow({bool detailed = true}) =>
      controller.probeNow(detailed: detailed);
}

final tunnelProvider = NotifierProvider<TunnelNotifier, TunnelSnapshot>(
  TunnelNotifier.new,
);
