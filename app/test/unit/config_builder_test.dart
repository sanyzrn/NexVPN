import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/config/singbox_config_builder.dart';

void main() {
  final builder = SingboxConfigBuilder();
  Map<String, dynamic> build({bool includeTun = true}) => builder.build(
        hostname: 'fra1.windscribe.example',
        username: 'decoded-user',
        password: 'decoded-pass',
        includeTun: includeTun,
      );

  test('proxy outbound uses TLS 443, decoded credentials, and strict TLS', () {
    final config = build();
    final outbounds = config['outbounds'] as List;
    final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy') as Map<String, dynamic>;
    expect(proxy['type'], 'http');
    expect(proxy['server'], 'fra1.windscribe.example');
    expect(proxy['server_port'], 443);
    expect(proxy['username'], 'decoded-user');
    expect(proxy['password'], 'decoded-pass');
    expect(proxy['domain_resolver'], 'local-dns');
    final tls = proxy['tls'] as Map<String, dynamic>;
    expect(tls['enabled'], isTrue);
    expect(tls['server_name'], 'fra1.windscribe.example');
    expect(tls['insecure'], isFalse);
    expect(outbounds.any((o) => o['type'] == 'direct' && o['tag'] == 'direct'), isTrue);
  });

  test('TUN inbound matches the verified template', () {
    final config = build();
    final inbound = (config['inbounds'] as List).single as Map<String, dynamic>;
    expect(inbound['type'], 'tun');
    expect(inbound['tag'], 'tun-in');
    expect(inbound['address'], <String>['172.26.142.1/30']);
    expect(inbound['mtu'], 1400);
    expect(inbound['auto_route'], isTrue);
    expect(inbound['strict_route'], isTrue);
    expect(inbound['stack'], 'gvisor');
    expect((build(includeTun: false)['inbounds'] as List), isEmpty);
  });

  test('route rejects UDP after DNS hijack and bypasses API domains', () {
    final config = build();
    final route = config['route'] as Map<String, dynamic>;
    final rules = (route['rules'] as List).cast<Map<String, dynamic>>();
    final sniffIndex = rules.indexWhere((r) => r['action'] == 'sniff');
    final hijackIndex = rules.indexWhere((r) => r['action'] == 'hijack-dns');
    final udpRejectIndex = rules.indexWhere((r) => r['network'] == 'udp' && r['action'] == 'reject');
    expect(sniffIndex, greaterThanOrEqualTo(0));
    expect(hijackIndex, greaterThan(sniffIndex));
    expect(udpRejectIndex, greaterThan(hijackIndex));
    expect(rules[hijackIndex]['protocol'], 'dns');
    expect(rules.any((r) => r['ip_is_private'] == true && r['outbound'] == 'direct'), isTrue);
    final bypass = rules.firstWhere((r) => r['outbound'] == 'direct' && r['domain'] is List);
    final domains = (bypass['domain'] as List).cast<String>();
    expect(domains, containsAll(<String>[
      'api.windscribe.com',
      'assets.windscribe.com',
      'api.totallyacdn.com',
      'assets.totallyacdn.com',
    ]));
    expect(route['final'], 'proxy');
    expect(route['auto_detect_interface'], isTrue);
  });

  test('DNS config routes API and proxy host through local-dns without loop', () {
    final config = build();
    final dns = config['dns'] as Map<String, dynamic>;
    final servers = (dns['servers'] as List).cast<Map<String, dynamic>>();
    final remote = servers.firstWhere((s) => s['tag'] == 'remote-dns');
    final local = servers.firstWhere((s) => s['tag'] == 'local-dns');
    expect(remote['type'], 'https');
    expect(remote['server'], '1.1.1.1');
    expect(remote['detour'], 'proxy');
    expect(local['type'], 'https');
    expect(local.containsKey('detour'), isFalse);
    expect(dns['final'], 'remote-dns');
    expect(dns['strategy'], 'ipv4_only');
    final rules = (dns['rules'] as List).cast<Map<String, dynamic>>();
    final bypass = rules.firstWhere((r) => r['server'] == 'local-dns');
    final domains = (bypass['domain'] as List).cast<String>();
    expect(domains, contains('api.windscribe.com'));
    expect(domains, contains('assets.windscribe.com'));
    expect(domains, contains('fra1.windscribe.example'), reason: 'proxy host must not loop through proxy DNS');
  });

  test('generated JSON is valid and probe config has no TUN inbound', () {
    final json = builder.buildJson(
      hostname: 'fra1.windscribe.example',
      username: 'u',
      password: 'p',
    );
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    expect(decoded['outbounds'], isNotEmpty);
    final probe = jsonDecode(builder.buildProbeJson(
      hostname: 'fra1.windscribe.example',
      username: 'u',
      password: 'p',
    )) as Map<String, dynamic>;
    expect(probe['inbounds'], isEmpty);
    expect(probe['outbounds'], isNotEmpty);
  });
}
