import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/connection_state.dart';
import 'package:nexvpn/core/domain/provider_metadata.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/engine/tunnel_controller.dart';
import 'package:nexvpn/providers/firefox/firefox_api_client.dart';
import 'package:nexvpn/providers/firefox/firefox_config_builder.dart';
import 'package:nexvpn/providers/firefox/firefox_crypto.dart';
import 'package:nexvpn/providers/firefox/firefox_models.dart';
import 'package:nexvpn/providers/firefox/firefox_provider.dart';

import '../support/fakes.dart';

final DateTime _fixedNow = DateTime.utc(2026, 1, 1, 12);
final String _sessionTokenHex =
    FirefoxCrypto.hexEncode(List<int>.generate(32, (i) => 0xa0 + i));

String _fakeJwt({required int exp}) {
  String enc(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${enc(<String, dynamic>{'alg': 'none'})}.${enc(<String, dynamic>{'exp': exp})}.sig';
}

ResponseBody _json(
  Object body, {
  int status = 200,
  Map<String, String> headers = const <String, String>{},
}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        for (final entry in headers.entries) entry.key: <String>[entry.value],
      },
    );

String? _header(RequestOptions options, String name) {
  final lower = name.toLowerCase();
  for (final entry in options.headers.entries) {
    if (entry.key.toLowerCase() == lower) return entry.value?.toString();
  }
  return null;
}

Map<String, dynamic> _requestBody(RequestOptions options) =>
    Map<String, dynamic>.from(jsonDecode(options.data as String) as Map);

void main() {
  group('FirefoxCrypto', () {
    test('derives Hawk id/key from the official sessionToken HKDF vector', () {
      final tokenHex = FirefoxCrypto.hexEncode(List<int>.generate(32, (i) => 0xa0 + i));
      final creds = FirefoxCrypto.deriveHawkCredentials(tokenHex);
      expect(creds.id, 'c0a29dcf46174973da1378696e4c82ae10f723cf4f4d9f75e39f4ae3851595ab');
      expect(
        FirefoxCrypto.hexEncode(creds.key),
        '9d8f22998ee7f5798b887042466b72d53e56ab0c094388bf65831f702d2febc0',
      );
    });

    test('authPW is deterministic, 32 bytes hex, and email is case-insensitive', () async {
      final a = await FirefoxCrypto.deriveAuthPw(email: 'User@Example.com', password: 'secret');
      final b = await FirefoxCrypto.deriveAuthPw(email: 'user@example.com', password: 'secret');
      final c = await FirefoxCrypto.deriveAuthPw(email: 'user@example.com', password: 'other');
      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(a), isTrue);
    });

    test('hawk header includes ts, nonce, payload hash, and base64 mac', () {
      final creds = FirefoxCrypto.deriveHawkCredentials(_sessionTokenHex);
      final uri = Uri.parse('https://api.accounts.firefox.com/v1/session/verify_code');
      final body = '{"code":"123456"}';
      final header = FirefoxCrypto.hawkHeader(
        credentials: creds,
        method: 'POST',
        uri: uri,
        body: body,
        ts: 1700000000,
        nonce: 'bm9uY2U=',
      );
      expect(header, startsWith('Hawk id="${creds.id}", ts="1700000000", nonce="bm9uY2U="'));
      expect(header, contains(', hash="'));
      expect(header, contains(', mac="'));
      expect(header, isNot(contains(_sessionTokenHex)));
      final expectedHash = base64Encode(
        crypto.sha256.convert(utf8.encode('hawk.1.payload\napplication/json\n$body\n')).bytes,
      );
      expect(header, contains('hash="$expectedHash"'));
    });
  });

  group('Firefox server list', () {
    final raw = <String, dynamic>{
      'data': <Map<String, dynamic>>[
        <String, dynamic>{
          'code': 'REC',
          'name': 'Recommended Location',
          'locked': false,
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'REC',
              'name': 'Recommended City',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{'port': 2499, 'hostname': 'p.m1.fastly-masque.net'},
              ],
            },
          ],
        },
        <String, dynamic>{
          'code': 'DE',
          'name': 'Germany',
          'locked': false,
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'MUC',
              'name': 'Germany',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{'port': 2499, 'hostname': 'muc.m1.fastly-masque.net'},
              ],
            },
          ],
        },
        <String, dynamic>{
          'code': 'FR',
          'name': 'France',
          'locked': true,
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'LFPB',
              'name': 'France',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{'port': 2499, 'hostname': 'lfpb.m1.fastly-masque.net'},
                <String, dynamic>{
                  'port': 2499,
                  'hostname': 'quar.m1.fastly-masque.net',
                  'quarantined': true,
                },
              ],
            },
          ],
        },
        <String, dynamic>{
          'code': 'US',
          'name': 'United States',
          'locked': false,
          'filter_expression': 'env.version|versionCompare("151.0a1") >= 0',
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'US',
              'name': 'United States',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{'port': 2499, 'hostname': 'us.m1.fastly-masque.net'},
              ],
            },
          ],
        },
        <String, dynamic>{
          'code': 'US',
          'name': 'CatchAll Anycast',
          'locked': false,
          'filter_expression': 'env.version|versionCompare("151.0a1") < 0',
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'Q30',
              'name': 'USA',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{'port': 2499, 'hostname': 'p.m1.fastly-masque.net'},
              ],
            },
          ],
        },
        <String, dynamic>{
          'code': 'NL',
          'name': 'Netherlands',
          'locked': false,
          'cities': <Map<String, dynamic>>[
            <String, dynamic>{
              'code': 'AMS',
              'name': 'Netherlands',
              'servers': <Map<String, dynamic>>[
                <String, dynamic>{
                  'port': 2499,
                  'hostname': 'ams.m1.fastly-masque.net',
                  'protocols': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name': 'connect',
                      'host': 'connect.m1.fastly-masque.net',
                      'port': 443,
                    },
                  ],
                },
              ],
            },
          ],
        },
      ],
    };

    test('parses countries, skips REC/legacy catch-all/quarantine, and enforces lock tier', () {
      final list = FirefoxServerList.fromJson(raw);
      final freeNodes = list.toNodes(isPremium: false);
      expect(freeNodes.map((n) => n.countryCode).toList()..sort(), <String>['DE', 'FR', 'NL', 'US']);
      final fr = freeNodes.firstWhere((n) => n.countryCode == 'FR');
      expect(fr.locked, isTrue);
      expect(fr.isPro, isTrue);
      expect(freeNodes.any((n) => n.hostname.startsWith('quar.')), isFalse);
      expect(freeNodes.where((n) => n.countryCode == 'US'), hasLength(1));
      expect(freeNodes.firstWhere((n) => n.countryCode == 'US').hostname, 'us.m1.fastly-masque.net');
      final nl = freeNodes.firstWhere((n) => n.countryCode == 'NL');
      expect(nl.hostname, 'connect.m1.fastly-masque.net');
      expect(nl.port, 443);
      final de = freeNodes.firstWhere((n) => n.countryCode == 'DE');
      expect(de.port, 2499);

      final premiumNodes = list.toNodes(isPremium: true);
      expect(premiumNodes.firstWhere((n) => n.countryCode == 'FR').locked, isFalse);

      final best = list.bestLocation();
      expect(best, isNotNull);
      expect(best!.hostname, 'p.m1.fastly-masque.net');
    });
  });

  group('FirefoxConfigBuilder', () {
    test('adds bearer Proxy-Authorization header, strict TLS, and port 2499', () {
      final builder = FirefoxConfigBuilder();
      final config = builder.build(
        hostname: 'de.m1.fastly-masque.net',
        bearerToken: 'jwt.token.value',
        port: 2499,
        siblingHostnames: const <String>['de2.m1.fastly-masque.net'],
      );
      final outbounds = config['outbounds'] as List<dynamic>;
      final http = outbounds.whereType<Map>().firstWhere((o) => o['type'] == 'http');
      expect(http['server_port'], 2499);
      expect(http.containsKey('username'), isFalse);
      expect(http.containsKey('password'), isFalse);
      expect((http['headers'] as Map)['Proxy-Authorization'], 'Bearer jwt.token.value');
      expect((http['tls'] as Map)['insecure'], isFalse);
      expect((http['tls'] as Map)['server_name'], 'de.m1.fastly-masque.net');
      final urltest = outbounds.whereType<Map>().firstWhere((o) => o['type'] == 'urltest');
      expect((urltest['outbounds'] as List).contains('direct'), isFalse);

      final probe = jsonDecode(builder.buildProbeJson(
        hostname: 'de.m1.fastly-masque.net',
        bearerToken: 'jwt.token.value',
        port: 2499,
      )) as Map<String, dynamic>;
      expect((probe['inbounds'] as List), isEmpty);
    });

    test('rejects unsupported ports, empty tokens, and malformed hostnames', () {
      final builder = FirefoxConfigBuilder();
      expect(
        () => builder.build(hostname: 'a.example.com', bearerToken: 'tok', port: 8080),
        throwsArgumentError,
      );
      expect(
        () => builder.build(hostname: 'a.example.com', bearerToken: '   ', port: 2499),
        throwsArgumentError,
      );
      expect(
        () => builder.build(hostname: 'bad/host', bearerToken: 'tok', port: 2499),
        throwsArgumentError,
      );
    });
  });

  group('CredentialStore provider scoping', () {
    test('keeps Windscribe and Firefox secrets isolated', () async {
      final store = InMemoryCredentialStore();
      const wsSession = testSession;
      final ffSession = AuthSession(
        providerId: VpnProviderId.firefoxIpProtection,
        username: 'user@example.com',
        sessionAuthHash: 'ff-hash',
        isPremium: true,
        status: 1,
        trafficUsed: 1,
        trafficMax: 10,
        locHash: '',
        accessToken: 'at',
        refreshToken: 'rt',
      );
      await store.writeCachedSession(wsSession);
      await store.writeProxyCredentials(testCredentials, provider: VpnProviderId.windscribe);
      await store.writeCachedSession(ffSession);
      await store.writeProxyCredentials(
        const ProxyCredentials.bearer('ff-token'),
        provider: VpnProviderId.firefoxIpProtection,
      );
      expect((await store.readCachedSession(provider: VpnProviderId.windscribe))?.username, testSession.username);
      expect((await store.readCachedSession(provider: VpnProviderId.firefoxIpProtection))?.username, 'user@example.com');
      expect((await store.readProxyCredentials(provider: VpnProviderId.windscribe))?.password, 'proxypass');
      expect((await store.readProxyCredentials(provider: VpnProviderId.firefoxIpProtection))?.bearerToken, 'ff-token');

      await store.clearAll(provider: VpnProviderId.firefoxIpProtection);
      expect(await store.readSessionAuthHash(provider: VpnProviderId.firefoxIpProtection), isNull);
      expect(await store.readProxyCredentials(provider: VpnProviderId.firefoxIpProtection), isNull);
      expect(await store.readSessionAuthHash(provider: VpnProviderId.windscribe), testSession.sessionAuthHash);
      expect((await store.readProxyCredentials(provider: VpnProviderId.windscribe))?.username, 'proxyuser');
    });
  });

  group('Firefox provider auth/account flow', () {
    test('completes password login, Guardian status/quota, and bearer credentials', () async {
      final store = InMemoryCredentialStore();
      final jwt = _fakeJwt(exp: _fixedNow.millisecondsSinceEpoch ~/ 1000 + 3600);
      var destroyed = false;
      final adapter = FakeAdapter((req) async {
        switch (req.uri.path) {
          case '/v1/account/login':
            expect(req.method, 'POST');
            final body = _requestBody(req);
            expect(body['email'], 'user@example.com');
            expect(body['verificationMethod'], 'email-2fa');
            expect((body['authPW'] as String).length, 64);
            return _json(<String, dynamic>{
              'sessionToken': _sessionTokenHex,
              'uid': 'uid-1',
              'verified': true,
            });
          case '/v1/oauth/token':
            expect(_header(req, 'authorization'), startsWith('Hawk id='));
            expect(_requestBody(req)['grant_type'], 'fxa-credentials');
            expect(_requestBody(req)['access_type'], 'offline');
            return _json(<String, dynamic>{
              'access_token': 'access-1',
              'refresh_token': 'refresh-1',
              'expires_in': 3600,
            });
          case '/v1/session/destroy':
            destroyed = true;
            return _json(<String, dynamic>{});
          case '/api/v1/fpn/status':
            expect(_header(req, 'authorization'), 'Bearer access-1');
            return _json(<String, dynamic>{
              'subscribed': true,
              'uid': 'uid-1',
              'maxBytes': 1000,
              'limitedBandwidth': false,
            });
          case '/api/v1/fpn/token':
            expect(_header(req, 'authorization'), 'Bearer access-1');
            return _json(
              <String, dynamic>{'token': jwt},
              headers: <String, String>{
                'x-quota-limit': '1000',
                'x-quota-remaining': '750',
                'x-quota-reset': '1700000000',
              },
            );
          default:
            fail('unexpected request ${req.method} ${req.uri}');
        }
      });
      final provider = FirefoxIpProtectionProvider(
        client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _fixedNow),
        store: store,
        now: () => _fixedNow,
      );

      final result = await provider.startLogin(username: 'User@Example.com', password: 'secret');
      expect(result.outcome, LoginOutcome.authenticated);
      final session = result.session!;
      expect(session.providerId, VpnProviderId.firefoxIpProtection);
      expect(session.username, 'user@example.com');
      expect(session.sessionAuthHash, 'uid-1');
      expect(session.isPremium, isTrue);
      expect(session.status, 1);
      expect(session.trafficMax, 1000);
      expect(session.trafficUsed, 250);
      expect(session.accessToken, 'access-1');
      expect(session.refreshToken, 'refresh-1');

      await store.writeCachedSession(session);
      final creds = await provider.fetchProxyCredentials(session);
      expect(creds.isBearer, isTrue);
      expect(creds.bearerToken, jwt);
      expect((await store.readProxyCredentials(provider: VpnProviderId.firefoxIpProtection))?.bearerToken, jwt);
      expect(await store.readCachedSession(provider: VpnProviderId.windscribe), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(destroyed, isTrue);
    });

    test('handles email-2fa verification, invalid codes, and preserves the FxA session token', () async {
      final store = InMemoryCredentialStore();
      final jwt = _fakeJwt(exp: _fixedNow.millisecondsSinceEpoch ~/ 1000 + 3600);
      var verifyAttempts = 0;
      final adapter = FakeAdapter((req) async {
        switch (req.uri.path) {
          case '/v1/account/login':
            return _json(<String, dynamic>{
              'sessionToken': _sessionTokenHex,
              'uid': 'uid-2',
              'verified': false,
              'verificationMethod': 'email-2fa',
            });
          case '/v1/session/verify_code':
            verifyAttempts++;
            expect(_header(req, 'authorization'), startsWith('Hawk id='));
            if (_requestBody(req)['code'] == '000000') {
              return _json(<String, dynamic>{'errno': 105}, status: 400);
            }
            return _json(<String, dynamic>{});
          case '/v1/session/verify/totp':
            expect(_header(req, 'authorization'), startsWith('Hawk id='));
            return _json(<String, dynamic>{'success': false}, status: 400);
          case '/v1/oauth/token':
            return _json(<String, dynamic>{
              'access_token': 'access-2',
              'refresh_token': 'refresh-2',
              'expires_in': 3600,
            });
          case '/v1/session/destroy':
            return _json(<String, dynamic>{});
          case '/api/v1/fpn/status':
            return _json(<String, dynamic>{
              'subscribed': false,
              'uid': 'uid-2',
              'maxBytes': 500,
              'limitedBandwidth': true,
            });
          case '/api/v1/fpn/token':
            return _json(<String, dynamic>{'token': jwt});
          default:
            fail('unexpected request ${req.method} ${req.uri}');
        }
      });
      final provider = FirefoxIpProtectionProvider(
        client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _fixedNow),
        store: store,
        now: () => _fixedNow,
      );

      final first = await provider.startLogin(username: 'user@example.com', password: 'secret');
      expect(first.outcome, LoginOutcome.requiresTwoFactor);
      expect(first.secureToken, _sessionTokenHex);

      final bad = await provider.createSession(
        username: 'user@example.com',
        password: 'secret',
        secureToken: first.secureToken,
        twoFactorCode: '000000',
      );
      expect(bad.outcome, LoginOutcome.requiresTwoFactor);
      expect((bad.error as AppError).code, AppErrorCode.twoFactorInvalid);
      expect(bad.secureToken, _sessionTokenHex);
      expect(verifyAttempts, 1);

      final good = await provider.createSession(
        username: 'user@example.com',
        password: 'secret',
        secureToken: bad.secureToken,
        twoFactorCode: '123456',
      );
      expect(good.outcome, LoginOutcome.authenticated);
      expect(good.session!.trafficMax, 500);
      expect(good.session!.isPremium, isFalse);
    });

    test('refreshes expired OAuth token, rotates rotated refresh tokens, and activates on 403', () async {
      final store = InMemoryCredentialStore();
      final jwt = _fakeJwt(exp: _fixedNow.millisecondsSinceEpoch ~/ 1000 + 3600);
      var refreshCalls = 0;
      var activateCalls = 0;
      var tokenCalls = 0;
      final adapter = FakeAdapter((req) async {
        switch (req.uri.path) {
          case '/v1/token':
            refreshCalls++;
            expect(_requestBody(req)['grant_type'], 'refresh_token');
            expect(_requestBody(req)['refresh_token'], 'refresh-old');
            return _json(<String, dynamic>{
              'access_token': 'access-new',
              'refresh_token': 'refresh-new',
              'expires_in': 3600,
            });
          case '/api/v1/fpn/activate':
            activateCalls++;
            expect(req.method, 'POST');
            expect(_header(req, 'authorization'), 'Bearer access-new');
            return _json(<String, dynamic>{});
          case '/api/v1/fpn/token':
            tokenCalls++;
            expect(_header(req, 'authorization'), 'Bearer access-new');
            if (tokenCalls == 1) {
              return _json(<String, dynamic>{'errno': 403}, status: 403);
            }
            return _json(
              <String, dynamic>{'token': jwt},
              headers: <String, String>{'x-quota-unlimited': 'true'},
            );
          default:
            fail('unexpected request ${req.method} ${req.uri}');
        }
      });
      final provider = FirefoxIpProtectionProvider(
        client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _fixedNow),
        store: store,
        now: () => _fixedNow,
      );
      final stale = AuthSession(
        providerId: VpnProviderId.firefoxIpProtection,
        username: 'user@example.com',
        sessionAuthHash: 'uid-3',
        isPremium: true,
        status: 1,
        trafficUsed: 0,
        trafficMax: 1000,
        locHash: '',
        accessToken: 'access-old',
        refreshToken: 'refresh-old',
        accessTokenExpiresAt: _fixedNow.subtract(const Duration(minutes: 5)),
      );
      await store.writeCachedSession(stale);

      final creds = await provider.fetchProxyCredentials(stale);
      expect(creds.bearerToken, jwt);
      expect(refreshCalls, 1);
      expect(activateCalls, 1);
      expect(tokenCalls, 2);
      final stored = await store.readCachedSession(provider: VpnProviderId.firefoxIpProtection);
      expect(stored?.accessToken, 'access-new');
      expect(stored?.refreshToken, 'refresh-new');
    });

    test('quota exhaustion maps to quotaExceeded', () async {
      final store = InMemoryCredentialStore();
      final adapter = FakeAdapter((req) async {
        if (req.uri.path == '/api/v1/fpn/token' &&
            req.uri.host == 'vpn.mozilla.org') {
          return _json(<String, dynamic>{'errno': 429}, status: 429);
        }
        fail('unexpected request ${req.method} ${req.uri}');
      });
      final provider = FirefoxIpProtectionProvider(
        client: FirefoxApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => _fixedNow),
        store: store,
        now: () => _fixedNow,
      );
      final session = AuthSession(
        providerId: VpnProviderId.firefoxIpProtection,
        username: 'user@example.com',
        sessionAuthHash: 'uid-4',
        isPremium: true,
        status: 1,
        trafficUsed: 0,
        trafficMax: 1000,
        locHash: '',
        accessToken: 'access-ok',
        refreshToken: 'refresh-ok',
        accessTokenExpiresAt: _fixedNow.add(const Duration(hours: 1)),
      );
      await store.writeCachedSession(session);
      await expectLater(
        provider.fetchProxyCredentials(session),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.quotaExceeded)),
      );
    });
  });

  test('TunnelController builds Firefox bearer config on serverlist port 2499', () async {
    final jwt = _fakeJwt(exp: _fixedNow.millisecondsSinceEpoch ~/ 1000 + 3600);
    final store = InMemoryCredentialStore();
    final session = AuthSession(
      providerId: VpnProviderId.firefoxIpProtection,
      username: 'user@example.com',
      sessionAuthHash: 'uid-5',
      isPremium: true,
      status: 1,
      trafficUsed: 0,
      trafficMax: 1000,
      locHash: '',
      accessToken: 'access-5',
      refreshToken: 'refresh-5',
    );
    await store.writeCachedSession(session);
    await store.writeProxyCredentials(
      ProxyCredentials.bearer(jwt),
      forSession: session.sessionAuthHash,
      provider: VpnProviderId.firefoxIpProtection,
    );
    final provider = FirefoxIpProtectionProvider(
      client: FirefoxApiClient(dio: Dio()..httpClientAdapter = FakeAdapter((req) async {
        fail('unexpected network call ${req.method} ${req.uri}');
      }), now: () => _fixedNow),
      store: store,
      now: () => _fixedNow,
    );
    final engine = FakeTunnelEngine();
    final controller = TunnelController(
      provider: provider,
      engine: engine,
      store: store,
      now: () => _fixedNow,
    );
    addTearDown(controller.dispose);
    addTearDown(engine.stop);

    const node = ServerNode(
      dcId: 7,
      city: 'Germany',
      nick: 'muc',
      countryCode: 'DE',
      countryName: 'Germany',
      hostname: 'muc.m1.fastly-masque.net',
      weight: 10,
      health: 2,
      isPro: false,
      locked: false,
      port: 2499,
    );
    await controller.connect(session: session, node: node);

    expect(controller.state, TunnelState.connected);
    expect(controller.activePort, 2499);
    expect(controller.candidatePorts, <int>[2499]);
    final config = jsonDecode(engine.startedConfigs.single) as Map<String, dynamic>;
    final outbound = (config['outbounds'] as List)
        .whereType<Map<String, dynamic>>()
        .firstWhere((o) => o['type'] == 'http');
    expect(outbound['server'], 'muc.m1.fastly-masque.net');
    expect(outbound['server_port'], 2499);
    expect((outbound['headers'] as Map)['Proxy-Authorization'], 'Bearer $jwt');
    expect(outbound.containsKey('username'), isFalse);
    expect(outbound.containsKey('password'), isFalse);
    final probeConfig = jsonDecode(engine.startedProbeConfigs.single) as Map<String, dynamic>;
    expect((probeConfig['inbounds'] as List), isEmpty);
  });
}

