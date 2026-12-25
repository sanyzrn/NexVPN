import 'dart:async';

import 'package:flutter/services.dart';

import '../core/domain/app_error.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/logging/redacted_logger.dart';

/// Android engine: delegates to the Kotlin `ProxyVpnService` over a
/// MethodChannel. The config is passed in memory only.
class AndroidTunnelEngine implements TunnelEngine {
  AndroidTunnelEngine({RedactedLogger? logger}) : _logger = logger;

  static const MethodChannel _channel = MethodChannel('com.nexvpn/tunnel');

  final RedactedLogger? _logger;
  final StreamController<EngineEvent> _events = StreamController<EngineEvent>.broadcast();
  String? _probeConfigJson;

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    _probeConfigJson = probeConfigJson;
    try {
      await _channel.invokeMethod<void>('start', <String, dynamic>{'config': configJson});
      _logger?.info('android vpn service started');
    } on PlatformException catch (err) {
      throw AppError(_mapCode(err.code), detail: err.message);
    } on MissingPluginException {
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'VPN service is not installed');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException catch (_) {
      // Stopping an already stopped service is harmless.
    } on MissingPluginException {
      // Ignore when the native side is absent (e.g. in tests).
    }
  }

  @override
  Future<ProbeResult> probe({String targetHost = 'cp.cloudflare.com', int timeoutMs = 8000}) async {
    final probeConfig = _probeConfigJson;
    if (probeConfig == null) {
      return ProbeResult.failure(ProbeStatus.connectFailed, 'tunnel is not running');
    }
    try {
      final result = await _channel.invokeMethod<dynamic>('probe', <String, dynamic>{
        'probeConfig': probeConfig,
        'targetHost': targetHost,
        'timeoutMs': timeoutMs,
      });
      if (result is Map) {
        return ProbeResult.fromJson(Map<String, dynamic>.from(result));
      }
      return ProbeResult.failure(ProbeStatus.connectFailed, 'invalid probe response');
    } on PlatformException catch (err) {
      return ProbeResult.failure(ProbeStatus.connectFailed, err.message ?? err.code);
    } on MissingPluginException {
      return ProbeResult.failure(ProbeStatus.connectFailed, 'probe bridge is not available');
    }
  }

  AppErrorCode _mapCode(String code) {
    switch (code) {
      case 'permission_required':
        return AppErrorCode.adminRequired;
      case 'core_unavailable':
        return AppErrorCode.coreUnavailable;
      case 'tunnel_start_failed':
        return AppErrorCode.coreStartFailed;
      default:
        return AppErrorCode.coreStartFailed;
    }
  }

  Future<void> dispose() async {
    await _events.close();
  }
}
