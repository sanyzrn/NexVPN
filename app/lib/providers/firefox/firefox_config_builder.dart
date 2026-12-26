import 'dart:convert';

import '../../core/config/singbox_config_builder.dart';
import 'firefox_constants.dart';

/// Builds hardened sing-box configs for Firefox IP Protection's HTTPS CONNECT
/// proxy authenticated with a Guardian ProxyPass bearer JWT.
///
/// The token is injected only into the `Proxy-Authorization` header of the
/// HTTP outbound and never into logs, URLs, or config metadata fields.
class FirefoxConfigBuilder {
  static const String proxyTag = SingboxConfigBuilder.proxyTag;
  static const String directTag = SingboxConfigBuilder.directTag;
  static const String defaultProbeTarget = SingboxConfigBuilder.defaultProbeTarget;
  static const String defaultTunAddress = SingboxConfigBuilder.defaultTunAddress;
  static const String defaultTunAddressV6 = SingboxConfigBuilder.defaultTunAddressV6;
  static const int maxSiblingHosts = 4;

  static const List<String> remoteDomains = <String>[
    ...FirefoxConstants.controlPlaneDomains,
    ...SingboxConfigBuilder.connectivityCheckDomains,
  ];

  Map<String, dynamic> build({
    required String hostname,
    required String bearerToken,
    int port = FirefoxConstants.defaultPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
    bool includeTun = true,
  }) {
    final token = bearerToken.trim();
    if (token.isEmpty || token.length > 8192 || token != bearerToken || token.codeUnits.any((c) => c < 33 || c > 126)) {
      throw ArgumentError('A valid proxy bearer token is required.');
    }
    if (!FirefoxConstants.supportedPorts.contains(port)) {
      throw ArgumentError.value(port, 'port', 'Only Firefox proxy ports 443 and 2499 are supported.');
    }
    final hosts = <String>[];
    void addHost(String raw) {
      final h = raw.trim().toLowerCase();
      if (h.isEmpty || hosts.contains(h) || hosts.length >= maxSiblingHosts) return;
      if (h.length > 253 ||
          h.contains('..') ||
          !RegExp(r'^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$').hasMatch(h)) {
        throw ArgumentError.value(raw, 'hostname', 'Invalid proxy hostname.');
      }
      hosts.add(h);
    }

    addHost(hostname);
    for (final sibling in siblingHostnames) {
      addHost(sibling);
    }
    if (hosts.isEmpty) {
      throw ArgumentError.value(hostname, 'hostname', 'A proxy hostname is required.');
    }

    final chosenTun = (tunAddress == null || tunAddress.trim().isEmpty)
        ? defaultTunAddress
        : tunAddress.trim();

    final domains = <String>{
      ...remoteDomains,
      for (final d in extraRemoteDomains)
        if (d.trim().isNotEmpty) d.trim().toLowerCase(),
    }.toList(growable: false);

    final outbounds = <Map<String, dynamic>>[];
    if (hosts.length > 1) {
      final memberTags = <String>[];
      for (var i = 0; i < hosts.length; i++) {
        final tag = 'ff-${i + 1}';
        memberTags.add(tag);
        outbounds.add(_httpOutbound(tag: tag, host: hosts[i], port: port, bearerToken: token));
      }
      outbounds.add(<String, dynamic>{
        'type': 'urltest',
        'tag': proxyTag,
        'outbounds': memberTags,
        'url': 'https://cp.cloudflare.com/generate_204',
        'interval': '2m',
        'tolerance': 200,
        'interrupt_exist_connections': false,
      });
    } else {
      outbounds.add(_httpOutbound(tag: proxyTag, host: hosts.first, port: port, bearerToken: token));
    }
    outbounds.add(<String, dynamic>{'type': 'direct', 'tag': directTag});

    return <String, dynamic>{
      'log': <String, dynamic>{'level': 'warn', 'timestamp': true},
      'dns': <String, dynamic>{
        'servers': <Map<String, dynamic>>[
          <String, dynamic>{
            'tag': 'remote-dns',
            'type': 'https',
            'server': '1.1.1.1',
            'detour': proxyTag,
          },
          <String, dynamic>{
            'tag': 'fake-dns',
            'type': 'fakeip',
            'inet4_range': '198.18.0.0/15',
          },
          <String, dynamic>{'tag': 'bootstrap-dns', 'type': 'local'},
        ],
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'query_type': <String>['AAAA'],
            'action': 'predefined',
            'rcode': 'NOERROR',
          },
          <String, dynamic>{
            'domain': domains,
            'server': 'remote-dns',
          },
          <String, dynamic>{
            'query_type': <String>['A'],
            'server': 'fake-dns',
            'rewrite_ttl': 60,
          },
        ],
        'final': 'remote-dns',
        'strategy': 'ipv4_only',
      },
      'inbounds': includeTun
          ? <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'tun',
                'tag': 'tun-in',
                'address': <String>[chosenTun, defaultTunAddressV6],
                'mtu': 1400,
                'auto_route': true,
                'strict_route': true,
                'stack': 'gvisor',
              },
            ]
          : <Map<String, dynamic>>[],
      'outbounds': outbounds,
      'route': <String, dynamic>{
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{'action': 'sniff'},
          <String, dynamic>{'protocol': 'dns', 'action': 'hijack-dns'},
          <String, dynamic>{'port': 53, 'action': 'hijack-dns'},
          <String, dynamic>{'network': 'udp', 'action': 'reject'},
          <String, dynamic>{'ip_is_private': true, 'outbound': directTag},
        ],
        'final': proxyTag,
        'auto_detect_interface': true,
        'default_domain_resolver': 'bootstrap-dns',
      },
    };
  }

  Map<String, dynamic> _httpOutbound({
    required String tag,
    required String host,
    required int port,
    required String bearerToken,
  }) =>
      <String, dynamic>{
        'type': 'http',
        'tag': tag,
        'server': host,
        'server_port': port,
        'headers': <String, String>{'Proxy-Authorization': 'Bearer $bearerToken'},
        'connect_timeout': '4s',
        'domain_resolver': 'bootstrap-dns',
        'tls': <String, dynamic>{
          'enabled': true,
          'server_name': host,
          'insecure': false,
        },
      };

  String buildJson({
    required String hostname,
    required String bearerToken,
    int port = FirefoxConstants.defaultPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
    bool includeTun = true,
  }) =>
      jsonEncode(build(
        hostname: hostname,
        bearerToken: bearerToken,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
        tunAddress: tunAddress,
        includeTun: includeTun,
      ));

  String buildProbeJson({
    required String hostname,
    required String bearerToken,
    int port = FirefoxConstants.defaultPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
  }) =>
      buildJson(
        hostname: hostname,
        bearerToken: bearerToken,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
        includeTun: false,
      );
}
