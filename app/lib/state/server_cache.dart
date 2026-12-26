import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/domain/server_node.dart';
import '../core/domain/vpn_provider.dart';

/// Account-specific last-known-good server catalog cache entry.
class ServerCacheEntry {
  const ServerCacheEntry({
    required this.nodes,
    required this.cachedAt,
    required this.entitlementMeta,
    required this.isFresh,
  });

  final List<ServerNode> nodes;
  final DateTime cachedAt;
  final String entitlementMeta;
  final bool isFresh;
}

/// Persists non-secret, account-specific server catalog metadata in
/// SharedPreferences so app startup, offline restarts, network switches, and
/// Autopilot keep the last-known-good server list even when the API is
/// unreachable. Zero credentials or session hashes are ever stored here.
///
/// Cache keys are scoped by `session.accountKey` (a truncated SHA-256 of the
/// normalized username) so switching accounts never exposes another account's
/// catalog or entitlements.
class ServerCatalogCache {
  ServerCatalogCache(this._prefs, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  static const _serversPrefix = 'cached_servers_v2_';
  static const _serversMetaPrefix = 'cached_servers_meta_v2_';
  static const _serversTsPrefix = 'cached_servers_ts_v2_';
  static const _lastDcPrefix = 'last_connected_dc_v2_';
  static const _bestDcPrefix = 'cached_best_dc_v2_';
  static const _bestTsPrefix = 'cached_best_ts_v2_';

  // Legacy global v1 keys cleaned up on explicit sign-out so no stale global
  // list lingers from older installs.
  static const _legacyServersKey = 'cached_servers_v1';
  static const _legacyMetaKey = 'cached_servers_meta_v1';
  static const _legacyTsKey = 'cached_servers_ts_v1';
  static const _legacyLastDcKey = 'last_connected_dc_v1';
  static const _legacyBestDcKey = 'cached_best_dc_v1';
  static const _legacyBestTsKey = 'cached_best_ts_v1';

  static const Duration serversTtl = Duration(hours: 6);
  static const Duration bestLocationTtl = Duration(minutes: 5);

  final SharedPreferences _prefs;
  final DateTime Function() _now;

  String _entitlementMetaFor(AuthSession session) {
    final alc = [...session.alc]..sort();
    return '${session.isPremium ? 1 : 0}|${session.locHash}|${alc.join(',')}';
  }

  String _serversKey(String accountKey) => '$_serversPrefix$accountKey';
  String _metaKey(String accountKey) => '$_serversMetaPrefix$accountKey';
  String _tsKey(String accountKey) => '$_serversTsPrefix$accountKey';
  String _lastDcKey(String accountKey) => '$_lastDcPrefix$accountKey';
  String _bestDcKey(String accountKey) => '$_bestDcPrefix$accountKey';
  String _bestTsKey(String accountKey) => '$_bestTsPrefix$accountKey';

  /// Reads the cached server catalog strictly scoped to [session.accountKey]
  /// and matching account entitlements (`isPremium`, `locHash`, `alc`).
  ServerCacheEntry? readEntry(AuthSession session, {bool allowStale = true}) {
    final key = session.accountKey;
    final meta = _prefs.getString(_metaKey(key));
    final expectedMeta = _entitlementMetaFor(session);
    if (meta != expectedMeta) return null;
    final ts = _prefs.getInt(_tsKey(key));
    if (ts == null) return null;
    final cachedAt = DateTime.fromMillisecondsSinceEpoch(ts);
    final isFresh = _now().difference(cachedAt) <= serversTtl;
    if (!allowStale && !isFresh) return null;

    final raw = _prefs.getString(_serversKey(key));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final allowed = session.alc.map((e) => e.toLowerCase()).toSet();
      final nodes = decoded
          .whereType<Map>()
          .map((m) {
            final isPro = m['pro'] == true;
            final city = (m['city'] ?? '').toString();
            final nick = (m['nick'] ?? '').toString();
            final cc = (m['cc'] ?? '').toString();
            // Enforce entitlements on read even if stored JSON was altered.
            final proLocked = isPro &&
                !session.isPremium &&
                !allowed.contains(cc.toLowerCase()) &&
                !allowed.contains(nick.toLowerCase()) &&
                !allowed.contains(city.toLowerCase());
            return ServerNode(
              dcId: (m['dc_id'] as num?)?.toInt() ?? 0,
              city: city,
              nick: nick,
              countryCode: cc,
              countryName: (m['cn'] ?? '').toString(),
              hostname: (m['host'] ?? '').toString(),
              weight: (m['w'] as num?)?.toInt() ?? 0,
              health: (m['h'] as num?)?.toInt() ?? 0,
              isPro: isPro,
              locked: proLocked || m['locked'] == true,
              port: (m['port'] as num?)?.toInt() ?? 0,
            );
          })
          .where((n) => n.hostname.isNotEmpty)
          .toList(growable: false);
      if (nodes.isEmpty) return null;
      return ServerCacheEntry(
        nodes: nodes,
        cachedAt: cachedAt,
        entitlementMeta: expectedMeta,
        isFresh: isFresh,
      );
    } catch (_) {
      return null;
    }
  }

  List<ServerNode>? readServers(AuthSession session, {bool allowStale = false}) =>
      readEntry(session, allowStale: allowStale)?.nodes;

  /// Persists [nodes] as the account's last-known-good server catalog.
  /// Never overwrites an existing cache with an empty list.
  Future<void> writeServers(AuthSession session, List<ServerNode> nodes) async {
    if (nodes.isEmpty) return;
    final key = session.accountKey;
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
              'port': n.port,
            })
        .toList(growable: false);
    // Enqueue the entire snapshot before yielding to a login or sign-out.
    await Future.wait([
      _prefs.setString(_serversKey(key), jsonEncode(payload)),
      _prefs.setString(_metaKey(key), _entitlementMetaFor(session)),
      _prefs.setInt(_tsKey(key), _now().millisecondsSinceEpoch),
    ]);
  }

  int? readLastConnectedDcId({AuthSession? session}) {
    if (session != null) {
      return _prefs.getInt(_lastDcKey(session.accountKey));
    }
    return _prefs.getInt(_legacyLastDcKey);
  }

  Future<void> writeLastConnectedDcId(int dcId, {AuthSession? session}) async {
    if (session != null) {
      await _prefs.setInt(_lastDcKey(session.accountKey), dcId);
    } else {
      await _prefs.setInt(_legacyLastDcKey, dcId);
    }
  }

  int? readCachedBestDcId({AuthSession? session}) {
    final tsKey = session != null ? _bestTsKey(session.accountKey) : _legacyBestTsKey;
    final dcKey = session != null ? _bestDcKey(session.accountKey) : _legacyBestDcKey;
    final ts = _prefs.getInt(tsKey);
    if (ts == null) return null;
    final age = _now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
    if (age > bestLocationTtl) return null;
    return _prefs.getInt(dcKey);
  }

  Future<void> writeCachedBestDcId(int dcId, {AuthSession? session}) async {
    final tsKey = session != null ? _bestTsKey(session.accountKey) : _legacyBestTsKey;
    final dcKey = session != null ? _bestDcKey(session.accountKey) : _legacyBestDcKey;
    await _prefs.setInt(dcKey, dcId);
    await _prefs.setInt(tsKey, _now().millisecondsSinceEpoch);
  }

  /// Clears cached catalog data for one specific account (used ONLY on
  /// explicit sign-out or genuine session expiration/revocation).
  Future<void> clearForAccount(String accountKey) async {
    await _prefs.remove(_serversKey(accountKey));
    await _prefs.remove(_metaKey(accountKey));
    await _prefs.remove(_tsKey(accountKey));
    await _prefs.remove(_lastDcKey(accountKey));
    await _prefs.remove(_bestDcKey(accountKey));
    await _prefs.remove(_bestTsKey(accountKey));
  }

  /// Removes legacy global keys (never called on transient refresh failure).
  Future<void> clearLegacy() async {
    await _prefs.remove(_legacyServersKey);
    await _prefs.remove(_legacyMetaKey);
    await _prefs.remove(_legacyTsKey);
    await _prefs.remove(_legacyLastDcKey);
    await _prefs.remove(_legacyBestDcKey);
    await _prefs.remove(_legacyBestTsKey);
  }
}
