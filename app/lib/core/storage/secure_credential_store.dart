import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/provider_metadata.dart';
import '../domain/vpn_provider.dart';

/// Storage interface so tests can use an in-memory store.
///
/// All keys are scoped by provider so switching providers or accounts never
/// overwrites another provider's secrets. Existing Windscribe keys keep their
/// original `ws_*` names for upgrade compatibility.
abstract class CredentialStore {
  Future<String?> readSessionAuthHash({VpnProviderId provider = VpnProviderId.windscribe});
  Future<void> writeSessionAuthHash(String value, {VpnProviderId provider = VpnProviderId.windscribe});
  Future<AuthSession?> readCachedSession({VpnProviderId provider = VpnProviderId.windscribe});
  Future<void> writeCachedSession(AuthSession session);

  /// Updates cached metadata only when [session]'s account is still the one
  /// stored for its provider. Used for OAuth refresh-token rotation so a late
  /// response can never resurrect a signed-out or replaced account.
  Future<bool> updateCachedSession(AuthSession session);
  Future<ProxyCredentials?> readProxyCredentials({VpnProviderId provider = VpnProviderId.windscribe});
  Future<void> writeProxyCredentials(
    ProxyCredentials credentials, {
    String? forSession,
    VpnProviderId provider = VpnProviderId.windscribe,
  });
  Future<void> clearAll({VpnProviderId? provider});
}

class _StoreKeys {
  const _StoreKeys(this.prefix);
  final String prefix;
  String get session => '${prefix}_session_auth_hash';
  String get sessionMeta => '${prefix}_session_meta_v1';
  String get proxyUser => '${prefix}_proxy_username';
  String get proxyPass => '${prefix}_proxy_password';
}

/// OS-backed secret storage (Android Keystore, Windows Credential
/// Manager/DPAPI). The account password is never stored here or anywhere.
class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();

  static const _windscribe = _StoreKeys('ws');
  static const _firefox = _StoreKeys('ff');

  final FlutterSecureStorage _storage;

  static _StoreKeys _keys(VpnProviderId provider) =>
      provider == VpnProviderId.firefoxIpProtection ? _firefox : _windscribe;

  // Serialize multi-key updates so logout and a later account always win
  // over older responses. A failed operation must not poison the queue.
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<String?> readSessionAuthHash({VpnProviderId provider = VpnProviderId.windscribe}) async {
    final value = await _storage.read(key: _keys(provider).session);
    if (value == null || value.isEmpty) return null;
    return value;
  }

  @override
  Future<void> writeSessionAuthHash(
    String value, {
    VpnProviderId provider = VpnProviderId.windscribe,
  }) => _storage.write(key: _keys(provider).session, value: value);

  @override
  Future<AuthSession?> readCachedSession({VpnProviderId provider = VpnProviderId.windscribe}) async {
    final keys = _keys(provider);
    final raw = await _storage.read(key: keys.sessionMeta);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final session = AuthSession.fromJson(Map<String, dynamic>.from(decoded));
      if (session == null || session.providerId != provider) return null;
      return session;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeCachedSession(AuthSession session) => _serial(() async {
    final keys = _keys(session.providerId);
    if (await readSessionAuthHash(provider: session.providerId) != session.sessionAuthHash) {
      await _storage.delete(key: keys.proxyUser);
      await _storage.delete(key: keys.proxyPass);
    }
    await _storage.write(key: keys.session, value: session.sessionAuthHash);
    await _storage.write(key: keys.sessionMeta, value: jsonEncode(session.toJson()));
  });

  @override
  Future<bool> updateCachedSession(AuthSession session) => _serial(() async {
    final keys = _keys(session.providerId);
    final current = await _storage.read(key: keys.session);
    if (current == null || current != session.sessionAuthHash) return false;
    await _storage.write(key: keys.sessionMeta, value: jsonEncode(session.toJson()));
    return true;
  });

  @override
  Future<ProxyCredentials?> readProxyCredentials({
    VpnProviderId provider = VpnProviderId.windscribe,
  }) => _serial(() async {
    final keys = _keys(provider);
    final username = await _storage.read(key: keys.proxyUser);
    final password = await _storage.read(key: keys.proxyPass);
    if (username == null || password == null) return null;
    if (provider == VpnProviderId.firefoxIpProtection) {
      if (password.isEmpty) return null;
      return ProxyCredentials.bearer(password);
    }
    return ProxyCredentials(username: username, password: password);
  });

  @override
  Future<void> writeProxyCredentials(
    ProxyCredentials credentials, {
    String? forSession,
    VpnProviderId provider = VpnProviderId.windscribe,
  }) => _serial(() async {
    final keys = _keys(provider);
    if (forSession != null && await readSessionAuthHash(provider: provider) != forSession) return;
    final bearer = credentials.bearerToken;
    final username = credentials.isBearer ? '' : credentials.username;
    final password = credentials.isBearer ? bearer! : credentials.password;
    await _storage.write(key: keys.proxyUser, value: username);
    await _storage.write(key: keys.proxyPass, value: password);
  });

  @override
  Future<void> clearAll({VpnProviderId? provider}) => _serial(() async {
    final providers = provider == null
        ? VpnProviderId.values
        : <VpnProviderId>[provider];
    for (final p in providers) {
      final keys = _keys(p);
      await _storage.delete(key: keys.session);
      await _storage.delete(key: keys.sessionMeta);
      await _storage.delete(key: keys.proxyUser);
      await _storage.delete(key: keys.proxyPass);
    }
  });
}

/// In-memory implementation used by tests only.
class InMemoryCredentialStore implements CredentialStore {
  final Map<VpnProviderId, String?> _sessionAuthHashes = <VpnProviderId, String?>{};
  final Map<VpnProviderId, AuthSession?> _cachedSessions = <VpnProviderId, AuthSession?>{};
  final Map<VpnProviderId, ProxyCredentials?> _proxyCredentials = <VpnProviderId, ProxyCredentials?>{};

  @override
  Future<String?> readSessionAuthHash({VpnProviderId provider = VpnProviderId.windscribe}) async =>
      _sessionAuthHashes[provider];

  @override
  Future<void> writeSessionAuthHash(
    String value, {
    VpnProviderId provider = VpnProviderId.windscribe,
  }) async => _sessionAuthHashes[provider] = value;

  @override
  Future<AuthSession?> readCachedSession({VpnProviderId provider = VpnProviderId.windscribe}) async {
    final session = _cachedSessions[provider];
    if (session != null && session.providerId != provider) return null;
    return session;
  }

  @override
  Future<void> writeCachedSession(AuthSession session) async {
    final provider = session.providerId;
    if (_sessionAuthHashes[provider] != session.sessionAuthHash) {
      _proxyCredentials[provider] = null;
    }
    _sessionAuthHashes[provider] = session.sessionAuthHash;
    _cachedSessions[provider] = session;
  }

  @override
  Future<bool> updateCachedSession(AuthSession session) async {
    final provider = session.providerId;
    if (_sessionAuthHashes[provider] != session.sessionAuthHash) return false;
    _cachedSessions[provider] = session;
    return true;
  }

  @override
  Future<ProxyCredentials?> readProxyCredentials({
    VpnProviderId provider = VpnProviderId.windscribe,
  }) async => _proxyCredentials[provider];

  @override
  Future<void> writeProxyCredentials(
    ProxyCredentials credentials, {
    String? forSession,
    VpnProviderId provider = VpnProviderId.windscribe,
  }) async {
    if (forSession == null || forSession == _sessionAuthHashes[provider]) {
      _proxyCredentials[provider] = credentials;
    }
  }

  @override
  Future<void> clearAll({VpnProviderId? provider}) async {
    final providers = provider == null ? VpnProviderId.values : <VpnProviderId>[provider];
    for (final p in providers) {
      _sessionAuthHashes[p] = null;
      _cachedSessions[p] = null;
      _proxyCredentials[p] = null;
    }
  }
}
