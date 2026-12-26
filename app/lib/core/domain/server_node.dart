import 'dart:math';

/// One proxy host inside a Windscribe datacenter.
class ServerHost {
  const ServerHost({
    required this.hostname,
    required this.weight,
    required this.health,
  });

  final String hostname;
  final int weight;
  final int health;

  factory ServerHost.fromJson(Map<String, dynamic> json) => ServerHost(
        hostname: (json['hostname'] ?? '').toString(),
        weight: (json['weight'] as num?)?.toInt() ?? 0,
        health: (json['health'] as num?)?.toInt() ?? 0,
      );
}

/// A Windscribe datacenter (city) with its proxy hosts.
class ServerDataCenter {
  const ServerDataCenter({
    required this.id,
    required this.city,
    required this.nick,
    required this.isPro,
    required this.health,
    required this.hosts,
  });

  final int id;
  final String city;
  final String nick;
  final bool isPro;
  final int health;
  final List<ServerHost> hosts;

  factory ServerDataCenter.fromJson(Map<String, dynamic> json) {
    final rawHosts = (json['hosts'] as List?) ?? const [];
    return ServerDataCenter(
      id: (json['id'] as num?)?.toInt() ?? 0,
      city: (json['city'] ?? '').toString(),
      nick: (json['nick'] ?? '').toString(),
      isPro: ((json['pro'] as num?)?.toInt() ?? 0) == 1,
      health: (json['health'] as num?)?.toInt() ?? 0,
      hosts: rawHosts
          .whereType<Map>()
          .map((h) => ServerHost.fromJson(Map<String, dynamic>.from(h)))
          .where((h) => h.hostname.isNotEmpty)
          .toList(growable: false),
    );
  }
}

/// A country grouping of datacenters from the Windscribe server list.
class ServerLocation {
  const ServerLocation({
    required this.countryCode,
    required this.name,
    required this.shortName,
    required this.status,
    required this.premiumOnly,
    required this.dataCenters,
  });

  final String countryCode;
  final String name;
  final String shortName;
  final int status;
  final bool premiumOnly;
  final List<ServerDataCenter> dataCenters;
}

/// A concrete selectable proxy node (one host in one datacenter).
class ServerNode {
  const ServerNode({
    required this.dcId,
    required this.city,
    required this.nick,
    required this.countryCode,
    required this.countryName,
    required this.hostname,
    required this.weight,
    required this.health,
    required this.isPro,
    required this.locked,
    this.port = 0,
  });

  final int dcId;
  final String city;
  final String nick;
  final String countryCode;
  final String countryName;
  final String hostname;
  final int weight;
  final int health;
  final bool isPro;

  /// True when the account cannot use this node (Free account + Pro node).
  final bool locked;

  /// Provider-defined proxy port. 0 means the provider default applies.
  final int port;

  String get id => '$dcId/$hostname';

  ServerNode copyWith({bool? locked, int? port}) => ServerNode(
        dcId: dcId,
        city: city,
        nick: nick,
        countryCode: countryCode,
        countryName: countryName,
        hostname: hostname,
        weight: weight,
        health: health,
        isPro: isPro,
        locked: locked ?? this.locked,
        port: port ?? this.port,
      );
}

/// Selects a proxy host from a datacenter, favoring healthy hosts and
/// higher weight. Sibling hosts stay available as failover candidates.
ServerHost selectWeightedHost(List<ServerHost> hosts, {Random? random}) {
  if (hosts.isEmpty) {
    throw ArgumentError('hosts must not be empty');
  }
  final rng = random ?? Random();
  final hasHealthy = hosts.any((host) => host.health > 0);
  final weights = hosts.map((host) {
    final weight = host.weight > 0 ? host.weight : 1;
    if (hasHealthy) {
      return host.health > 0 ? weight * host.health : 0;
    }
    return weight;
  }).toList(growable: false);
  final total = weights.fold<int>(0, (a, b) => a + b);
  if (total <= 0) return hosts.first;
  var roll = rng.nextInt(total);
  for (var i = 0; i < hosts.length; i++) {
    roll -= weights[i];
    if (roll < 0) return hosts[i];
  }
  return hosts.last;
}

/// Server list with helper functions for building selectable nodes.
class ServerList {
  const ServerList(this.locations);

  final List<ServerLocation> locations;

  /// Flattens locations into selectable nodes. Disabled locations
  /// (`status != 1`) and datacenters without hosts are dropped.
  List<ServerNode> toNodes({
    required bool isPremium,
    required String locHash,
    required List<String> allowList,
  }) {
    final allowed = allowList.map((e) => e.toLowerCase()).toSet();
    final nodes = <ServerNode>[];
    for (final location in locations) {
      if (location.status != 1) continue;
      for (final dc in location.dataCenters) {
        if (dc.hosts.isEmpty) continue;
        // Pro datacenters stay visible but locked for free accounts unless
        // the account allow-list (alc) explicitly includes them.
        final proLocked = dc.isPro &&
            !isPremium &&
            !allowed.contains(location.countryCode.toLowerCase()) &&
            !allowed.contains(dc.nick.toLowerCase()) &&
            !allowed.contains(dc.city.toLowerCase());
        for (final host in dc.hosts) {
          nodes.add(ServerNode(
            dcId: dc.id,
            city: dc.city,
            nick: dc.nick,
            countryCode: location.countryCode,
            countryName: location.name,
            hostname: host.hostname,
            weight: host.weight,
            health: host.health,
            isPro: dc.isPro,
            locked: proLocked,
          ));
        }
      }
    }
    return nodes;
  }
}
