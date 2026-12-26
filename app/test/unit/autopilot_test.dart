import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/engine/autopilot.dart';
import 'package:nexvpn/engine/latency_service.dart';

ServerNode node(int dcId, String cc, String city, String host, {int health = 2, bool locked = false}) =>
    ServerNode(
      dcId: dcId,
      city: city,
      nick: city.toLowerCase(),
      countryCode: cc,
      countryName: cc,
      hostname: host,
      weight: 5,
      health: health,
      isPro: false,
      locked: locked,
    );

void main() {
  test('timeouts remain provisional and stale or other-port RTT never leads', () {
    final now = DateTime.now();
    final hosts = [node(1,'DE','Frankfurt','slow'), node(2,'FR','Paris','other')];
    final slow = HostLatencyEntry(host: 'slow', state: HostLatencyState.unreachable,
        measuredAt: now, status: ProbeStatus.timeout, port: 443);
    final other = HostLatencyEntry(host: 'other', state: HostLatencyState.reachable,
        measuredAt: now, rttMs: 1, port: 9443);
    expect(slow.isFresh(now: now.add(const Duration(seconds: 31))), isFalse);
    expect(other.isFresh(expectedPort: 443), isFalse);
    expect(other.isFresh(now: now.subtract(const Duration(seconds: 1))), isFalse);
    final ranked = rankAutopilotCandidates(shortlist: [[hosts.first], [hosts.last]],
        latencyByHost: {'slow': slow, 'other': other.markStale()});
    expect(ranked, hasLength(2));
    expect(ranked.every((c) => c.latencyMs == null), isTrue);
  });

  test('orderSiblingsByLatency puts reachable fastest first, untested middle, unreachable last', () {
    final nodes = <ServerNode>[
      node(1, 'RO', 'Bucharest', 'dead.ro'),
      node(1, 'RO', 'Bucharest', 'untested.ro'),
      node(1, 'RO', 'Bucharest', 'slow.ro'),
      node(1, 'RO', 'Bucharest', 'fast.ro'),
    ];
    final byHost = <String, HostLatencyEntry>{
      'dead.ro': HostLatencyEntry(host: 'dead.ro', state: HostLatencyState.unreachable, measuredAt: DateTime.now()),
      'slow.ro': HostLatencyEntry(host: 'slow.ro', state: HostLatencyState.reachable, rttMs: 290, measuredAt: DateTime.now()),
      'fast.ro': HostLatencyEntry(host: 'fast.ro', state: HostLatencyState.reachable, rttMs: 115, measuredAt: DateTime.now()),
    };
    final ordered = orderSiblingsByLatency(nodes, byHost);
    expect(ordered.map((n) => n.hostname).toList(), <String>[
      'fast.ro',
      'slow.ro',
      'untested.ro',
      'dead.ro',
    ]);
  });

  test('autopilot shortlist diversifies countries and ranks reachable DCs ahead of unreachable API pick', () {
    final now = DateTime.now();
    final servers = <ServerNode>[
      node(1, 'RO', 'Bucharest', 'ro1.example'),
      node(2, 'US', 'Atlanta', 'us1.example'),
      node(3, 'DE', 'Frankfurt', 'de1.example'),
      node(4, 'NL', 'Amsterdam', 'nl1.example'),
      node(5, 'GB', 'London', 'gb1.example', locked: true),
    ];
    final latency = <String, HostLatencyEntry>{
      'ro1.example': HostLatencyEntry(host: 'ro1.example', state: HostLatencyState.unreachable, measuredAt: now),
      'de1.example': HostLatencyEntry(host: 'de1.example', state: HostLatencyState.reachable, rttMs: 130, measuredAt: now),
      'us1.example': HostLatencyEntry(host: 'us1.example', state: HostLatencyState.reachable, rttMs: 220, measuredAt: now),
    };
    final shortlist = buildAutopilotShortlist(
      servers: servers,
      latencyByHost: latency,
      apiBestDcId: 1,
      maxCandidates: 4,
    );
    expect(shortlist.any((g) => g.first.dcId == 5), isFalse, reason: 'locked DCs must be skipped');
    final ranked = rankAutopilotCandidates(shortlist: shortlist, latencyByHost: latency);
    expect(ranked.first.primary.dcId, 3, reason: 'fastest reachable DC beats unreachable API BestLocation');
    expect(ranked.any((c) => c.primary.dcId == 1), isFalse, reason: 'unreachable DCs are excluded');
  });

  test('HostLatencyEntry distinguishes auth errors from unreachable hosts', () {
    final auth = HostLatencyEntry.fromJson(<String, dynamic>{
      'host': 'h.example',
      'ok': false,
      'status': 'proxy_auth_required',
      'error': '407',
    });
    expect(auth.state, HostLatencyState.authError);
    expect(auth.status, ProbeStatus.proxyAuthRequired);
    expect(auth.rttMs, isNull);

    final unreach = HostLatencyEntry.fromJson(<String, dynamic>{
      'host': 'h2.example',
      'ok': false,
      'status': 'timeout',
    });
    expect(unreach.state, HostLatencyState.unreachable);
    expect(unreach.rttMs, isNull);
  });
}
