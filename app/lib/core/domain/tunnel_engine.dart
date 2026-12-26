import 'app_error.dart';

enum ProbeStatus {
  ok,
  dnsError,
  tcpError,
  proxyAuthRequired,
  tlsError,
  timeout,
  trafficError,
  connectFailed,
}

class ProbeResult {
  const ProbeResult({
    required this.ok,
    required this.status,
    this.reloadId,
    this.phase,
    this.port,
    this.rttMs,
    this.totalMs,
    this.establishMs,
    this.dnsMs,
    this.tcpMs,
    this.proxyTlsMs,
    this.proxyAuthMs,
    this.targetTlsMs,
    this.httpMs,
    this.warmRttMs,
    this.rttIsWarm = false,
    this.httpStatus,
    this.error,
    this.target,
  });

  final bool ok;
  final ProbeStatus status;
  final String? reloadId;
  final String? phase;
  final int? port;

  /// Meaningful HTTP round-trip latency: warm keep-alive HEAD RTT when
  /// available, otherwise the first HTTP HEAD response time.
  final int? rttMs;

  /// Full cold probe wall time including setup, target TLS, and first HTTP HEAD.
  final int? totalMs;

  /// Time spent establishing the proxy tunnel (DNS + TCP + Proxy TLS + CONNECT/Auth).
  final int? establishMs;
  final int? dnsMs;
  final int? tcpMs;
  final int? proxyTlsMs;
  final int? proxyAuthMs;
  final int? targetTlsMs;
  final int? httpMs;
  final int? warmRttMs;
  final bool rttIsWarm;
  final int? httpStatus;
  final String? error;
  final String? target;

  factory ProbeResult.fromJson(Map<String, dynamic> json) {
    final statusText = (json['status'] ?? '').toString();
    return ProbeResult(
      ok: json['ok'] == true,
      status: switch (statusText) {
        'ok' => ProbeStatus.ok,
        'dns_error' => ProbeStatus.dnsError,
        'tcp_error' => ProbeStatus.tcpError,
        'proxy_auth_required' => ProbeStatus.proxyAuthRequired,
        'tls_error' => ProbeStatus.tlsError,
        'timeout' => ProbeStatus.timeout,
        'traffic_error' => ProbeStatus.trafficError,
        _ => ProbeStatus.connectFailed,
      },
      reloadId: json['reload_id'] as String?,
      phase: json['phase']?.toString(),
      port: (json['port'] as num?)?.toInt(),
      rttMs: (json['rtt_ms'] as num?)?.toInt(),
      totalMs: (json['total_ms'] as num?)?.toInt(),
      establishMs: (json['establish_ms'] as num?)?.toInt(),
      dnsMs: (json['dns_ms'] as num?)?.toInt(),
      tcpMs: (json['tcp_ms'] as num?)?.toInt(),
      proxyTlsMs: (json['proxy_tls_ms'] as num?)?.toInt(),
      proxyAuthMs: (json['proxy_auth_ms'] as num?)?.toInt(),
      targetTlsMs: (json['target_tls_ms'] as num?)?.toInt(),
      httpMs: (json['http_ms'] as num?)?.toInt(),
      warmRttMs: (json['warm_rtt_ms'] as num?)?.toInt(),
      rttIsWarm: json['rtt_is_warm'] == true,
      httpStatus: (json['http_status'] as num?)?.toInt(),
      error: json['error']?.toString(),
      target: json['target']?.toString(),
    );
  }

  static ProbeResult failure(ProbeStatus status, String error) =>
      ProbeResult(ok: false, status: status, error: error);
}

/// Event emitted by the tunnel engine (status changes, errors, logs).
class EngineEvent {
  const EngineEvent({
    required this.kind,
    this.down = 0,
    this.up = 0,
    this.state,
    this.tunAddress,
    this.replaced = false,
    this.error,
    this.message,
  });

  /// One of: status, error, probe, log.
  final String kind;
  final int down;
  final int up;
  final String? state;
  final String? tunAddress;
  final bool replaced;
  final AppError? error;
  final String? message;
}

/// Platform tunnel engine (Windows core process or Android VpnService).
abstract class TunnelEngine {
  /// Starts the tunnel with the given sing-box JSON config (in memory only).
  /// [probeConfigJson] is the same proxy outbound without the TUN inbound,
  /// used by platforms whose probe helper runs in a separate core context.
  /// Throws [AppError] on failure.
  Future<void> start(String configJson, {String? probeConfigJson});

  /// Verify the candidate before atomically switching the active proxy.
  /// A failed probe leaves the previous TUN, DNS and proxy in service.
  Future<ProbeResult> reload(String configJson, {required bool Function() shouldCommit, String? probeConfigJson});

  /// Stops the tunnel and releases routes.
  Future<void> stop();

  /// Verifies real connectivity through the active "proxy" outbound.
  /// When [detailed] is true, measures individual DNS, TCP, TLS, proxy auth,
  /// target TLS, HTTP, and warm RTT phases.
  Future<ProbeResult> probe({
    String targetHost,
    int timeoutMs,
    bool detailed = false,
  });

  /// Whether the engine can run on this device.
  Future<bool> isAvailable();

  /// Status and error events from the engine.
  Stream<EngineEvent> get events;
}
