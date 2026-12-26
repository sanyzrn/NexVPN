import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/provider_metadata.dart';
import '../core/domain/server_node.dart';
import '../engine/latency_service.dart';
import 'auth_controller.dart';
import 'latency_provider.dart';
import 'providers.dart';
import 'settings_controller.dart';
import 'tunnel_provider.dart';

// Namespaced display IDs are never passed to a provider, its cache or the engine.
int locationId(VpnProviderId service, int dc) =>
    dc * VpnProviderId.values.length + service.index;

class CatalogEntry {
  CatalogEntry(this.service, this.account, this.node);
  final VpnProviderId service;
  final String account;
  final ServerNode node;
  int get id => locationId(service, node.dcId);
  String get favoriteKey => '${service.storageId}/$account/${node.dcId}';
  String get label =>
      service == VpnProviderId.windscribe ? 'Windscribe' : 'Firefox';
  late final ServerNode display = ServerNode(
    dcId: id,
    city: node.city,
    nick: node.nick.isEmpty ? label : '$label · ${node.nick}',
    countryCode: node.countryCode,
    countryName: node.countryName,
    hostname: node.hostname,
    weight: node.weight,
    health: node.health,
    isPro: node.isPro,
    locked: node.locked,
    port: node.port,
  );
}

final catalogProvider = Provider<List<CatalogEntry>>((ref) {
  final result = <CatalogEntry>[];
  for (final secondary in [false, true]) {
    final session = ref
        .watch(secondary ? otherAuthProvider : authProvider)
        .session;
    final nodes = ref
        .watch(secondary ? otherServersProvider : serversStateProvider)
        .nodes;
    if (session == null || !session.isActive) continue;
    final service = ref.watch(
      secondary ? otherVpnProvider : vpnProviderProvider,
    );
    if (session.providerId != service.providerId) continue;
    final key = session.accountKey;
    for (final n in nodes) {
      if (!n.locked) result.add(CatalogEntry(service.providerId, key, n));
    }
  }
  return result;
});

final combinedLatencyProvider = Provider<LatencyState>((ref) {
  final first = ref.watch(latencyProvider);
  final other = ref.watch(otherLatencyProvider);
  return first.copyWith(
    byHost: {...other.byHost, ...first.byHost},
    sweeping: first.sweeping || other.sweeping,
    total: first.total + other.total,
    completed: first.completed + other.completed,
  );
});

typedef RankedServer = ({CatalogEntry entry, int ms});

RankedServer? rankServers(
  List<CatalogEntry> entries,
  HostLatencyEntry? Function(CatalogEntry) lookup,
) {
  RankedServer? best;
  for (final entry in entries) {
    final n = entry.node;
    if (n.health <= 0 || n.locked) continue;
    final e = lookup(entry);
    if (e == null ||
        e.state != HostLatencyState.reachable ||
        !e.isFresh(expectedPort: n.port > 0 ? n.port : null)) {
      continue;
    }
    final ms = e.rttMs;
    if (ms != null && ms > 0 && (best == null || ms < best.ms)) {
      best = (entry: entry, ms: ms);
    }
  }
  return best;
}

final fastestProvider = Provider<RankedServer?>((ref) => _rank(ref));
// Pass the active endpoint as input. The tunnel can query this ranking
// without the ranking subscribing back to the tunnel notifier.
final fasterAlternativeProvider = Provider.autoDispose.family<RankedServer?, (String?, int?)>((ref, path) {
  final best = _rank(ref, exclude: path.$1);
  if (best == null || best.ms >= (path.$2 ?? 0)) return null;
  return best;
});

RankedServer? _rank(Ref ref, {String? exclude}) {
  final active = ref.watch(vpnProviderProvider).providerId;
  final primary = ref.watch(latencyProvider);
  final secondary = ref.watch(otherLatencyProvider);
  final mode = ref.watch(settingsProvider.select((s) => s.proxyPortMode));
  final service = ref.watch(vpnProviderProvider);
  final other = ref.watch(otherVpnProvider);
  return rankServers(ref.watch(catalogProvider), (entry) {
    if (entry.node.hostname == exclude) return null;
    final local = entry.service == active;
    final sample = (local ? primary : secondary).byHost[entry.node.hostname];
    if (sample == null ||
        !(local ? service : other)
            .candidatePorts(portMode: mode, node: entry.node)
            .contains(sample.port)) {
      return null;
    }
    return sample;
  });
}

class Favorites extends Notifier<Set<String>> {
  static const key = 'favorite_locations_v1';
  @override
  Set<String> build() =>
      ref.watch(sharedPreferencesProvider).getStringList(key)?.toSet() ?? {};
  Future<void> toggle(String id) async {
    final before = state;
    final next = {...before};
    if (!next.remove(id)) next.add(id);
    state = next;
    try {
      if (await ref
          .read(sharedPreferencesProvider)
          .setStringList(key, next.toList())) {
        return;
      }
    } catch (_) {}
    if (ref.mounted && identical(state, next)) state = before;
  }
}

final favoritesProvider = NotifierProvider<Favorites, Set<String>>(
  Favorites.new,
);
