import '../core/domain/server_node.dart';
import 'latency_service.dart';

/// A ranked datacenter candidate ready for fast connection or bounded fallback.
class AutopilotCandidate {
  const AutopilotCandidate({
    required this.primary,
    required this.siblings,
    this.latencyMs,
  });

  final ServerNode primary;
  final List<ServerNode> siblings;
  final int? latencyMs;
}

/// Builds a compact, diverse shortlist of unlocked datacenters to probe for
/// Autopilot / Best Location (never relying solely on Windscribe's
/// BestLocation API).
///
/// Shortlist order (deduped by `dcId`, capped at [maxCandidates]):
/// 1. Previously measured fast reachable DCs (ascending RTT)
/// 2. Last connected DC (if still unlocked)
/// 3. Windscribe `BestLocation` API DC (if provided & unlocked)
/// 4. Diverse healthy unlocked DCs across distinct countries
List<List<ServerNode>> buildAutopilotShortlist({
  required List<ServerNode> servers,
  required Map<String, HostLatencyEntry> latencyByHost,
  int? apiBestDcId,
  int? lastConnectedDcId,
  Set<int> excludeDcIds = const <int>{},
  Map<int, DateTime> dcCooldowns = const <int, DateTime>{},
  DateTime? now,
  int? expectedPort,
  List<int> Function(ServerNode node)? portsForNode,
  int maxCandidates = 6,
}) {
  final current = now ?? DateTime.now();
  final unlockedByDc = <int, List<ServerNode>>{};
  for (final node in servers) {
    if (node.locked) continue;
    if (excludeDcIds.contains(node.dcId)) continue;
    unlockedByDc.putIfAbsent(node.dcId, () => <ServerNode>[]).add(node);
  }
  if (unlockedByDc.isEmpty) return const <List<ServerNode>>[];

  bool isCoolingDown(int dcId) {
    final until = dcCooldowns[dcId];
    return until != null && current.isBefore(until);
  }

  // Prefer non-cooldown DCs; fall back to cooling DCs only if every unlocked
  // datacenter is cooling down.
  final nonCooling = <int, List<ServerNode>>{
    for (final e in unlockedByDc.entries)
      if (!isCoolingDown(e.key)) e.key: e.value,
  };
  final pool = nonCooling.isNotEmpty ? nonCooling : unlockedByDc;

  final pickedIds = <int>{};
  final shortlist = <List<ServerNode>>[];

  void addDc(int? dcId) {
    if (dcId == null || shortlist.length >= maxCandidates || pickedIds.contains(dcId)) {
      return;
    }
    final nodes = pool[dcId];
    if (nodes != null && nodes.isNotEmpty) {
      pickedIds.add(dcId);
      shortlist.add(orderSiblingsByLatency(nodes, latencyByHost,
          expectedPort: expectedPort, now: current, portsForNode: portsForNode));
    }
  }

  // 1. Fresh measured reachable DCs ordered by ascending RTT.
  final measured = <({int dcId, int rtt})>[];
  for (final entry in pool.entries) {
    int? best;
    for (final node in entry.value) {
      final l = latencyByHost[node.hostname];
      if (l != null &&
          l.state == HostLatencyState.reachable &&
          hostLatencyFreshForNode(l, node,
              portsForNode: portsForNode, expectedPort: expectedPort, now: current) &&
          (l.rttMs ?? 0) > 0) {
        if (best == null || l.rttMs! < best) best = l.rttMs!;
      }
    }
    if (best != null) measured.add((dcId: entry.key, rtt: best));
  }
  measured.sort((a, b) => a.rtt.compareTo(b.rtt));
  for (final item in measured.take(3)) {
    addDc(item.dcId);
  }

  // 2. Last connected DC and 3. API BestLocation DC.
  addDc(lastConnectedDcId);
  addDc(apiBestDcId);

  // 4. Fill remaining slots with healthy DCs from distinct countries first.
  final seenCountries = shortlist.map((s) => s.first.countryCode).toSet();
  final remaining = pool.entries
      .where((e) => !pickedIds.contains(e.key))
      .toList()
    ..sort((a, b) {
      final maxHa = a.value.fold<int>(0, (m, n) => n.health > m ? n.health : m);
      final maxHb = b.value.fold<int>(0, (m, n) => n.health > m ? n.health : m);
      return maxHb.compareTo(maxHa);
    });

  for (final entry in remaining) {
    if (shortlist.length >= maxCandidates) break;
    final country = entry.value.first.countryCode;
    if (!seenCountries.contains(country)) {
      seenCountries.add(country);
      addDc(entry.key);
    }
  }
  for (final entry in remaining) {
    if (shortlist.length >= maxCandidates) break;
    addDc(entry.key);
  }
  return shortlist;
}

/// Converts measured latency entries into ordered [AutopilotCandidate]s,
/// preferring genuinely reachable DCs sorted by ascending RTT.
List<AutopilotCandidate> rankAutopilotCandidates({
  required List<List<ServerNode>> shortlist,
  required Map<String, HostLatencyEntry> latencyByHost,
  List<int> Function(ServerNode node)? portsForNode,
}) {
  final reachable = <AutopilotCandidate>[];
  final unknown = <AutopilotCandidate>[];
  for (final group in shortlist) {
    if (group.isEmpty) continue;
    final ordered = orderSiblingsByLatency(group, latencyByHost, portsForNode: portsForNode);
    if (ordered.isEmpty) continue;
    final top = ordered.first;
    final entry = latencyByHost[top.hostname];
    final freshForTop = hostLatencyFreshForNode(entry, top,
        portsForNode: portsForNode, rejectTimeout: true);
    if (freshForTop && entry!.state == HostLatencyState.reachable && (entry.rttMs ?? 0) > 0) {
      reachable.add(AutopilotCandidate(primary: top, siblings: ordered, latencyMs: entry.rttMs));
    } else if (entry == null || !freshForTop || entry.state == HostLatencyState.untested ||
        entry.state == HostLatencyState.measuring || entry.state == HostLatencyState.reachable) {
      unknown.add(AutopilotCandidate(primary: top, siblings: ordered));
    }
  }
  reachable.sort((a, b) => (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999));
  return <AutopilotCandidate>[...reachable, ...unknown];
}
