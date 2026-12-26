import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../engine/latency_service.dart';
import 'auth_controller.dart';
import 'providers.dart';
import 'settings_controller.dart';
import 'tunnel_provider.dart';

class LatencyState {
  const LatencyState({
    this.byHost = const <String, HostLatencyEntry>{},
    this.sweeping = false,
    this.completed = 0,
    this.total = 0,
    this.sortByLatency = false,
  });

  final Map<String, HostLatencyEntry> byHost;
  final bool sweeping;
  final int completed;
  final int total;
  final bool sortByLatency;

  LatencyState copyWith({
    Map<String, HostLatencyEntry>? byHost,
    bool? sweeping,
    int? completed,
    int? total,
    bool? sortByLatency,
  }) =>
      LatencyState(
        byHost: byHost ?? this.byHost,
        sweeping: sweeping ?? this.sweeping,
        completed: completed ?? this.completed,
        total: total ?? this.total,
        sortByLatency: sortByLatency ?? this.sortByLatency,
      );

  /// Returns the best representative latency entry for a datacenter's nodes.
  HostLatencyEntry? dcEntry(List<ServerNode> dcNodes) {
    HostLatencyEntry? bestReachable;
    HostLatencyEntry? measuring;
    HostLatencyEntry? unreachable;
    for (final node in dcNodes) {
      final e = byHost[node.hostname];
      if (node.locked || e == null || (e.state != HostLatencyState.measuring && !e.isFresh())) continue;
      if (e.state == HostLatencyState.reachable && (e.rttMs ?? 0) > 0) {
        if (bestReachable == null || e.rttMs! < bestReachable.rttMs!) {
          bestReachable = e;
        }
      } else if (e.state == HostLatencyState.measuring) {
        measuring ??= e;
      } else if (e.state == HostLatencyState.unreachable || e.state == HostLatencyState.authError) {
        unreachable ??= e;
      }
    }
    return bestReachable ?? measuring ?? unreachable;
  }

  /// Returns a sort key tuple rank so measured DCs sort ascending first,
  /// followed by measuring, untested, and unreachable last.
  int dcSortRank(List<ServerNode> dcNodes) {
    final e = dcEntry(dcNodes);
    if (e == null || e.state == HostLatencyState.untested) return 2;
    return switch (e.state) {
      HostLatencyState.reachable => 0,
      HostLatencyState.measuring => 1,
      HostLatencyState.untested => 2,
      HostLatencyState.unreachable || HostLatencyState.authError => 3,
    };
  }

  int dcSortRtt(List<ServerNode> dcNodes) => dcEntry(dcNodes)?.rttMs ?? 999999;

  HostLatencyEntry? countryBestEntry(Map<int, List<ServerNode>> dcs) {
    HostLatencyEntry? best;
    for (final list in dcs.values) {
      final e = dcEntry(list);
      if (e != null && e.state == HostLatencyState.reachable && (e.rttMs ?? 0) > 0) {
        if (best == null || e.rttMs! < best.rttMs!) best = e;
      }
    }
    if (best != null) return best;
    for (final list in dcs.values) {
      final e = dcEntry(list);
      if (e != null && e.state == HostLatencyState.measuring) return e;
    }
    return null;
  }
}

class LatencyNotifier extends Notifier<LatencyState> {
  int _sweepGen = 0;
  bool _disposed = false;

  @override
  LatencyState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _sweepGen++;
    });
    return const LatencyState();
  }

  void recordEntries(List<HostLatencyEntry> entries) {
    if (_disposed || entries.isEmpty) return;
    final next = Map<String, HostLatencyEntry>.from(state.byHost);
    for (final e in entries) {
      if (e.host.isNotEmpty) next[e.host] = e;
    }
    state = state.copyWith(byHost: next);
  }

  void toggleSortByLatency() {
    state = state.copyWith(sortByLatency: !state.sortByLatency);
  }

  void cancelSweep() {
    _sweepGen++;
    if (!_disposed && state.sweeping) {
      state = state.copyWith(sweeping: false, byHost: {
        for (final e in state.byHost.entries)
          if (e.value.state != HostLatencyState.measuring) e.key: e.value,
      });
    }
  }

  void markAllStale() {
    _sweepGen++;
    if (!_disposed) state = LatencyState(sortByLatency: state.sortByLatency);
  }

  /// Clears all latency measurements (used on sign-out).
  void clear() {
    _sweepGen++;
    if (!_disposed) {
      state = const LatencyState();
    }
  }

  /// Measures one representative healthy host per unlocked datacenter with
  /// bounded concurrency (zero TUN, zero route edits). Streams results live
  /// as each datacenter completes.
  Future<void> measureDatacenters(
    List<ServerNode> servers, {
    bool force = false,
  }) async {
    final session = ref.read(authProvider).session;
    if (session == null) return;
    final unlockedByDc = <int, List<ServerNode>>{};
    for (final n in servers) {
      if (!n.locked) unlockedByDc.putIfAbsent(n.dcId, () => <ServerNode>[]).add(n);
    }
    if (unlockedByDc.isEmpty) return;

    final ports = ref.read(settingsProvider).proxyPortMode.candidatePorts();
    final primaryPort = ports.first;
    final excludeTunIp = ref.read(tunnelProvider).tunAddress;

    final targets = <String>[];
    for (final group in unlockedByDc.values) {
      final ordered = orderSiblingsByLatency(group, state.byHost, expectedPort: primaryPort);
      final host = ordered.first.hostname;
      final existing = state.byHost[host];
      if (!force && existing != null && existing.isFresh(expectedPort: primaryPort)) continue;
      targets.add(host);
    }
    if (targets.isEmpty) return;

    final gen = ++_sweepGen;
    ProxyCredentials? creds;
    final store = ref.read(credentialStoreProvider);
    final provider = ref.read(vpnProviderProvider);
    try {
      creds = await store.readProxyCredentials() ?? await provider.fetchProxyCredentials(session);
    } catch (_) {
      return;
    }
    if (_disposed || gen != _sweepGen) return;

    final nextMap = Map<String, HostLatencyEntry>.from(state.byHost);
    for (final host in targets) {
      nextMap[host] = HostLatencyEntry(host: host, state: HostLatencyState.measuring, port: primaryPort);
    }
    state = state.copyWith(
      byHost: nextMap,
      sweeping: true,
      completed: 0,
      total: targets.length,
    );

    final prober = ref.read(latencyProberProvider);
    var done = 0;
    final retryAltTargets = <String>[];
    try {
      await prober.probeHosts(
        hosts: targets,
        credentials: creds,
        port: primaryPort,
        timeoutMs: 4500,
        concurrency: 6,
        excludeTunIp: excludeTunIp,
        isCancelled: () => _disposed || gen != _sweepGen,
        onResult: (entry) {
          if (_disposed || gen != _sweepGen) return;
          if (ports.length > 1 &&
              entry.state == HostLatencyState.unreachable &&
              entry.status != ProbeStatus.dnsError && entry.status != ProbeStatus.tlsError) {
            retryAltTargets.add(entry.host);
          }
          done++;
          final updated = Map<String, HostLatencyEntry>.from(state.byHost)
            ..[entry.host] = entry;
          state = state.copyWith(
            byHost: updated,
            completed: done,
            sweeping: true,
          );
        },
      );
      // In Auto port mode, re-check non-DNS failures on the alternate verified port (9443/443).
      if (ports.length > 1 && retryAltTargets.isNotEmpty && !_disposed && gen == _sweepGen) {
        await prober.probeHosts(
          hosts: retryAltTargets,
          credentials: creds,
          port: ports[1],
          timeoutMs: 4500,
          concurrency: 6,
          excludeTunIp: excludeTunIp,
          isCancelled: () => _disposed || gen != _sweepGen,
          onResult: (entry) {
            if (_disposed || gen != _sweepGen) return;
            if (entry.state == HostLatencyState.reachable) {
              final updated = Map<String, HostLatencyEntry>.from(state.byHost)
                ..[entry.host] = entry;
              state = state.copyWith(byHost: updated);
            }
          },
        );
      }
    } finally {
      if (!_disposed && gen == _sweepGen) {
        state = state.copyWith(sweeping: false, byHost: {
        for (final e in state.byHost.entries)
          if (e.value.state != HostLatencyState.measuring) e.key: e.value,
      });
      }
    }
  }
}

final latencyProvider = NotifierProvider<LatencyNotifier, LatencyState>(
  LatencyNotifier.new,
);
