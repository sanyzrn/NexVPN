import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/providers/windscribe/windscribe_api_client.dart';
import 'package:nexvpn/providers/windscribe/windscribe_error_mapper.dart';

import '../support/fakes.dart';

Map<String, dynamic> bodyOf(RequestOptions options) {
  final data = options.data;
  if (data is String) return Map<String, dynamic>.from(jsonDecode(data) as Map);
  return Map<String, dynamic>.from(data as Map);
}

void main() {
  group('Hardened transport options', () {
    test('redirects are disabled and timeouts are bounded', () {
      final dio = Dio();
      WindscribeApiClient(dio: dio);
      expect(dio.options.followRedirects, isFalse);
      expect(dio.options.maxRedirects, 0);
      expect(dio.options.connectTimeout, isNotNull);
      expect(dio.options.receiveTimeout, isNotNull);
      expect(dio.options.validateStatus(302), isTrue);
    });

    test('host allowlist accepts only verified API and asset hosts', () {
      final client = WindscribeApiClient(dio: Dio());
      expect(
        client.candidatesFor('api.windscribe.com', asset: false),
        <String>['api.windscribe.com', 'api.totallyacdn.com'],
      );
      expect(
        client.candidatesFor('assets.windscribe.com', asset: true),
        <String>['assets.windscribe.com', 'assets.totallyacdn.com'],
      );
      expect(() => client.candidatesFor('evil.example.com', asset: false), throwsA(isA<AppError>()));
      expect(
        () => client.candidatesFor('dynamic-api-host.windscribe.com', asset: false),
        throwsA(isA<AppError>()),
      );
      // Asset and API allowlists are kept separate.
      expect(() => client.candidatesFor('assets.windscribe.com', asset: false), throwsA(isA<AppError>()));
      expect(() => client.candidatesFor('api.windscribe.com', asset: true), throwsA(isA<AppError>()));
    });

    test('3xx responses are rejected as redirects', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{}, statusCode: 302));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await expectLater(
        client.getSession('hash'),
        throwsA(
          isA<AppError>().having((e) => e.detail ?? '', 'detail', contains('redirect')),
        ),
      );
    });
  });

  group('Two-step login requests', () {
    test('login and session requests carry the verified query and body', () async {
      final adapter = FakeAdapter((options) async {
        if (options.uri.path.endsWith('AuthToken/login')) {
          return jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{'token': 'tok-123'},
          });
        }
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{
            'session_auth_hash': 'session-hash',
            'username': 'tester',
            'is_premium': 1,
            'status': 1,
            'traffic_used': 10,
            'traffic_max': -1,
            'loc_hash': 'ab12',
            'alc': <String>['us'],
          },
        });
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);

      final token = await client.loginToken(username: 'tester', password: 'secret');
      expect(token.secureToken, 'tok-123');
      final loginReq = adapter.requests.first;
      expect(loginReq.uri.host, 'api.windscribe.com');
      expect(loginReq.uri.path, '/AuthToken/login');
      expect(loginReq.uri.queryParameters['platform'], 'chrome');
      final time = loginReq.uri.queryParameters['time']!;
      expect(loginReq.uri.queryParameters['client_auth_hash'], WindscribeApiClient.clientAuthHash(time));
      expect(bodyOf(loginReq), <String, dynamic>{
        'username': 'tester',
        'password': 'secret',
      });

      final json = await client.createSession(
        username: 'tester',
        password: 'secret',
        secureToken: 'tok-123',
      );
      expect(json['data']['session_auth_hash'], 'session-hash');
      final sessionReq = adapter.requests[1];
      expect(sessionReq.uri.path, '/Session');
      expect(sessionReq.uri.queryParameters.containsKey('client_auth_hash'), isTrue);
      final body = bodyOf(sessionReq);
      expect(body['session_type_id'], 2);
      expect(body['secure_token'], 'tok-123');
      expect(body['secure_token_sig'], WindscribeApiClient.secureTokenSignature('tok-123'));
      expect(body.containsKey('2fa_code'), isFalse);
      expect(body.containsKey('captcha_solution'), isFalse);
      expect(body.containsKey('captcha_trail'), isFalse);
    });

    test('2FA and captcha fields are included only when provided', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{'session_auth_hash': 'h', 'username': 't'},
          }));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await client.createSession(
        username: 't',
        password: 'p',
        twoFactorCode: '123456',
        captchaSolution: 42,
        captchaTrail: const CaptchaTrail(x: <int>[1, 2, 42], y: <int>[3, 4, 5]),
      );
      final body = bodyOf(adapter.requests.first);
      expect(body['2fa_code'], '123456');
      expect(body['captcha_solution'], 42);
      expect(body['captcha_trail'], <String, dynamic>{
        'x': <int>[1, 2, 42],
        'y': <int>[3, 4, 5],
      });
    });
  });

  group('Authenticated endpoints', () {
    test('GET Session uses Bearer header and omits client_auth_hash', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{'session_auth_hash': 'session-hash', 'username': 'tester'},
          }));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await client.getSession('session-hash');
      final req = adapter.requests.first;
      expect(req.headers['Authorization'], 'Bearer session-hash');
      expect(req.uri.queryParameters.containsKey('client_auth_hash'), isFalse);
      expect(req.uri.queryParameters['platform'], 'chrome');
    });

    test('ServerCredentials are Base64 decoded after transport', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{
              'username': 'd3N1c2VyMTIz',
              'password': 'd3NwYXNzOjQ1Ng==',
            },
          }));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      final creds = await client.serverCredentials('session-hash');
      expect(creds.username, 'wsuser123');
      expect(creds.password, 'wspass:456');
      expect(adapter.requests.first.headers['Authorization'], 'Bearer session-hash');
    });

    test('server list uses asset host, no auth header, and includes alc', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{
            'data': <dynamic>[],
          }));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await client.serverList(isPremium: false, locHash: 'ab12', alc: <String>['de', 'us']);
      final req = adapter.requests.first;
      expect(req.uri.host, 'assets.windscribe.com');
      expect(req.uri.path, '/serverlist/chrome/0/ab12');
      expect(req.uri.queryParameters['alc'], 'de,us');
      expect(req.headers.containsKey('Authorization'), isFalse);
      expect(req.uri.queryParameters.containsKey('client_auth_hash'), isTrue);
    });
  });

  group('Error mapping and failover', () {
    test('API error codes map to typed AppError values', () async {
      final adapter = FakeAdapter((options) async => jsonResponse(<String, dynamic>{
            'errorCode': 702,
            'errorMessage': 'Invalid username or password',
          }));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await expectLater(
        client.loginToken(username: 'u', password: 'bad'),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.invalidCredentials)),
      );
      expect(mapWindscribeError(code: 701).code, AppErrorCode.sessionInvalid);
      expect(mapWindscribeError(code: 703).code, AppErrorCode.rateLimited);
      expect(mapWindscribeError(code: 704).code, AppErrorCode.sessionExpired);
      expect(mapWindscribeError(code: 705).code, AppErrorCode.notAvailable);
      expect(mapWindscribeError(code: 706).code, AppErrorCode.accountSuspended);
      expect(mapWindscribeError(code: 707).code, AppErrorCode.ipBlocked);
      expect(mapWindscribeError(code: 1337).code, AppErrorCode.authHashMissing);
      expect(mapWindscribeError(code: 700).code, AppErrorCode.sessionCreationFailed);
    });

    test('2FA responses are detected from the error message', () {
      final err = mapWindscribeError(code: 999, message: '2FA code is invalid');
      expect(err.code, AppErrorCode.twoFactorInvalid);
    });

    test('idempotent GET fails over to the approved backup host', () async {
      final adapter = FakeAdapter((options) async {
        if (options.uri.host == 'api.windscribe.com') {
          throw transportError(options);
        }
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{'session_auth_hash': 'session-hash', 'username': 'tester'},
        });
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await client.getSession('session-hash');
      expect(adapter.requests.map((r) => r.uri.host).toList(), <String>[
        'api.windscribe.com',
        'api.totallyacdn.com',
      ]);
    });

    test('non-idempotent POST login does not retry on another host', () async {
      final adapter = FakeAdapter((options) async {
        throw transportError(options, type: DioExceptionType.receiveTimeout);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await expectLater(
        client.loginToken(username: 'u', password: 'p'),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.timeout)),
      );
      expect(adapter.requests.length, 1);
    });

    test('both approved hosts failing reports the network error', () async {
      final adapter = FakeAdapter((options) async => throw transportError(options));
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio);
      await expectLater(
        client.getBestLocation('session-hash'),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.network)),
      );
      expect(adapter.requests.length, 2);
    });
  });
}
