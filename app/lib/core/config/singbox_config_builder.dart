import 'dart:convert';

/// Builds the verified sing-box v1.14.4 configuration for Windscribe's
/// HTTPS CONNECT proxy.
///
/// The generated JSON keeps UDP rejection after DNS hijack so browsers fall
/// back from QUIC to TCP instead of stalling. It also pins the proxy
/// hostname's DNS resolution to the direct local DNS transport, which avoids
/// a DNS bootstrap loop (the remote DNS goes through the proxy).
class SingboxConfigBuilder {
  static const String proxyTag = 'proxy';
  static const String directTag = 'direct';
  static const String defaultProbeTarget = 'cp.cloudflare.com';

  static const int proxyPort = 443;

  /// Exact verified control-plane hosts. Keep in sync with
  /// `WindscribeConstants.apiHosts` / `assetHosts`.
  static const List<String> apiBypassDomains = <String>[
    'api.windscribe.com',
    'assets.windscribe.com',
    'api.totallyacdn.com',
    'assets.totallyacdn.com',
  ];

  /// Full TUN configuration for the platform tunnel.
  Map<String, dynamic> build({
    required String hostname,
    required String username,
    required String password,
    bool includeTun = true,
  }) {
    final domains = <String>[...apiBypassDomains];
    final host = hostname.trim().toLowerCase();
    if (host.isNotEmpty && !domains.contains(host)) {
      domains.add(host);
    }

    return <String, dynamic>{
      'log': <String, dynamic>{
        'level': 'warn',
        'timestamp': true,
      },
      'dns': <String, dynamic>{
        'servers': <Map<String, dynamic>>[
          <String, dynamic>{
            'tag': 'remote-dns',
            'type': 'https',
            'server': '1.1.1.1',
            'detour': proxyTag,
          },
          <String, dynamic>{
            'tag': 'local-dns',
            'type': 'https',
            'server': '1.1.1.1',
          },
        ],
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain': domains,
            'server': 'local-dns',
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
                // Avoid 172.19.0.0/20 (WSL vEthernet) and 172.19.127.x (Speedo),
                // which already exist on some Windows hosts and make TUN setup fail.
                'address': <String>['172.26.142.1/30'],
                'mtu': 1400,
                'auto_route': true,
                'strict_route': true,
                'stack': 'gvisor',
              },
            ]
          : <Map<String, dynamic>>[],
      'outbounds': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'http',
          'tag': proxyTag,
          'server': hostname,
          'server_port': proxyPort,
          'username': username,
          'password': password,
          'domain_resolver': 'local-dns',
          'tls': <String, dynamic>{
            'enabled': true,
            'server_name': hostname,
            'insecure': false,
          },
        },
        <String, dynamic>{
          'type': 'direct',
          'tag': directTag,
        },
      ],
      'route': <String, dynamic>{
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{'action': 'sniff'},
          <String, dynamic>{
            'protocol': 'dns',
            'action': 'hijack-dns',
          },
          <String, dynamic>{
            'network': 'udp',
            'action': 'reject',
          },
          <String, dynamic>{
            'ip_is_private': true,
            'outbound': directTag,
          },
          <String, dynamic>{
            'domain': domains,
            'outbound': directTag,
          },
        ],
        'final': proxyTag,
        'auto_detect_interface': true,
      },
    };
  }

  String buildJson({
    required String hostname,
    required String username,
    required String password,
    bool includeTun = true,
  }) =>
      jsonEncode(build(
        hostname: hostname,
        username: username,
        password: password,
        includeTun: includeTun,
      ));

  /// Probe-only config used by the Android helper: same outbounds and DNS
  /// setup, no TUN inbound.
  String buildProbeJson({
    required String hostname,
    required String username,
    required String password,
  }) =>
      buildJson(
        hostname: hostname,
        username: username,
        password: password,
        includeTun: false,
      );
}
