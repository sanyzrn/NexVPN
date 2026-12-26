import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';
import 'firefox_constants.dart';

class FirefoxLoginResponse {
  const FirefoxLoginResponse({
    required this.sessionToken,
    required this.uid,
    required this.verified,
    required this.email,
    this.verificationMethod,
    this.verificationReason,
  });

  final String sessionToken;
  final String uid;
  final bool verified;
  final String email;
  final String? verificationMethod;
  final String? verificationReason;

  static FirefoxLoginResponse fromJson(Map<String, dynamic> json, {required String fallbackEmail}) {
    return FirefoxLoginResponse(
      sessionToken: (json['sessionToken'] ?? '').toString(),
      uid: (json['uid'] ?? '').toString(),
      verified: json['verified'] == true,
      email: (json['email'] ?? fallbackEmail).toString(),
      verificationMethod: json['verificationMethod']?.toString(),
      verificationReason: json['verificationReason']?.toString(),
    );
  }
}

class FirefoxOAuthTokens {
  const FirefoxOAuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
  });

  final String accessToken;
  final String? refreshToken;
  final int expiresIn;

  static FirefoxOAuthTokens fromJson(Map<String, dynamic> json, {String? fallbackRefreshToken}) {
    final access = (json['access_token'] ?? '').toString();
    if (access.isEmpty) {
      throw const FormatException('missing access token');
    }
    final refresh = (json['refresh_token'] ?? fallbackRefreshToken ?? '').toString();
    return FirefoxOAuthTokens(
      accessToken: access,
      refreshToken: refresh.isEmpty ? null : refresh,
      expiresIn: (json['expires_in'] as num?)?.toInt() ?? 0,
    );
  }
}

class GuardianStatus {
  const GuardianStatus({
    required this.subscribed,
    required this.uid,
    required this.maxBytes,
    required this.limitedBandwidth,
  });

  final bool subscribed;
  final String uid;
  final int maxBytes;
  final bool limitedBandwidth;

  static GuardianStatus fromJson(Map<String, dynamic> json) => GuardianStatus(
        subscribed: json['subscribed'] == true,
        uid: (json['uid'] ?? '').toString(),
        maxBytes: (json['maxBytes'] as num?)?.toInt() ?? 0,
        limitedBandwidth: json['limitedBandwidth'] == true,
      );
}

class FirefoxQuota {
  const FirefoxQuota({
    this.limitBytes,
    this.remainingBytes,
    this.unlimited = false,
    this.reset,
  });

  final int? limitBytes;
  final int? remainingBytes;
  final bool unlimited;
  final String? reset;
}

class GuardianToken {
  const GuardianToken({required this.token, required this.quota});

  final String token;
  final FirefoxQuota quota;
}

class FirefoxServerProtocol {
  const FirefoxServerProtocol({this.host = '', this.port = 0});
  final String host;
  final int port;
}

class FirefoxServerEntry {
  const FirefoxServerEntry({
    required this.hostname,
    required this.port,
    required this.quarantined,
    this.connect,
  });

  final String hostname;
  final int port;
  final bool quarantined;
  final FirefoxServerProtocol? connect;

  String get effectiveHostname => connect != null && connect!.host.isNotEmpty ? connect!.host : hostname;
  int get effectivePort => connect != null && connect!.port > 0 ? connect!.port : port;

  static FirefoxServerEntry? fromJson(Map<String, dynamic> json) {
    final host = (json['hostname'] ?? json['host'] ?? '').toString().trim().toLowerCase();
    if (!_isSafeHostname(host)) return null;
    final port = (json['port'] as num?)?.toInt() ?? FirefoxConstants.fallbackPort;
    return FirefoxServerEntry(
      hostname: host,
      port: port > 0 ? port : FirefoxConstants.fallbackPort,
      quarantined: json['quarantined'] == true,
      connect: _parseConnect(json['protocols']),
    );
  }

  static FirefoxServerProtocol? _parseConnect(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map) {
      final connect = raw['connect'];
      if (connect is Map) return _protocolFromMap(connect);
      if (connect is List) {
        for (final item in connect) {
          if (item is Map) return _protocolFromMap(item);
        }
      }
      if (connect == true) return _protocolFromMap(raw);
      for (final key in raw.keys) {
        final name = key.toString().toLowerCase();
        if (name.contains('connect')) {
          final value = raw[key];
          if (value is Map) return _protocolFromMap(value);
          if (value is List) {
            for (final item in value) {
              if (item is Map) return _protocolFromMap(item);
            }
          }
        }
      }
      final name = (raw['name'] ?? raw['protocol'] ?? raw['type'] ?? '').toString().toLowerCase();
      if (name.contains('connect')) return _protocolFromMap(raw);
      return null;
    }
    if (raw is List) {
      for (final item in raw) {
        if (item is String && item.toLowerCase().contains('connect')) {
          return const FirefoxServerProtocol();
        }
        if (item is Map) {
          final protocol = _parseConnect(item);
          if (protocol != null) return protocol;
        }
      }
    }
    return null;
  }

  static FirefoxServerProtocol _protocolFromMap(Map<dynamic, dynamic> map) {
    final host = (map['host'] ?? map['hostname'] ?? map['server'] ?? '').toString().trim().toLowerCase();
    final port = (map['port'] as num?)?.toInt() ?? 0;
    return FirefoxServerProtocol(host: host, port: port > 0 ? port : 0);
  }
}

class FirefoxCity {
  const FirefoxCity({required this.code, required this.name, required this.servers});

  final String code;
  final String name;
  final List<FirefoxServerEntry> servers;

  static FirefoxCity fromJson(Map<String, dynamic> json) {
    final rawServers = json['servers'];
    final servers = <FirefoxServerEntry>[];
    if (rawServers is List) {
      for (final raw in rawServers) {
        if (raw is! Map) continue;
        final server = FirefoxServerEntry.fromJson(Map<String, dynamic>.from(raw));
        if (server != null && !server.quarantined) servers.add(server);
      }
    }
    return FirefoxCity(
      code: (json['code'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      servers: servers,
    );
  }
}

class FirefoxServerRecord {
  const FirefoxServerRecord({
    required this.code,
    required this.name,
    required this.locked,
    required this.cities,
    this.filterExpression = '',
  });

  final String code;
  final String name;
  final bool locked;
  final List<FirefoxCity> cities;
  final String filterExpression;

  static FirefoxServerRecord fromJson(Map<String, dynamic> json) {
    final rawCities = json['cities'];
    final cities = <FirefoxCity>[];
    if (rawCities is List) {
      for (final raw in rawCities) {
        if (raw is! Map) continue;
        cities.add(FirefoxCity.fromJson(Map<String, dynamic>.from(raw)));
      }
    }
    return FirefoxServerRecord(
      code: (json['code'] ?? '').toString().trim().toUpperCase(),
      name: (json['name'] ?? '').toString().trim(),
      locked: json['locked'] == true,
      cities: cities,
      filterExpression: (json['filter_expression'] ?? '').toString(),
    );
  }
}

bool _isSafeHostname(String host) {
  if (host.isEmpty || host.length > 253 || host.contains('..')) return false;
  return RegExp(r'^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$').hasMatch(host);
}

/// Deterministic positive 31-bit id for a location, used for UI grouping.
int firefoxStableId(String input) {
  var hash = 2166136261;
  for (final codeUnit in input.codeUnits) {
    hash ^= codeUnit;
    hash = (hash * 16777619) & 0x7fffffff;
  }
  return hash == 0 ? 1 : hash;
}

class FirefoxServerList {
  const FirefoxServerList(this.records);

  final List<FirefoxServerRecord> records;

  static FirefoxServerList fromJson(Map<String, dynamic> json) {
    final raw = json['data'];
    final records = <FirefoxServerRecord>[];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is! Map) continue;
        records.add(FirefoxServerRecord.fromJson(Map<String, dynamic>.from(entry)));
      }
    }
    return FirefoxServerList(records);
  }

  /// Selects one record per country, skipping `REC` and the legacy catch-all
  /// record gated to Firefox versions older than 151.
  List<FirefoxServerRecord> get countryRecords {
    final byCode = <String, FirefoxServerRecord>{};
    for (final record in records) {
      if (record.code.isEmpty || record.code == 'REC') continue;
      if (record.filterExpression.contains('versionCompare') &&
          record.filterExpression.contains('< 0')) {
        continue;
      }
      final existing = byCode[record.code];
      if (existing == null) {
        byCode[record.code] = record;
      } else if (existing.filterExpression.isNotEmpty && record.filterExpression.isEmpty) {
        byCode[record.code] = record;
      }
    }
    final list = byCode.values.toList(growable: false)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<ServerNode> toNodes({required bool isPremium}) {
    final nodes = <ServerNode>[];
    for (final record in countryRecords) {
      final locked = record.locked && !isPremium;
      for (final city in record.cities) {
        if (city.servers.isEmpty) continue;
        final dcId = firefoxStableId('${record.code}:${city.code}');
        for (final server in city.servers) {
          final port = server.effectivePort;
          if (!FirefoxConstants.supportedPorts.contains(port)) continue;
          final host = server.effectiveHostname;
          if (!_isSafeHostname(host)) continue;
          nodes.add(ServerNode(
            dcId: dcId,
            city: city.name.isNotEmpty ? city.name : record.name,
            nick: (city.code.isNotEmpty ? city.code : record.code).toLowerCase(),
            countryCode: record.code,
            countryName: record.name.isNotEmpty ? record.name : record.code,
            hostname: host,
            weight: 10,
            health: 2,
            isPro: record.locked,
            locked: locked,
            port: port,
          ));
        }
      }
    }
    return nodes;
  }

  BestLocation? bestLocation() {
    for (final record in records) {
      if (record.code != 'REC') continue;
      for (final city in record.cities) {
        for (final server in city.servers) {
          final host = server.effectiveHostname;
          if (!_isSafeHostname(host)) continue;
          final port = server.effectivePort;
          if (!FirefoxConstants.supportedPorts.contains(port)) continue;
          return BestLocation(
            dcId: firefoxStableId('REC:${city.code}'),
            serverId: 0,
            hostname: host,
            cityName: city.name.isNotEmpty ? city.name : record.name,
            locationName: record.name,
            countryCode: 'REC',
            shortName: 'REC',
          );
        }
      }
    }
    return null;
  }
}
