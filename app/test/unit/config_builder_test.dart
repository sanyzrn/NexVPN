import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/config/singbox_config_builder.dart';

void main() {
  final builder = SingboxConfigBuilder();
  Map<String, dynamic> build({
    bool includeTun = true,
    List<String> siblingHostnames = const <String>[],
  }) =>
      builder.build(
        hostname: 'fra1.windscribe.example',
        username: 'decoded-user',
        password: 'decoded-pass',
        siblingHostnames: siblingHostnames,
        includeTun: includeTun,
      );

  test('single proxy outbound uses TLS 443, connect_timeout, and strict TLS', () {
    final config = build();
    final outbounds = (config['outbounds'] as List).cast<Map<String, dynamic>>();
    final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy');
    expect(proxy['type'], 'http');
    expect(proxy['server'], 'fra1.windscribe.example');
    expect(proxy['server_port'], 443);
    expect(proxy['username'], 'decoded-user');
    expect(proxy['password'], 'decoded-pass');
    expect(proxy['connect_timeout'], '4s');
    expect(proxy['domain_resolver'], 'bootstrap-dns');
    final tls = proxy['tls'] as Map<String, dynamic>;
    expect(tls['enabled'], isTrue);
    expect(tls['server_name'], 'fra1.windscribe.example');
    expect(tls['insecure'], isFalse);
    expect(outbounds.any((o) => o['type'] == 'direct' && o['tag'] == 'direct'), isTrue);
  });

  test('multiple siblings create a urltest group without falling back to direct', () {
    final config = build(
      siblingHostnames: const <String>[
        'fra1.windscribe.example',
        'fra2.windscribe.example',
        'fra3.windscribe.example',
      ],
    );
    final outbounds = (config['outbounds'] as List).cast<Map<String, dynamic>>();
    final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy');
    expect(proxy['type'], 'urltest');
    final members = (proxy['outbounds'] as List).cast<String>();
    expect(members, <String>['ws-1', 'ws-2', 'ws-3']);
    expect(members, isNot(contains('direct')));
    expect(proxy['interrupt_exist_connections'], isFalse);
    expect(proxy['tolerance'], 200);
    for (final tag in members) {
      final member = outbounds.firstWhere((o) => o['tag'] == tag);
      expect(member['type'], 'http');
      final tls = member['tls'] as Map<String, dynamic>;
      expect(tls['enabled'], isTrue);
      expect(tls['insecure'], isFalse);
      expect(tls['server_name'], member['server']);
    }
  });

  test('TUN inbound captures IPv4 and IPv6', () {
    final config = build();
    final inbound = (config['inbounds'] as List).single as Map<String, dynamic>;
    expect(inbound['type'], 'tun');
    expect(inbound['tag'], 'tun-in');
    expect(inbound['address'], <String>['172.26.142.1/30', 'fdfe:dcba:9876::1/126']);
    expect(inbound['mtu'], 1400);
    expect(inbound['auto_route'], isTrue);
    expect(inbound['strict_route'], isTrue);
    expect(inbound['stack'], 'gvisor');
    expect((build(includeTun: false)['inbounds'] as List), isEmpty);
  });

  test('route hijacks DNS protocol and port 53, then rejects UDP', () {
    final config = build();
    final route = config['route'] as Map<String, dynamic>;
    final rules = (route['rules'] as List).cast<Map<String, dynamic>>();
    final sniffIndex = rules.indexWhere((r) => r['action'] == 'sniff');
    final dnsProtoIndex = rules.indexWhere((r) => r['protocol'] == 'dns' && r['action'] == 'hijack-dns');
    final dnsPortIndex = rules.indexWhere((r) => r['port'] == 53 && r['action'] == 'hijack-dns');
    final udpRejectIndex = rules.indexWhere((r) => r['network'] == 'udp' && r['action'] == 'reject');
    expect(sniffIndex, greaterThanOrEqualTo(0));
    expect(dnsProtoIndex, greaterThan(sniffIndex));
    expect(dnsPortIndex, greaterThan(sniffIndex));
    expect(udpRejectIndex, greaterThan(dnsProtoIndex));
    expect(udpRejectIndex, greaterThan(dnsPortIndex));
    expect(rules.any((r) => r['ip_is_private'] == true && r['outbound'] == 'direct'), isTrue);
    expect(route['final'], 'proxy');
    expect(route['auto_detect_interface'], isTrue);
    expect(route['default_domain_resolver'], 'bootstrap-dns');
  });

  test('DNS uses FakeIP for A, NOERROR for AAAA, and remote-dns via proxy (no direct DoH)', () {
    final config = build();
    final dns = config['dns'] as Map<String, dynamic>;
    final servers = (dns['servers'] as List).cast<Map<String, dynamic>>();
    final remote = servers.firstWhere((s) => s['tag'] == 'remote-dns');
    final fake = servers.firstWhere((s) => s['tag'] == 'fake-dns');
    final bootstrap = servers.firstWhere((s) => s['tag'] == 'bootstrap-dns');
    expect(remote['type'], 'https');
    expect(remote['server'], '1.1.1.1');
    expect(remote['detour'], 'proxy');
    expect(fake['type'], 'fakeip');
    expect(fake['inet4_range'], '198.18.0.0/15');
    expect(bootstrap['type'], 'local');
    expect(servers.any((s) => s['type'] == 'https' && s['detour'] == null), isFalse,
        reason: 'direct ISP 1.1.1.1:443 DoH caused TLS handshake failures');
    expect(dns['final'], 'remote-dns');
    expect(dns['strategy'], 'ipv4_only');
    expect(config.containsKey('experimental'), isFalse,
        reason: 'FakeIP must stay strictly in memory with no cache_file');

    final rules = (dns['rules'] as List).cast<Map<String, dynamic>>();
    expect(rules.first['query_type'], <String>['AAAA']);
    expect(rules.first['action'], 'predefined');
    expect(rules.first['rcode'], 'NOERROR');
    final remoteRule = rules.firstWhere((r) => r['server'] == 'remote-dns');
    expect((remoteRule['domain'] as List).cast<String>(), containsAll(<String>[
      'api.windscribe.com',
      'assets.windscribe.com',
      'msftncsi.com',
      'msftconnecttest.com',
    ]));
    final fakeRule = rules.firstWhere((r) => r['server'] == 'fake-dns');
    expect(fakeRule['query_type'], <String>['A']);
    expect(fakeRule['rewrite_ttl'], 60);
  });

  test('generated JSON is valid and probe config has no TUN inbound', () {
    final json = builder.buildJson(
      hostname: 'fra1.windscribe.example',
      username: 'u',
      password: 'p',
      siblingHostnames: const <String>['fra2.windscribe.example'],
    );
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    expect(decoded['outbounds'], isNotEmpty);
    final probe = jsonDecode(builder.buildProbeJson(
      hostname: 'fra1.windscribe.example',
      username: 'u',
      password: 'p',
      siblingHostnames: const <String>['fra2.windscribe.example'],
    )) as Map<String, dynamic>;
    expect(probe['inbounds'], isEmpty);
    expect(probe['outbounds'], isNotEmpty);
  });

  test('supports verified port 9443 and rejects unverified ports', () {
    final cfg9443 = builder.build(
      hostname: 'fra1.windscribe.example',
      username: 'u',
      password: 'p',
      port: 9443,
    );
    final outbounds = (cfg9443['outbounds'] as List).cast<Map<String, dynamic>>();
    final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy');
    expect(proxy['server_port'], 9443);

    for (final invalid in <int>[80, 8080, 8443, 0, 65536]) {
      expect(
        () => builder.build(
          hostname: 'fra1.windscribe.example',
          username: 'u',
          password: 'p',
          port: invalid,
        ),
        throwsArgumentError,
      );
    }

    expect(ProxyPortMode.auto.candidatePorts(), <int>[443, 9443]);
    expect(ProxyPortMode.auto.candidatePorts(preferredWorkingPort: 9443), <int>[9443, 443]);
    expect(ProxyPortMode.port443.candidatePorts(preferredWorkingPort: 9443), <int>[443]);
    expect(ProxyPortMode.port9443.candidatePorts(preferredWorkingPort: 443), <int>[9443]);
  });
}
