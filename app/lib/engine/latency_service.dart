import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import '../core/config/singbox_config_builder.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/logging/redacted_logger.dart';
import 'windows_tunnel_engine.dart';

enum HostLatencyState { untested, measuring, reachable, unreachable, authError }

/// Measured direct HTTPS CONNECT latency for a single proxy host (or best host
/// in a datacenter). [rttMs] reflects warm keep-alive HTTP RTT when available,
/// never cold tunnel setup time.
class HostLatencyEntry {
  const HostLatencyEntry({
    required this.host,
    required this.state,
    this.port,
    this.phase,
    this.rttMs,
    this.establishMs,
    this.dnsMs,
    this.tcpMs,
    this.proxyTlsMs,
    this.proxyAuthMs,
    this.targetTlsMs,
    this.httpMs,
    this.warmRttMs,
    this.totalMs,
    this.rttIsWarm = false,
    this.status,
    this.error,
    this.measuredAt,
  });

  final String host;
  final HostLatencyState state;
  final int? port;
  final String? phase;
  final int? rttMs;
  final int? establishMs;
  final int? dnsMs;
  final int? tcpMs;
  final int? proxyTlsMs;
  final int? proxyAuthMs;
  final int? targetTlsMs;
  final int? httpMs;
  final int? warmRttMs;
  final int? totalMs;
  final bool rttIsWarm;
  final ProbeStatus? status;
  final String? error;
  final DateTime? measuredAt;

  bool isFresh({Duration ttl = const Duration(minutes: 3), DateTime? now, int? expectedPort}) {
    final ts = measuredAt;
    if (ts == null || state == HostLatencyState.untested || state == HostLatencyState.measuring) {
      return false;
    }
    if (expectedPort != null && port != expectedPort) {
      return false;
    }
    final age = (now ?? DateTime.now()).difference(ts);
    final limit = status == ProbeStatus.timeout && ttl > const Duration(seconds: 30)
        ? const Duration(seconds: 30) : ttl;
    return !age.isNegative && age <= limit;
  }

  HostLatencyEntry markStale() => HostLatencyEntry(
        host: host,
        state: state,
        port: port,
        phase: phase,
        rttMs: rttMs,
        establishMs: establishMs,
        dnsMs: dnsMs,
        tcpMs: tcpMs,
        proxyTlsMs: proxyTlsMs,
        proxyAuthMs: proxyAuthMs,
        targetTlsMs: targetTlsMs,
        httpMs: httpMs,
        warmRttMs: warmRttMs,
        totalMs: totalMs,
        rttIsWarm: rttIsWarm,
        status: status,
        error: error,
        measuredAt: null,
      );

  factory HostLatencyEntry.fromJson(Map<String, dynamic> json, {DateTime? now}) {
    final ok = json['ok'] == true;
    final statusStr = (json['status'] ?? '').toString();
    final status = switch (statusStr) {
      'ok' => ProbeStatus.ok,
      'dns_error' => ProbeStatus.dnsError,
      'tcp_error' => ProbeStatus.tcpError,
      'proxy_auth_required' => ProbeStatus.proxyAuthRequired,
      'tls_error' => ProbeStatus.tlsError,
      'timeout' => ProbeStatus.timeout,
      'traffic_error' => ProbeStatus.trafficError,
      _ => ProbeStatus.connectFailed,
    };
    final state = ok
        ? HostLatencyState.reachable
        : (status == ProbeStatus.proxyAuthRequired
            ? HostLatencyState.authError
            : HostLatencyState.unreachable);
    return HostLatencyEntry(
      host: (json['host'] ?? '').toString(),
      state: state,
      port: (json['port'] as num?)?.toInt(),
      phase: json['phase']?.toString(),
      rttMs: ok ? (json['rtt_ms'] as num?)?.toInt() : null,
      establishMs: (json['establish_ms'] as num?)?.toInt(),
      dnsMs: (json['dns_ms'] as num?)?.toInt(),
      tcpMs: (json['tcp_ms'] as num?)?.toInt(),
      proxyTlsMs: (json['proxy_tls_ms'] as num?)?.toInt(),
      proxyAuthMs: (json['proxy_auth_ms'] as num?)?.toInt(),
      targetTlsMs: (json['target_tls_ms'] as num?)?.toInt(),
      httpMs: (json['http_ms'] as num?)?.toInt(),
      warmRttMs: (json['warm_rtt_ms'] as num?)?.toInt(),
      totalMs: (json['total_ms'] as num?)?.toInt(),
      rttIsWarm: json['rtt_is_warm'] == true,
      status: status,
      error: json['error']?.toString(),
      measuredAt: now ?? DateTime.now(),
    );
  }
}

/// Cancellable handle for a streaming latency probe batch.
class LatencyBatchHandle {
  LatencyBatchHandle({required this.cancel});
  final void Function() cancel;
}

/// Lightweight proxy-host latency prober (zero TUN, zero route modifications).
abstract class HostLatencyProber {
  Future<List<HostLatencyEntry>> probeHosts({
    required List<String> hosts,
    required ProxyCredentials credentials,
    String targetHost = SingboxConfigBuilder.defaultProbeTarget,
    int port = SingboxConfigBuilder.proxyPort,
    int timeoutMs = 3500,
    int concurrency = 6,
    String? excludeTunIp,
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  });
}

/// Platform implementation backed by `singbox-core.exe --probe-batch` on
/// Windows and `Mobile.probeHostsJSON` on Android.
class PlatformHostLatencyProber implements HostLatencyProber {
  PlatformHostLatencyProber({RedactedLogger? logger}) : _logger = logger;

  static const MethodChannel _channel = MethodChannel('com.nexvpn/tunnel');
  final RedactedLogger? _logger;

  @override
  Future<List<HostLatencyEntry>> probeHosts({
    required List<String> hosts,
    required ProxyCredentials credentials,
    String targetHost = SingboxConfigBuilder.defaultProbeTarget,
    int port = SingboxConfigBuilder.proxyPort,
    int timeoutMs = 3500,
    int concurrency = 6,
    String? excludeTunIp,
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  }) async {
    final cleanHosts = hosts
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (cleanHosts.isEmpty) return const <HostLatencyEntry>[];

    final req = jsonEncode(<String, dynamic>{
      'hosts': cleanHosts,
      'port': port,
      if (credentials.isBearer) 'bearer_token': credentials.bearerToken,
      'username': credentials.isBearer ? '' : credentials.username,
      'password': credentials.isBearer ? '' : credentials.password,
      'target': targetHost,
      'timeout_ms': timeoutMs,
      'concurrency': concurrency,
      if (excludeTunIp != null && excludeTunIp.isNotEmpty) 'exclude_tun_ip': excludeTunIp,
    });

    if (!kIsWeb && Platform.isWindows) {
      return _probeWindows(req, onResult: onResult, isCancelled: isCancelled);
    }
    return _probeAndroid(req, onResult: onResult, isCancelled: isCancelled);
  }

  Future<List<HostLatencyEntry>> _probeWindows(
    String reqJson, {
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  }) async {
    final corePath = await WindowsTunnelEngine.resolveCorePath();
    if (corePath == null) return const <HostLatencyEntry>[];
    final results = <HostLatencyEntry>[];
    Process? proc;
    Timer? cancelTimer;
    try {
      proc = await Process.start(corePath, const <String>['--probe-batch'], runInShell: false);
      if (isCancelled != null) {
        cancelTimer = Timer.periodic(const Duration(milliseconds: 120), (t) {
          if (isCancelled()) {
            t.cancel();
            proc?.kill();
          }
        });
      }
      final linesDone = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (isCancelled?.call() == true || line.trim().isEmpty) return;
            try {
              final decoded = jsonDecode(line);
              if (decoded is! Map) return;
              if (decoded['event'] == 'host_latency' && decoded['result'] is Map) {
                final entry = HostLatencyEntry.fromJson(
                  Map<String, dynamic>.from(decoded['result'] as Map),
                );
                results.add(entry);
                onResult?.call(entry);
              }
            } catch (_) {}
          }, onError: (_) {})
          .asFuture<void>()
          .catchError((_) {});

      // Drain stderr silently so buffers never fill.
      final stderrDone = proc.stderr.drain<void>().catchError((_) {});

      try {
        proc.stdin.writeln(reqJson);
        await proc.stdin.flush();
      } catch (_) {}

      await linesDone.timeout(const Duration(seconds: 90), onTimeout: () {
        proc?.kill();
      });
      try {
        await proc.stdin.close();
      } catch (_) {}
      await stderrDone.timeout(const Duration(seconds: 1), onTimeout: () {});
      await proc.exitCode.timeout(const Duration(seconds: 2), onTimeout: () {
        proc?.kill();
        return -1;
      });
    } catch (err) {
      _logger?.warn('latency batch error: ${RedactedLogger.redact(err.toString())}');
      proc?.kill();
    } finally {
      cancelTimer?.cancel();
    }
    return results;
  }

  Future<List<HostLatencyEntry>> _probeAndroid(
    String reqJson, {
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  }) async {
    try {
      final raw = await _channel.invokeMethod<String>(
        'probeHosts',
        <String, dynamic>{'request': reqJson},
      );
      if (isCancelled?.call() == true || raw == null || raw.isEmpty) {
        return const <HostLatencyEntry>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <HostLatencyEntry>[];
      final results = <HostLatencyEntry>[];
      for (final item in decoded) {
        if (item is Map) {
          final entry = HostLatencyEntry.fromJson(Map<String, dynamic>.from(item));
          results.add(entry);
          onResult?.call(entry);
        }
      }
      return results;
    } catch (_) {
      return const <HostLatencyEntry>[];
    }
  }
}

/// True when [entry] can be trusted for [node] right now.
///
/// When [portsForNode] is given, the entry must come from one of the node's
/// own candidate ports. This keeps mixed-port server lists (for example a
/// Firefox location on 443 next to one on 2499) from treating a measurement on
/// another port as fresh. Without it, the legacy single [expectedPort] rule is
/// used.
bool hostLatencyFreshForNode(
  HostLatencyEntry? entry,
  ServerNode node, {
  List<int> Function(ServerNode node)? portsForNode,
  int? expectedPort,
  DateTime? now,
  bool rejectTimeout = false,
}) {
  if (entry == null) return false;
  if (rejectTimeout && entry.status == ProbeStatus.timeout) return false;
  if (portsForNode != null) {
    if (!entry.isFresh(now: now)) return false;
    final allowed = portsForNode(node);
    if (allowed.isEmpty) return false;
    // Real probes always carry their port. A portless entry (for example a
    // test fake) is still accepted, but a known port must belong to the node.
    return entry.port == null || allowed.contains(entry.port);
  }
  return entry.isFresh(now: now, expectedPort: expectedPort);
}

/// Orders unlocked nodes for a datacenter with the fastest measured reachable
/// host first, followed by untested healthy hosts (weighted), and unreachable
/// hosts last.
List<ServerNode> orderSiblingsByLatency(
  List<ServerNode> dcNodes,
  Map<String, HostLatencyEntry> byHost, {
  int? expectedPort,
  DateTime? now,
  List<int> Function(ServerNode node)? portsForNode,
}) {
  final at = now ?? DateTime.now();
  final list = dcNodes.where((n) => !n.locked).toList();
  list.sort((a, b) {
    final ea = byHost[a.hostname];
    final eb = byHost[b.hostname];
    int rank(HostLatencyEntry? e, ServerNode n) {
      if (!hostLatencyFreshForNode(e, n,
          portsForNode: portsForNode,
          expectedPort: expectedPort,
          now: at,
          rejectTimeout: true)) {
        return 1;
      }
      if (e!.state == HostLatencyState.reachable && (e.rttMs ?? 0) > 0) return 0;
      return 2;
    }

    final ra = rank(ea, a);
    final rb = rank(eb, b);
    if (ra != rb) return ra.compareTo(rb);
    if (ra == 0) {
      final rttCmp = (ea?.rttMs ?? 999999).compareTo(eb?.rttMs ?? 999999);
      if (rttCmp != 0) return rttCmp;
    }
    final healthCmp = b.health.compareTo(a.health);
    if (healthCmp != 0) return healthCmp;
    return b.weight.compareTo(a.weight);
  });
  return list;
}
