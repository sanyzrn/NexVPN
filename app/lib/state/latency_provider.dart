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
  LatencyNotifier({this.secondary = false});
  final bool secondary;

  int _sweepGen = 0;
  bool _disposed = false;

  @override
  LatencyState build() {
    ref.watch(activeProviderIdProvider);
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
    final session = ref.read(secondary ? otherAuthProvider : authProvider).session;
    if (session == null || !session.isActive) return;
    final provider = ref.read(secondary ? otherVpnProvider : vpnProviderProvider);
    final portMode = ref.read(settingsProvider).proxyPortMode;

    final unlockedByDc = <int, List<ServerNode>>{};
    for (final n in servers) {
      if (!n.locked) unlockedByDc.putIfAbsent(n.dcId, () => <ServerNode>[]).add(n);
    }
    if (unlockedByDc.isEmpty) return;

    final excludeTunIp = ref.read(tunnelProvider).tunAddress;
    final targets = <({String host, int port, List<int> ports})>[];
    for (final group in unlockedByDc.values) {
      // Group each datacenter by node port, then pick one representative per
      // port. Mixed-port server lists must never probe a 443 node on 2499 or
      // skip a port because another port's node looked faster.
      final byNodePort = <int, List<ServerNode>>{};
      for (final node in group) {
        final nodePorts = provider.candidatePorts(portMode: portMode, node: node);
        if (nodePorts.isEmpty) continue;
        byNodePort.putIfAbsent(nodePorts.first, () => <ServerNode>[]).add(node);
      }
      for (final portEntry in byNodePort.entries) {
        final primaryPort = portEntry.key;
        final ordered = orderSiblingsByLatency(
          portEntry.value,
          state.byHost,
          expectedPort: primaryPort,
        );
        if (ordered.isEmpty) continue;
        final representative = ordered.first;
        final nodePorts = provider.candidatePorts(portMode: portMode, node: representative);
        if (nodePorts.isEmpty || !nodePorts.contains(primaryPort)) continue;
        final host = representative.hostname;
        final existing = state.byHost[host];
        if (!force && existing != null && existing.isFresh(expectedPort: primaryPort)) continue;
        targets.add((host: host, port: primaryPort, ports: nodePorts));
      }
    }
    if (targets.isEmpty) return;

    final gen = ++_sweepGen;
    ProxyCredentials? creds;
    final store = ref.read(credentialStoreProvider);
    try {
      final cached = await store.readProxyCredentials(provider: session.providerId);
      if (cached != null && proxyCredentialsUsable(cached)) {
        creds = cached;
      } else {
        try {
          creds = await provider.fetchProxyCredentials(session);
        } catch (_) {
          return;
        }
      }
    } catch (_) {
      return;
    }
    if (creds == null) return;
    if (_disposed || gen != _sweepGen) return;

    final nextMap = Map<String, HostLatencyEntry>.from(state.byHost);
    for (final target in targets) {
      nextMap[target.host] = HostLatencyEntry(
        host: target.host,
        state: HostLatencyState.measuring,
        port: target.port,
      );
    }
    state = state.copyWith(
      byHost: nextMap,
      sweeping: true,
      completed: 0,
      total: targets.length,
    );

    final prober = ref.read(latencyProberProvider);
    var done = 0;
    final authHostsByPort = <int, List<String>>{};
    try {
      final byPort = <int, List<({String host, int port, List<int> ports})>>{};
      for (final target in targets) {
        byPort.putIfAbsent(target.port, () => []).add(target);
      }
      for (final entry in byPort.entries) {
        if (_disposed || gen != _sweepGen) break;
        final port = entry.key;
        final group = entry.value;
        final retryAltHostsByPort = <int, List<String>>{};
        final altPortByHost = <String, int>{
          for (final target in group)
            if (target.ports.length > 1) target.host: target.ports[1],
        };
        await prober.probeHosts(
          hosts: group.map((t) => t.host).toList(growable: false),
          credentials: creds,
          port: port,
          timeoutMs: 4500,
          concurrency: 6,
          excludeTunIp: excludeTunIp,
          isCancelled: () => _disposed || gen != _sweepGen,
          onResult: (latency) {
            if (_disposed || gen != _sweepGen) return;
            if (latency.state == HostLatencyState.authError) {
              authHostsByPort.putIfAbsent(port, () => <String>[]).add(latency.host);
            }
            final altPort = altPortByHost[latency.host];
            if (altPort != null &&
                latency.state == HostLatencyState.unreachable &&
                latency.status != ProbeStatus.dnsError &&
                latency.status != ProbeStatus.tlsError) {
              retryAltHostsByPort.putIfAbsent(altPort, () => <String>[]).add(latency.host);
            }
            done++;
            final updated = Map<String, HostLatencyEntry>.from(state.byHost)
              ..[latency.host] = latency;
            state = state.copyWith(
              byHost: updated,
              completed: done,
              sweeping: true,
            );
          },
        );
        // In Windscribe Auto mode, re-check non-DNS/TLS failures on the
        // alternate verified port (9443/443). Each host is retried only on its
        // own alternate port; Firefox uses each server's list port.
        for (final retry in retryAltHostsByPort.entries) {
          if (_disposed || gen != _sweepGen) break;
          await prober.probeHosts(
            hosts: retry.value,
            credentials: creds,
            port: retry.key,
            timeoutMs: 4500,
            concurrency: 6,
            excludeTunIp: excludeTunIp,
            isCancelled: () => _disposed || gen != _sweepGen,
            onResult: (latency) {
              if (_disposed || gen != _sweepGen) return;
              if (latency.state == HostLatencyState.reachable) {
                final updated = Map<String, HostLatencyEntry>.from(state.byHost)
                  ..[latency.host] = latency;
                state = state.copyWith(byHost: updated);
              }
            },
          );
        }
      }
      // If every credential probe on a port hit 407 (for example an expired
      // Firefox ProxyPass JWT), refresh credentials once and re-probe those
      // hosts on their original ports.
      if (authHostsByPort.isNotEmpty && !_disposed && gen == _sweepGen) {
        try {
          final fresh = await provider.fetchProxyCredentials(session);
          if (!_disposed && gen == _sweepGen) {
            for (final retry in authHostsByPort.entries) {
              await prober.probeHosts(
                hosts: retry.value,
                credentials: fresh,
                port: retry.key,
                timeoutMs: 4500,
                concurrency: 6,
                excludeTunIp: excludeTunIp,
                isCancelled: () => _disposed || gen != _sweepGen,
                onResult: (latency) {
                  if (_disposed || gen != _sweepGen) return;
                  if (latency.state == HostLatencyState.reachable || latency.state == HostLatencyState.unreachable) {
                    final updated = Map<String, HostLatencyEntry>.from(state.byHost)
                      ..[latency.host] = latency;
                    state = state.copyWith(byHost: updated);
                  }
                },
              );
              if (_disposed || gen != _sweepGen) break;
            }
          }
        } catch (_) {}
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

final otherLatencyProvider = NotifierProvider<LatencyNotifier, LatencyState>(() => LatencyNotifier(secondary: true));
