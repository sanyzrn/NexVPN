import 'dart:convert';

/// Builds the sing-box v1.14.4 configuration for Windscribe's HTTPS CONNECT
/// proxy.
///
/// Key reliability choices (informed by real ISP failure logs):
/// - App DNS uses in-memory FakeIP (`198.18.0.0/15`, no `cache_file`) instead
///   of direct ISP-side `https://1.1.1.1:443` DoH lookups, eliminating TLS
///   handshake failures and ISP sinkhole IPs (e.g. `10.10.34.36`).
/// - `AAAA` queries return predefined `NOERROR` so dual-stack hosts never stall
///   or leak over IPv6 while using an IPv4-only HTTPS proxy.
/// - Windscribe API and Windows connectivity-check domains resolve through
///   `remote-dns` (DoH `1.1.1.1` detoured through `proxy`).
/// - Proxy outbound hostnames are pre-resolved to IPv4 literals by the Go core
///   before tunnel startup (with `tls.server_name` strictly preserved); the
///   `bootstrap-dns` (`type: local`) resolver is only a fallback if a sibling
///   host could not be pre-resolved.
/// - Multiple healthy sibling hosts in the same datacenter are grouped in a
///   single `urltest` outbound tagged `proxy` (never falling back to `direct`)
///   so failover happens inside one tunnel without restarting WinTUN/VPN.
/// Verified Windscribe HTTPS proxy port mode.
/// Only `443` and `9443` are supported in `Windscribe/browser-extension-mv3`.
enum ProxyPortMode {
  auto,
  port443,
  port9443;

  List<int> candidatePorts({int? preferredWorkingPort}) {
    switch (this) {
      case ProxyPortMode.port443:
        return const <int>[443];
      case ProxyPortMode.port9443:
        return const <int>[9443];
      case ProxyPortMode.auto:
        if (preferredWorkingPort == 9443) {
          return const <int>[9443, 443];
        }
        return const <int>[443, 9443];
    }
  }

  int get primaryPort => this == ProxyPortMode.port9443 ? 9443 : 443;

  String get storageValue => switch (this) {
        ProxyPortMode.auto => 'auto',
        ProxyPortMode.port443 => '443',
        ProxyPortMode.port9443 => '9443',
      };

  static ProxyPortMode fromStorage(String? value) => switch (value) {
        '443' => ProxyPortMode.port443,
        '9443' => ProxyPortMode.port9443,
        _ => ProxyPortMode.auto,
      };
}

class SingboxConfigBuilder {
  static const String proxyTag = 'proxy';
  static const String directTag = 'direct';
  static const String defaultProbeTarget = 'cp.cloudflare.com';
  static const String secondaryProbeTarget = 'connectivitycheck.gstatic.com';

  static const int proxyPort = 443;
  static const int altProxyPort = 9443;
  static const List<int> supportedPorts = <int>[proxyPort, altProxyPort];
  static const int maxSiblingHosts = 10;

  /// Exact Windscribe control-plane hosts and OS connectivity-check domains
  /// resolved via `remote-dns` through the active proxy.
  static const List<String> apiBypassDomains = <String>[
    'api.windscribe.com',
    'assets.windscribe.com',
    'api.totallyacdn.com',
    'assets.totallyacdn.com',
  ];

  static const List<String> connectivityCheckDomains = <String>[
    'msftncsi.com',
    'dns.msftncsi.com',
    'msftconnecttest.com',
    'www.msftconnecttest.com',
  ];

  static const String defaultTunAddress = '172.26.142.1/30';
  static const String defaultTunAddressV6 = 'fdfe:dcba:9876::1/126';

  /// Full TUN configuration for the platform tunnel.
  ///
  /// On Windows, `singbox-core.exe` checks [tunAddress] against live
  /// adapters, WSL, VPNs, and routing table entries and automatically picks
  /// another collision-free `/30` if needed before creating WinTUN.
  Map<String, dynamic> build({
    required String hostname,
    required String username,
    required String password,
    int port = proxyPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
    bool includeTun = true,
  }) {
    if (!supportedPorts.contains(port)) {
      throw ArgumentError.value(port, 'port', 'Only verified Windscribe proxy ports 443 and 9443 are supported.');
    }
    final hosts = <String>[];
    void addHost(String raw) {
      final h = raw.trim().toLowerCase();
      if (h.isEmpty || hosts.contains(h) || hosts.length >= maxSiblingHosts) return;
      hosts.add(h);
    }

    addHost(hostname);
    for (final sibling in siblingHostnames) {
      addHost(sibling);
    }

    final chosenTun = (tunAddress == null || tunAddress.trim().isEmpty)
        ? defaultTunAddress
        : tunAddress.trim();

    final remoteDomains = <String>{
      ...apiBypassDomains,
      ...connectivityCheckDomains,
      for (final d in extraRemoteDomains)
        if (d.trim().isNotEmpty) d.trim().toLowerCase(),
    }.toList(growable: false);

    final outbounds = <Map<String, dynamic>>[];
    if (hosts.length > 1) {
      final memberTags = <String>[];
      for (var i = 0; i < hosts.length; i++) {
        final tag = 'ws-${i + 1}';
        memberTags.add(tag);
        outbounds.add(_httpOutbound(
          tag: tag,
          host: hosts[i],
          port: port,
          username: username,
          password: password,
        ));
      }
      outbounds.add(<String, dynamic>{
        'type': 'urltest',
        'tag': proxyTag,
        'outbounds': memberTags,
        'url': 'https://cp.cloudflare.com/generate_204',
        'interval': '2m',
        'tolerance': 200,
        // Preserve active connections during background re-ranking; dead
        // connections fail quickly while new flows switch to the faster host.
        'interrupt_exist_connections': false,
      });
    } else {
      final primary = hosts.isNotEmpty ? hosts.first : hostname.trim();
      outbounds.add(_httpOutbound(
        tag: proxyTag,
        host: primary,
        port: port,
        username: username,
        password: password,
      ));
    }
    outbounds.add(<String, dynamic>{
      'type': 'direct',
      'tag': directTag,
    });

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
            'tag': 'fake-dns',
            'type': 'fakeip',
            'inet4_range': '198.18.0.0/15',
          },
          <String, dynamic>{
            'tag': 'bootstrap-dns',
            'type': 'local',
          },
        ],
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'query_type': <String>['AAAA'],
            'action': 'predefined',
            'rcode': 'NOERROR',
          },
          <String, dynamic>{
            'domain': remoteDomains,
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
          <String, dynamic>{
            'protocol': 'dns',
            'action': 'hijack-dns',
          },
          <String, dynamic>{
            'port': 53,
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
    required String username,
    required String password,
  }) =>
      <String, dynamic>{
        'type': 'http',
        'tag': tag,
        'server': host,
        'server_port': port,
        'username': username,
        'password': password,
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
    required String username,
    required String password,
    int port = proxyPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
    String? tunAddress,
    bool includeTun = true,
  }) =>
      jsonEncode(build(
        hostname: hostname,
        username: username,
        password: password,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
        tunAddress: tunAddress,
        includeTun: includeTun,
      ));

  /// Probe-only config (no TUN inbound): used by Windows unelevated
  /// `--precheck` before triggering UAC and by Android's disconnected probe
  /// helper.
  String buildProbeJson({
    required String hostname,
    required String username,
    required String password,
    int port = proxyPort,
    List<String> siblingHostnames = const <String>[],
    List<String> extraRemoteDomains = const <String>[],
  }) =>
      buildJson(
        hostname: hostname,
        username: username,
        password: password,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraRemoteDomains,
        includeTun: false,
      );
}
