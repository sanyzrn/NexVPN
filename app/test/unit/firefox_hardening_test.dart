import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/provider_metadata.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/providers/firefox/firefox_api_client.dart';
import 'package:nexvpn/providers/firefox/firefox_provider.dart';

import '../support/fakes.dart';

final DateTime _now = DateTime.utc(2026, 6, 1, 12);
final String _sessionTokenHex = List<int>.generate(32, (i) => 0xa0 + i)
    .map((b) => b.toRadixString(16).padLeft(2, '0'))
    .join();

String _jwt({required int exp}) {
  String enc(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${enc(<String, dynamic>{'alg': 'none'})}.${enc(<String, dynamic>{'exp': exp})}.sig';
}

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );

AuthSession _session({
  String hash = 'uid-ff',
  String? access,
  String? refresh,
  DateTime? expiresAt,
}) =>
    AuthSession(
      providerId: VpnProviderId.firefoxIpProtection,
      username: 'user@example.com',
      sessionAuthHash: hash,
      isPremium: true,
      status: 1,
      trafficUsed: 0,
      trafficMax: 1000,
      locHash: '',
      accessToken: access,
      refreshToken: refresh,
      accessTokenExpiresAt: expiresAt,
    );

void main() {
  group('proxyCredentialsUsable', () {
    test('basic credentials stay usable; bearer JWT needs a future exp', () {
      expect(proxyCredentialsUsable(testCredentials), isTrue);
      final now = _now;
      final valid = _jwt(exp: now.millisecondsSinceEpoch ~/ 1000 + 3600);
      final soon = _jwt(exp: now.millisecondsSinceEpoch ~/ 1000 + 30);
      final expired = _jwt(exp: now.millisecondsSinceEpoch ~/ 1000 - 10);
      expect(proxyCredentialsUsable(ProxyCredentials.bearer(valid), now: now), isTrue);
      expect(proxyCredentialsUsable(ProxyCredentials.bearer(soon), now: now), isFalse);
      expect(proxyCredentialsUsable(ProxyCredentials.bearer(expired), now: now), isFalse);
      expect(proxyCredentialsUsable(const ProxyCredentials.bearer('not-a-jwt'), now: now), isFalse);
      expect(proxyCredentialsUsable(const ProxyCredentials.bearer('a.b'), now: now), isFalse);
    });
  });

  test('OAuth refresh persists rotated refresh tokens before a transient failure', () async {
    final store = InMemoryCredentialStore();
    final stale = _session(
      hash: 'uid-rotate',
      access: 'access-old',
      refresh: 'refresh-old',
      expiresAt: _now.subtract(const Duration(minutes: 5)),
    );
    await store.writeCachedSession(stale);
    var refreshCalls = 0;
    var statusCalls = 0;
    var failStatus = true;
    final jwt = _jwt(exp: _now.millisecondsSinceEpoch ~/ 1000 + 3600);
    final adapter = FakeAdapter((req) async {
      switch (req.uri.path) {
        case '/v1/token':
          refreshCalls++;
          final body = Map<String, dynamic>.from(jsonDecode(req.data as String) as Map);
          expect(body['refresh_token'], 'refresh-old');
          return _json(<String, dynamic>{
            'access_token': 'access-new',
            'refresh_token': 'refresh-new',
            'expires_in': 3600,
          });
        case '/api/v1/fpn/status':
          statusCalls++;
          if (failStatus) return _json(<String, dynamic>{'errno': 500}, status: 500);
          return _json(<String, dynamic>{
            'subscribed': true,
            'uid': 'uid-rotate',
            'maxBytes': 1000,
            'limitedBandwidth': false,
          });
        case '/api/v1/fpn/token':
          return _json(<String, dynamic>{'token': jwt});
        default:
          fail('unexpected request ${req.method} ${req.uri}');
      }
    });
    final provider = FirefoxIpProtectionProvider(
      client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _now),
      store: store,
      now: () => _now,
    );

    await expectLater(
      provider.refreshSession(stale),
      throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.serverUnavailable)),
    );
    final rotated = await store.readCachedSession(provider: VpnProviderId.firefoxIpProtection);
    expect(rotated?.accessToken, 'access-new');
    expect(rotated?.refreshToken, 'refresh-new');

    failStatus = false;
    final recovered = await provider.refreshSession(stale);
    expect(recovered.accessToken, 'access-new');
    expect(refreshCalls, 1, reason: 'the rotated access token must be reused, not refreshed again');
    expect(statusCalls, 2);
  });

  test('concurrent credential fetches share one rotating OAuth refresh', () async {
    final store = InMemoryCredentialStore();
    final stale = _session(
      hash: 'uid-concurrent',
      access: 'access-old',
      refresh: 'refresh-old',
      expiresAt: _now.subtract(const Duration(minutes: 5)),
    );
    await store.writeCachedSession(stale);
    var refreshCalls = 0;
    var tokenCalls = 0;
    final jwt = _jwt(exp: _now.millisecondsSinceEpoch ~/ 1000 + 3600);
    final adapter = FakeAdapter((req) async {
      switch (req.uri.path) {
        case '/v1/token':
          refreshCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 30));
          final body = Map<String, dynamic>.from(jsonDecode(req.data as String) as Map);
          expect(body['refresh_token'], 'refresh-old');
          return _json(<String, dynamic>{
            'access_token': 'access-new',
            'refresh_token': 'refresh-new',
            'expires_in': 3600,
          });
        case '/api/v1/fpn/token':
          tokenCalls++;
          expect(req.headers['authorization'], 'Bearer access-new');
          return _json(<String, dynamic>{'token': jwt});
        default:
          fail('unexpected request ${req.method} ${req.uri}');
      }
    });
    final provider = FirefoxIpProtectionProvider(
      client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _now),
      store: store,
      now: () => _now,
    );

    final results = await Future.wait(<Future<ProxyCredentials>>[
      provider.fetchProxyCredentials(stale),
      provider.fetchProxyCredentials(stale),
    ]);
    expect(results.every((c) => c.isBearer && c.bearerToken == jwt), isTrue);
    expect(refreshCalls, 1);
    expect(tokenCalls, 2);
  });

  test('restoreSession refuses and clears mismatched cached account metadata', () async {
    final store = InMemoryCredentialStore();
    final session = _session(
      hash: 'uid-a',
      access: 'access-a',
      refresh: 'refresh-a',
      expiresAt: _now.add(const Duration(hours: 1)),
    );
    await store.writeCachedSession(session);
    await store.writeSessionAuthHash('uid-b', provider: VpnProviderId.firefoxIpProtection);
    final provider = FirefoxIpProtectionProvider(
      client: FirefoxApiClient(dio: Dio()..httpClientAdapter = FakeAdapter((req) async {
        fail('unexpected network call ${req.method} ${req.uri}');
      })),
      store: store,
    );

    expect(await provider.restoreSession(), isNull);
    expect(await store.readCachedSession(provider: VpnProviderId.firefoxIpProtection), isNull);
    expect(await store.readSessionAuthHash(provider: VpnProviderId.firefoxIpProtection), isNull);
  });

  test('email-2fa session errors do not fall through to TOTP verification', () async {
    final store = InMemoryCredentialStore();
    final adapter = FakeAdapter((req) async {
      switch (req.uri.path) {
        case '/v1/account/login':
          return _json(<String, dynamic>{
            'sessionToken': _sessionTokenHex,
            'uid': 'uid-2fa',
            'verified': false,
            'verificationMethod': 'email-2fa',
          });
        case '/v1/session/verify_code':
          return _json(<String, dynamic>{'errno': 110}, status: 401);
        case '/v1/session/verify/totp':
          fail('expired session must not fall through to TOTP');
        default:
          fail('unexpected request ${req.method} ${req.uri}');
      }
    });
    final provider = FirefoxIpProtectionProvider(
      client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _now),
      store: store,
      now: () => _now,
    );
    final first = await provider.startLogin(username: 'user@example.com', password: 'secret');
    expect(first.outcome, LoginOutcome.requiresTwoFactor);
    final result = await provider.createSession(
      username: 'user@example.com',
      password: 'secret',
      secureToken: first.secureToken,
      twoFactorCode: '123456',
    );
    expect(result.outcome, LoginOutcome.requiresTwoFactor);
    expect((result.error as AppError).code, AppErrorCode.sessionInvalid);
    expect(result.secureToken, isNull);
  });

  test('updateCachedSession never resurrects a signed-out account', () async {
    final store = InMemoryCredentialStore();
    final session = _session(hash: 'uid-x', access: 'a', refresh: 'r');
    await store.writeCachedSession(session);
    await store.clearAll(provider: VpnProviderId.firefoxIpProtection);
    expect(await store.updateCachedSession(session.copyWith(accessToken: 'new')), isFalse);
    expect(await store.readCachedSession(provider: VpnProviderId.firefoxIpProtection), isNull);
  });
}
