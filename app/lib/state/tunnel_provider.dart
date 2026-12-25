import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/connection_state.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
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

class TunnelNotifier extends Notifier<TunnelSnapshot> {
  late TunnelController controller;
  bool _disposed = false;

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
      logger: ref.watch(loggerProvider),
    );
    controller.onChanged = () {
      if (_disposed) return;
      final snap = controller.snapshot;
      if (snap.state == TunnelState.connected && snap.node != null) {
        unawaited(ref.read(serverCacheProvider).writeLastConnectedDcId(snap.node!.dcId));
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

    List<ServerNode> servers;
    try {
      servers = await ref.read(serversProvider.future);
    } catch (_) {
      servers = cache.readServers(session, allowStale: true) ?? const <ServerNode>[];
    }
    if (servers.where((n) => !n.locked).isEmpty) return false;

    // BestLocation API is strictly a hint with a tight 2.5s budget + 5m cache.
    int? apiBestDcId = cache.readCachedBestDcId();
    if (apiBestDcId == null) {
      try {
        final best = await provider
            .fetchBestLocation(session)
            .timeout(const Duration(milliseconds: 2500));
        if (best != null && best.dcId > 0) {
          apiBestDcId = best.dcId;
          unawaited(cache.writeCachedBestDcId(best.dcId));
        }
      } catch (_) {}
    }

    final existingLatency = ref.read(latencyProvider).byHost;
    final shortlist = buildAutopilotShortlist(
      servers: servers,
      latencyByHost: existingLatency,
      apiBestDcId: apiBestDcId,
      lastConnectedDcId: cache.readLastConnectedDcId(),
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
        final creds = await store.readProxyCredentials() ??
            await provider.fetchProxyCredentials(session);
        logger.info('autopilot probing ${toProbe.length} candidate location(s)');
        final measured = await ref.read(latencyProberProvider).probeHosts(
              hosts: toProbe,
              credentials: creds,
              timeoutMs: 3200,
              concurrency: 6,
            );
        if (measured.isNotEmpty) {
          ref.read(latencyProvider.notifier).recordEntries(measured);
          mergedLatency = <String, HostLatencyEntry>{
            ...existingLatency,
            for (final e in measured) e.host: e,
          };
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

/// Cached server list for the signed-in session (6h TTL, instant load when
/// available, refreshes automatically when account flags change or invalidated).
final serversProvider = FutureProvider<List<ServerNode>>((ref) async {
  final session = ref.watch(authProvider.select((s) => s.session));
  if (session == null) return const <ServerNode>[];
  final cache = ref.watch(serverCacheProvider);
  final fresh = cache.readServers(session);
  if (fresh != null && fresh.isNotEmpty) {
    return fresh;
  }
  final provider = ref.watch(vpnProviderProvider);
  try {
    final nodes = await provider.fetchServers(session);
    if (nodes.isNotEmpty) {
      unawaited(cache.writeServers(session, nodes));
    }
    return nodes;
  } catch (err) {
    final stale = cache.readServers(session, allowStale: true);
    if (stale != null && stale.isNotEmpty) return stale;
    rethrow;
  }
});
