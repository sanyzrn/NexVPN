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
      expect(mapWindscribeError(code: 708).code, AppErrorCode.authTokenInvalid);
      expect(mapWindscribeError(code: 1337).code, AppErrorCode.authHashMissing);
      expect(mapWindscribeError(code: 1340).code, AppErrorCode.twoFactorRequired);
      expect(mapWindscribeError(code: 1341).code, AppErrorCode.twoFactorInvalid);
      expect(mapWindscribeError(code: 700).code, AppErrorCode.sessionCreationFailed);
    });

    test('2FA responses are detected accurately from message and errorDescription', () {
      final invalidErr = mapWindscribeError(code: 999, message: '2FA code is invalid');
      expect(invalidErr.code, AppErrorCode.twoFactorInvalid);
      final reqErr = mapWindscribeError(code: 999, message: '2FA code required');
      expect(reqErr.code, AppErrorCode.twoFactorRequired);
      final captchaErr = mapWindscribeError(code: 999, message: 'Invalid captcha solution');
      expect(captchaErr.code, AppErrorCode.captchaFailed);
    });

    test('HTTP 503 cannot revoke a session via an embedded error code', () async {
      final adapter = FakeAdapter((options) async => options.uri.host == 'api.windscribe.com'
          ? jsonResponse({'errorCode': 701}, statusCode: 503)
          : jsonResponse({'data': {'username': 'tester'}}));
      final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter);
      await client.getSession('hash');
      expect(adapter.requests, hasLength(2));
    });

    test('HTTP 503 on GET fails over to backup host without fatal error', () async {
      final adapter = FakeAdapter((options) async {
        if (options.uri.host == 'api.windscribe.com') {
          return ResponseBody.fromString('Service Unavailable', 503);
        }
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{'session_auth_hash': 'session-hash', 'username': 'tester'},
        });
      });
      final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter);
      await client.getSession('session-hash');
      expect(adapter.requests.map((r) => r.uri.host).toList(), <String>[
        'api.windscribe.com',
        'api.totallyacdn.com',
      ]);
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
      final client = WindscribeApiClient(dio: dio, enableDynamicDiscovery: false);
      await expectLater(
        client.getBestLocation('session-hash'),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.network)),
      );
      expect(adapter.requests.length, 2);
    });

    test('429 pauses API across domains until Retry-After', () async {
      var now = DateTime.utc(2026);
      final adapter = FakeAdapter((_) async => ResponseBody.fromString(
          'busy', 429, headers: {'retry-after': ['45']}));
      final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter, now: () => now);
      for (final second in [0, 44, 45]) {
        now = DateTime.utc(2026).add(Duration(seconds: second));
        await expectLater(client.getSession('hash'), throwsA(isA<AppError>()
          .having((e) => e.code, 'code', AppErrorCode.rateLimited)));
        expect(adapter.requests.length, second == 45 ? 2 : 1);
      }
    });

    test('ambiguous connection error does not replay login', () async {
      final adapter = FakeAdapter((options) async => throw transportError(options));
      final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter);
      await expectLater(client.loginToken(username: 'u', password: 'p'), throwsA(isA<AppError>()));
      expect(adapter.requests, hasLength(1));
    });

    test('two HTML 503s reach validated discovery for GET', () async {
      final adapter = FakeAdapter((options) async => options.uri.host == 'api.ws-dynamic.org'
          ? jsonResponse({'data': {'username': 'tester', 'session_auth_hash': 'hash'}})
          : ResponseBody.fromString('<html>', 503, headers: {'content-type': ['application/json']}));
      final client = WindscribeApiClient(dio: Dio()..httpClientAdapter = adapter,
          dynamicDomainResolver: () async => 'ws-dynamic.org');
      await client.getSession('hash');
      expect(adapter.requests, hasLength(3));
    });

    test('POST login fails over on pre-send connection error and remembers working domain', () async {
      final adapter = FakeAdapter((options) async {
        if (options.uri.host == 'api.windscribe.com') {
          throw transportError(options, type: DioExceptionType.connectionTimeout);
        }
        return jsonResponse(<String, dynamic>{
          'data': <String, dynamic>{'token': 'tok-backup'},
        });
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final client = WindscribeApiClient(dio: dio, enableDynamicDiscovery: false);

      final res = await client.loginToken(username: 'u', password: 'p');
      expect(res.secureToken, 'tok-backup');
      expect(adapter.requests.map((r) => r.uri.host).toList(), <String>[
        'api.windscribe.com',
        'api.totallyacdn.com',
      ]);

      // Subsequent request goes directly to the working backup domain first.
      await client.getSession('session-hash');
      expect(adapter.requests.last.uri.host, 'api.totallyacdn.com');
    });

    test('DoH TXT discovery resolves dynamic API domain when static hosts are blocked', () async {
      final apiAdapter = FakeAdapter((options) async {
        if (options.uri.host == 'api.windscribe.com' || options.uri.host == 'api.totallyacdn.com') {
          throw transportError(options, type: DioExceptionType.connectionError);
        }
        if (options.uri.host == 'api.ws-dynamic.org') {
          return jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{'session_auth_hash': 'h', 'username': 'tester'},
          });
        }
        throw transportError(options);
      });
      final dohAdapter = FakeAdapter((options) async {
        expect(options.uri.queryParameters['name'], 'dynamic-api-host.windscribe.com');
        expect(options.uri.queryParameters['type'], 'TXT');
        return jsonResponse(<String, dynamic>{
          'Status': 0,
          'Answer': <Map<String, dynamic>>[
            <String, dynamic>{'name': 'dynamic-api-host.windscribe.com.', 'type': 16, 'data': '"ws-dynamic.org"'},
          ],
        });
      });
      final client = WindscribeApiClient(
        dio: Dio()..httpClientAdapter = apiAdapter,
        dohDio: Dio()..httpClientAdapter = dohAdapter,
      );

      await client.getSession('h');
      expect(apiAdapter.requests.map((r) => r.uri.host).toList(), <String>[
        'api.windscribe.com',
        'api.totallyacdn.com',
        'api.ws-dynamic.org',
      ]);
      expect(client.activeExtraApiDomains, <String>['api.ws-dynamic.org', 'assets.ws-dynamic.org']);

      // Subsequent call remembers the working dynamic domain first without re-querying DoH.
      final dohCountBefore = dohAdapter.requests.length;
      await client.getSession('h');
      expect(apiAdapter.requests.last.uri.host, 'api.ws-dynamic.org');
      expect(dohAdapter.requests.length, dohCountBefore);
    });

    test('validateDynamicBaseDomain rejects unsafe TXT payloads', () {
      expect(WindscribeApiClient.validateDynamicBaseDomain('"ws-dynamic.org"'), 'ws-dynamic.org');
      expect(WindscribeApiClient.validateDynamicBaseDomain('WS-Dynamic.Org.'), 'ws-dynamic.org');
      expect(WindscribeApiClient.validateDynamicBaseDomain('"1.2.3.4"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"https://evil.org"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"evil.org/path"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"evil.org:8443"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"*.evil.org"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"localhost"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"router.local"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('"api.ws-dynamic.org"'), isNull);
      expect(WindscribeApiClient.validateDynamicBaseDomain('""'), isNull);
    });

    test('all static and dynamic hosts failing reports tlsError when cert fails', () async {
      final adapter = FakeAdapter(
        (options) async => throw transportError(options, type: DioExceptionType.badCertificate),
      );
      final client = WindscribeApiClient(
        dio: Dio()..httpClientAdapter = adapter,
        dynamicDomainResolver: () async => null,
      );
      await expectLater(
        client.getSession('h'),
        throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.tlsError)),
      );
    });
  });
}
