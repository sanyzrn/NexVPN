import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/vpn_provider.dart';

/// Storage interface so tests can use an in-memory store.
abstract class CredentialStore {
  Future<String?> readSessionAuthHash();
  Future<void> writeSessionAuthHash(String value);
  Future<AuthSession?> readCachedSession();
  Future<void> writeCachedSession(AuthSession session);
  Future<ProxyCredentials?> readProxyCredentials();
  Future<void> writeProxyCredentials(ProxyCredentials credentials, {String? forSession});
  Future<void> clearAll();
}

/// OS-backed secret storage (Android Keystore, Windows Credential
/// Manager/DPAPI). The account password is never stored here or anywhere.
class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();

  static const _sessionKey = 'ws_session_auth_hash';
  static const _sessionMetaKey = 'ws_session_meta_v1';
  static const _proxyUserKey = 'ws_proxy_username';
  static const _proxyPassKey = 'ws_proxy_password';

  final FlutterSecureStorage _storage;

  // Serialize multi-key updates so logout and a later account always win
  // over older responses. A failed operation must not poison the queue.
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<String?> readSessionAuthHash() async {
    final value = await _storage.read(key: _sessionKey);
    if (value == null || value.isEmpty) return null;
    return value;
  }

  @override
  Future<void> writeSessionAuthHash(String value) => _storage.write(key: _sessionKey, value: value);

  @override
  Future<AuthSession?> readCachedSession() async {
    final raw = await _storage.read(key: _sessionMetaKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return AuthSession.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeCachedSession(AuthSession session) => _serial(() async {
    if (await readSessionAuthHash() != session.sessionAuthHash) {
      await _storage.delete(key: _proxyUserKey);
      await _storage.delete(key: _proxyPassKey);
    }
    await _storage.write(key: _sessionKey, value: session.sessionAuthHash);
    await _storage.write(key: _sessionMetaKey, value: jsonEncode(session.toJson()));
  });

  @override
  Future<ProxyCredentials?> readProxyCredentials() => _serial(() async {
    final username = await _storage.read(key: _proxyUserKey);
    final password = await _storage.read(key: _proxyPassKey);
    if (username == null || password == null) return null;
    return ProxyCredentials(username: username, password: password);
  });

  @override
  Future<void> writeProxyCredentials(ProxyCredentials credentials, {String? forSession}) => _serial(() async {
    if (forSession != null && await readSessionAuthHash() != forSession) return;
    await _storage.write(key: _proxyUserKey, value: credentials.username);
    await _storage.write(key: _proxyPassKey, value: credentials.password);
  });

  @override
  Future<void> clearAll() => _serial(() async {
    await _storage.delete(key: _sessionKey);
    await _storage.delete(key: _sessionMetaKey);
    await _storage.delete(key: _proxyUserKey);
    await _storage.delete(key: _proxyPassKey);
  });
}

/// In-memory implementation used by tests only.
class InMemoryCredentialStore implements CredentialStore {
  String? _sessionAuthHash;
  AuthSession? _cachedSession;
  ProxyCredentials? _proxyCredentials;

  @override
  Future<String?> readSessionAuthHash() async => _sessionAuthHash;

  @override
  Future<void> writeSessionAuthHash(String value) async => _sessionAuthHash = value;

  @override
  Future<AuthSession?> readCachedSession() async => _cachedSession;

  @override
  Future<void> writeCachedSession(AuthSession session) async {
    if (_sessionAuthHash != session.sessionAuthHash) _proxyCredentials = null;
    _sessionAuthHash = session.sessionAuthHash;
    _cachedSession = session;
  }

  @override
  Future<ProxyCredentials?> readProxyCredentials() async => _proxyCredentials;

  @override
  Future<void> writeProxyCredentials(ProxyCredentials credentials, {String? forSession}) async {
    if (forSession == null || forSession == _sessionAuthHash) _proxyCredentials = credentials;
  }

  @override
  Future<void> clearAll() async {
    _sessionAuthHash = null;
    _cachedSession = null;
    _proxyCredentials = null;
  }
}
