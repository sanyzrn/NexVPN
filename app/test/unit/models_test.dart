import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/providers/windscribe/windscribe_models.dart';

void main() {
  group('Base64 ServerCredentials', () {
    test('decodes username and password', () {
      final creds = WindscribeModels.parseProxyCredentials(<String, dynamic>{
        'data': <String, dynamic>{
          'username': 'd3N1c2VyMTIz',
          'password': 'd3NwYXNzOjQ1Ng==',
        },
      });
      expect(creds.username, 'wsuser123');
      expect(creds.password, 'wspass:456');
    });

    test('rejects invalid Base64', () {
      expect(
        () => WindscribeModels.decodeBase64('%%%not-base64%%%'),
        throwsA(isA<AppError>()),
      );
    });
  });

  group('Session parsing', () {
    test('parses premium flag, quota, alc, and falls back to stored hash', () {
      final session = WindscribeModels.parseSession(<String, dynamic>{
        'data': <String, dynamic>{
          'username': 'tester',
          'is_premium': 1,
          'status': 1,
          'traffic_used': 100,
          'traffic_max': -1,
          'loc_hash': 'ab12',
          'alc': <String>['us', 'de'],
        },
      }, fallbackSessionHash: 'stored-hash');
      expect(session.username, 'tester');
      expect(session.sessionAuthHash, 'stored-hash');
      expect(session.isPremium, isTrue);
      expect(session.isUnlimited, isTrue);
      expect(session.alc, <String>['us', 'de']);
    });
  });

  group('Server list parsing and filtering', () {
    Map<String, dynamic> sampleServerList() => <String, dynamic>{
          'data': <dynamic>[
            <String, dynamic>{
              'country_code': 'DE',
              'name': 'Germany',
              'status': 1,
              'premium_only': 0,
              'groups': <dynamic>[
                <String, dynamic>{
                  'id': 10,
                  'city': 'Frankfurt',
                  'nick': 'fra',
                  'pro': 0,
                  'health': 3,
                  'hosts': <dynamic>[
                    <String, dynamic>{'hostname': 'fra1.example.com', 'weight': 10, 'health': 2},
                    <String, dynamic>{'hostname': 'fra2.example.com', 'weight': 5, 'health': 1},
                  ],
                },
                <String, dynamic>{
                  'id': 11,
                  'city': 'Berlin',
                  'nick': 'ber',
                  'pro': 1,
                  'health': 2,
                  'hosts': <dynamic>[
                    <String, dynamic>{'hostname': 'ber1.example.com', 'weight': 8, 'health': 2},
                  ],
                },
                <String, dynamic>{
                  'id': 12,
                  'city': 'Empty',
                  'nick': 'emp',
                  'pro': 0,
                  'health': 0,
                  'hosts': <dynamic>[],
                },
              ],
            },
            <String, dynamic>{
              'country_code': 'XX',
              'name': 'Disabled Land',
              'status': 0,
              'premium_only': 0,
              'groups': <dynamic>[
                <String, dynamic>{
                  'id': 20,
                  'city': 'Nowhere',
                  'nick': 'now',
                  'pro': 0,
                  'health': 1,
                  'hosts': <dynamic>[
                    <String, dynamic>{'hostname': 'off.example.com', 'weight': 1, 'health': 1},
                  ],
                },
              ],
            },
          ],
        };

    test('parses locations, datacenters, and hosts', () {
      final list = WindscribeModels.parseServerList(sampleServerList());
      expect(list.locations.length, 2);
      expect(list.locations.first.dataCenters.length, 3);
      expect(list.locations.first.dataCenters.first.hosts.length, 2);
    });

    test('free accounts get Pro datacenters locked, disabled and empty dropped', () {
      final list = WindscribeModels.parseServerList(sampleServerList());
      final nodes = list.toNodes(isPremium: false, locHash: 'ab12', allowList: const []);
      final hostnames = nodes.map((n) => n.hostname).toList();
      expect(hostnames, containsAll(<String>['fra1.example.com', 'fra2.example.com', 'ber1.example.com']));
      expect(hostnames, isNot(contains('off.example.com')));
      expect(hostnames.length, 3);
      expect(nodes.firstWhere((n) => n.hostname == 'fra1.example.com').locked, isFalse);
      expect(nodes.firstWhere((n) => n.hostname == 'ber1.example.com').locked, isTrue);
    });

    test('premium accounts unlock Pro datacenters', () {
      final list = WindscribeModels.parseServerList(sampleServerList());
      final nodes = list.toNodes(isPremium: true, locHash: 'ab12', allowList: const []);
      expect(nodes.every((n) => !n.locked), isTrue);
    });

    test('alc allow-list unlocks matching Pro locations for free accounts', () {
      final list = WindscribeModels.parseServerList(sampleServerList());
      final byCountry = list.toNodes(isPremium: false, locHash: 'ab12', allowList: <String>['DE']);
      expect(byCountry.firstWhere((n) => n.hostname == 'ber1.example.com').locked, isFalse);
      final byNick = list.toNodes(isPremium: false, locHash: 'ab12', allowList: <String>['ber']);
      expect(byNick.firstWhere((n) => n.hostname == 'ber1.example.com').locked, isFalse);
    });
  });

  group('Weighted host selection', () {
    test('prefers healthy hosts over unhealthy high-weight hosts', () {
      const hosts = <ServerHost>[
        ServerHost(hostname: 'sick.example.com', weight: 100, health: 0),
        ServerHost(hostname: 'sick2.example.com', weight: 100, health: 0),
      ];
      expect(selectWeightedHost(hosts, random: Random(1)).hostname, startsWith('sick'));

      const mixed = <ServerHost>[
        ServerHost(hostname: 'sick.example.com', weight: 100, health: 0),
        ServerHost(hostname: 'healthy.example.com', weight: 1, health: 1),
      ];
      for (var seed = 0; seed < 20; seed++) {
        expect(selectWeightedHost(mixed, random: Random(seed)).hostname, 'healthy.example.com');
      }
    });

    test('higher weight is selected more often among healthy hosts', () {
      const hosts = <ServerHost>[
        ServerHost(hostname: 'heavy.example.com', weight: 9, health: 1),
        ServerHost(hostname: 'light.example.com', weight: 1, health: 1),
      ];
      final rng = Random(7);
      var heavy = 0;
      for (var i = 0; i < 200; i++) {
        if (selectWeightedHost(hosts, random: rng).hostname == 'heavy.example.com') heavy++;
      }
      expect(heavy, greaterThan(140));
    });

    test('single host and empty list behavior', () {
      expect(
        selectWeightedHost(const <ServerHost>[ServerHost(hostname: 'only.example.com', weight: 0, health: 0)]).hostname,
        'only.example.com',
      );
      expect(() => selectWeightedHost(const <ServerHost>[]), throwsArgumentError);
    });
  });

  group('Best location parsing', () {
    test('parses best location fields', () {
      final best = WindscribeModels.parseBestLocation(<String, dynamic>{
        'data': <String, dynamic>{
          'dc_id': 7,
          'server_id': 3,
          'hostname': 'fra1.example.com',
          'city_name': 'Frankfurt',
          'location_name': 'Germany',
          'country_code': 'DE',
          'short_name': 'fra',
        },
      });
      expect(best, isNotNull);
      expect(best!.hostname, 'fra1.example.com');
      expect(best.cityName, 'Frankfurt');
      expect(best.countryCode, 'DE');
    });
  });
}
