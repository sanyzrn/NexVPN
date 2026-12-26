import 'dart:convert';
import 'dart:async';

import 'package:flutter/services.dart';

import '../core/domain/app_error.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/logging/redacted_logger.dart';

/// Android engine: delegates to the Kotlin `ProxyVpnService` over a
/// MethodChannel and receives lifecycle events over an EventChannel.
/// The config is passed in memory only.
class AndroidTunnelEngine implements TunnelEngine {
  AndroidTunnelEngine({RedactedLogger? logger}) : _logger = logger {
    _listenNativeEvents();
  }

  static const MethodChannel _channel = MethodChannel('com.nexvpn/tunnel');
  static const EventChannel _eventChannel = EventChannel('com.nexvpn/tunnel_events');

  final RedactedLogger? _logger;
  final StreamController<EngineEvent> _events = StreamController<EngineEvent>.broadcast();
  StreamSubscription<dynamic>? _nativeSub;
  String? _probeConfigJson;
  bool _stopping = false;

  void _listenNativeEvents() {
    try {
      _nativeSub = _eventChannel.receiveBroadcastStream().listen(
        (dynamic raw) {
          if (_events.isClosed || raw is! Map) return;
          final map = Map<String, dynamic>.from(raw);
          final kind = (map['event'] ?? 'status').toString();
          final state = map['state']?.toString();
          final message = map['message']?.toString();
          final tunAddr = map['tun_address']?.toString();
          if (kind == 'lifecycle') {
            final stage = (map['stage'] ?? '').toString();
            if (stage.isNotEmpty) {
              _logger?.info('android [$stage]${message != null && message.isNotEmpty ? ' $message' : ''}');
            }
            return;
          }
          if (state == 'stopped' && _stopping) return;
          AppError? error;
          if (kind == 'error') {
            error = AppError(_mapCode((map['code'] ?? '').toString()), detail: message);
          }
          _events.add(EngineEvent(
            kind: kind,
            state: state,
            tunAddress: tunAddr,
            error: error,
            message: message,
          ));
        },
        onError: (_) {
          // Ignore when native event stream is absent (e.g. unit tests).
        },
      );
    } on MissingPluginException {
      // Ignore when native side is absent.
    } catch (_) {
      // Ignore during non-Android test construction.
    }
  }

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    _stopping = false;
    _probeConfigJson = probeConfigJson;
    try {
      await _channel.invokeMethod<void>('start', <String, dynamic>{'config': configJson});
      _logger?.info('android vpn service started');
    } on PlatformException catch (err) {
      _probeConfigJson = null;
      throw AppError(_mapCode(err.code), detail: err.message);
    } on MissingPluginException {
      _probeConfigJson = null;
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'VPN service is not installed');
    }
  }

  @override
  Future<ProbeResult> reload(String configJson, {String? probeConfigJson}) async {
    try {
      final raw = await _channel.invokeMethod<String>('reload', {'config': configJson});
      final result = ProbeResult.fromJson(jsonDecode(raw!) as Map<String, dynamic>);
      if (result.ok && !_stopping) _probeConfigJson = probeConfigJson;
      return result;
    } catch (_) {
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'reload outcome unknown');
    }
  }

  Future<void> updateNotification(String status, String location) async {
    try {
      await _channel.invokeMethod<void>('notification', {'status': status, 'location': location});
    } on PlatformException {
      _logger?.warn('notification unavailable');
    } on MissingPluginException {
      // Tests without a platform channel.
    }
  }

  @override
  Future<void> stop() async {
    _stopping = true;
    _probeConfigJson = null;
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException catch (_) {
      // Stopping an already stopped service is harmless.
    } on MissingPluginException {
      // Ignore when the native side is absent (e.g. in tests).
    } finally {
      _stopping = false;
    }
  }

  @override
  Future<ProbeResult> probe({
    String targetHost = 'cp.cloudflare.com',
    int timeoutMs = 8000,
    bool detailed = false,
  }) async {
    final probeConfig = _probeConfigJson;
    if (probeConfig == null) {
      return ProbeResult.failure(ProbeStatus.connectFailed, 'tunnel is not running');
    }
    try {
      final result = await _channel.invokeMethod<dynamic>('probe', <String, dynamic>{
        'probeConfig': probeConfig,
        'targetHost': targetHost,
        'timeoutMs': timeoutMs,
        'detailed': detailed,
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
      case 'tun_collision':
        return AppErrorCode.tunCollision;
      case 'core_unavailable':
        return AppErrorCode.coreUnavailable;
      case 'tunnel_start_failed':
        return AppErrorCode.coreStartFailed;
      default:
        return AppErrorCode.coreStartFailed;
    }
  }

  Future<void> dispose() async {
    _probeConfigJson = null;
    await _nativeSub?.cancel();
    await _events.close();
  }
}
