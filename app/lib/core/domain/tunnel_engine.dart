import 'app_error.dart';

enum ProbeStatus {
  ok,
  proxyAuthRequired,
  tlsError,
  timeout,
  connectFailed,
}

class ProbeResult {
  const ProbeResult({
    required this.ok,
    required this.status,
    this.rttMs,
    this.httpStatus,
    this.error,
    this.target,
  });

  final bool ok;
  final ProbeStatus status;
  final int? rttMs;
  final int? httpStatus;
  final String? error;
  final String? target;

  factory ProbeResult.fromJson(Map<String, dynamic> json) {
    final statusText = (json['status'] ?? '').toString();
    return ProbeResult(
      ok: json['ok'] == true,
      status: switch (statusText) {
        'ok' => ProbeStatus.ok,
        'proxy_auth_required' => ProbeStatus.proxyAuthRequired,
        'tls_error' => ProbeStatus.tlsError,
        'timeout' => ProbeStatus.timeout,
        _ => ProbeStatus.connectFailed,
      },
      rttMs: (json['rtt_ms'] as num?)?.toInt(),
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
  const EngineEvent({required this.kind, this.state, this.error, this.message});

  /// One of: status, error, probe, log.
  final String kind;
  final String? state;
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

  /// Stops the tunnel and releases routes.
  Future<void> stop();

  /// Verifies real connectivity through the active "proxy" outbound.
  Future<ProbeResult> probe({String targetHost, int timeoutMs});

  /// Whether the engine can run on this device.
  Future<bool> isAvailable();

  /// Status and error events from the engine.
  Stream<EngineEvent> get events;
}
