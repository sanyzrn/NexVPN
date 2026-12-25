import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/domain/server_node.dart';
import '../core/domain/vpn_provider.dart';

/// Persists non-secret server catalog metadata in SharedPreferences so app
/// startup and Autopilot never stall waiting on a cold API download.
/// Zero credentials or session hashes are ever stored here.
class ServerCatalogCache {
  ServerCatalogCache(this._prefs);

  static const _serversKey = 'cached_servers_v1';
  static const _serversMetaKey = 'cached_servers_meta_v1';
  static const _serversTsKey = 'cached_servers_ts_v1';
  static const _lastDcKey = 'last_connected_dc_v1';
  static const _bestDcKey = 'cached_best_dc_v1';
  static const _bestTsKey = 'cached_best_ts_v1';

  static const Duration serversTtl = Duration(hours: 6);
  static const Duration bestLocationTtl = Duration(minutes: 5);

  final SharedPreferences _prefs;

  String _metaFor(AuthSession session) {
    final alc = [...session.alc]..sort();
    return '${session.isPremium ? 1 : 0}|${session.locHash}|${alc.join(',')}';
  }

  List<ServerNode>? readServers(AuthSession session, {bool allowStale = false}) {
    final meta = _prefs.getString(_serversMetaKey);
    if (meta != _metaFor(session)) return null;
    if (!allowStale) {
      final ts = _prefs.getInt(_serversTsKey);
      if (ts == null) return null;
      final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
      if (age > serversTtl) return null;
    }
    final raw = _prefs.getString(_serversKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((m) => ServerNode(
                dcId: (m['dc_id'] as num?)?.toInt() ?? 0,
                city: (m['city'] ?? '').toString(),
                nick: (m['nick'] ?? '').toString(),
                countryCode: (m['cc'] ?? '').toString(),
                countryName: (m['cn'] ?? '').toString(),
                hostname: (m['host'] ?? '').toString(),
                weight: (m['w'] as num?)?.toInt() ?? 0,
                health: (m['h'] as num?)?.toInt() ?? 0,
                isPro: m['pro'] == true,
                locked: m['locked'] == true,
              ))
          .where((n) => n.hostname.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeServers(AuthSession session, List<ServerNode> nodes) async {
    final payload = nodes
        .map((n) => <String, dynamic>{
              'dc_id': n.dcId,
              'city': n.city,
              'nick': n.nick,
              'cc': n.countryCode,
              'cn': n.countryName,
              'host': n.hostname,
              'w': n.weight,
              'h': n.health,
              'pro': n.isPro,
              'locked': n.locked,
            })
        .toList(growable: false);
    await _prefs.setString(_serversKey, jsonEncode(payload));
    await _prefs.setString(_serversMetaKey, _metaFor(session));
    await _prefs.setInt(_serversTsKey, DateTime.now().millisecondsSinceEpoch);
  }

  int? readLastConnectedDcId() => _prefs.getInt(_lastDcKey);

  Future<void> writeLastConnectedDcId(int dcId) async {
    await _prefs.setInt(_lastDcKey, dcId);
  }

  int? readCachedBestDcId() {
    final ts = _prefs.getInt(_bestTsKey);
    if (ts == null) return null;
    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
    if (age > bestLocationTtl) return null;
    return _prefs.getInt(_bestDcKey);
  }

  Future<void> writeCachedBestDcId(int dcId) async {
    await _prefs.setInt(_bestDcKey, dcId);
    await _prefs.setInt(_bestTsKey, DateTime.now().millisecondsSinceEpoch);
  }

  Future<void> clear() async {
    await _prefs.remove(_serversKey);
    await _prefs.remove(_serversMetaKey);
    await _prefs.remove(_serversTsKey);
    await _prefs.remove(_bestDcKey);
    await _prefs.remove(_bestTsKey);
  }
}
