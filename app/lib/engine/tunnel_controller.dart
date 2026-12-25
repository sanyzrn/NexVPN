import 'dart:async';

import '../core/config/singbox_config_builder.dart';
import '../core/domain/app_error.dart';
import '../core/domain/connection_state.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/logging/redacted_logger.dart';
import '../core/storage/secure_credential_store.dart';

/// Snapshot of the tunnel state for the UI.
class TunnelSnapshot {
  const TunnelSnapshot({
    required this.state,
    this.node,
    this.activeHost,
    this.tunAddress,
    this.probe,
    this.error,
  });

  final TunnelState state;
  final ServerNode? node;
  final String? activeHost;
  final String? tunAddress;
  final ProbeResult? probe;
  final AppError? error;

  int? get rttMs => probe?.ok == true ? probe?.rttMs : null;

  bool get isBusy =>
      state == TunnelState.connecting ||
      state == TunnelState.switching ||
      state == TunnelState.disconnecting;
}

/// Finite state machine for the tunnel:
/// disconnected -> connecting -> connected -> switching -> disconnecting,
/// with an error state on failure or unexpected core termination.
///
/// The controller only reports `connected` after the platform tunnel started
/// and a real probe through the `proxy` outbound succeeded. On HTTP 407 it
/// refreshes `ServerCredentials` once; on timeout/TLS/connect failures it
/// fails over to sibling hosts in the same datacenter.
class TunnelController {
  TunnelController({
    required VpnProvider provider,
    required TunnelEngine engine,
    required CredentialStore store,
    SingboxConfigBuilder? configBuilder,
    RedactedLogger? logger,
  })  : _provider = provider,
        _engine = engine,
        _store = store,
        _configBuilder = configBuilder ?? SingboxConfigBuilder(),
        _logger = logger {
    _eventSub = _engine.events.listen(_onEngineEvent);
  }

  final VpnProvider _provider;
  final TunnelEngine _engine;
  final CredentialStore _store;
  final SingboxConfigBuilder _configBuilder;
  final RedactedLogger? _logger;

  StreamSubscription<EngineEvent>? _eventSub;
  void Function()? onChanged;

  TunnelState _state = TunnelState.disconnected;
  ServerNode? _node;
  String? _activeHost;
  String? _tunAddress;
  ProbeResult? _probe;
  AppError? _error;

  int _opGen = 0;
  bool _intentionalStop = false;

  TunnelState get state => _state;
  ServerNode? get node => _node;
  String? get activeHost => _activeHost;
  String? get tunAddress => _tunAddress;
  ProbeResult? get probe => _probe;
  AppError? get error => _error;
  bool get isBusy =>
      _state == TunnelState.connecting ||
      _state == TunnelState.switching ||
      _state == TunnelState.disconnecting;

  TunnelSnapshot get snapshot => TunnelSnapshot(
        state: _state,
        node: _node,
        activeHost: _activeHost,
        tunAddress: _tunAddress,
        probe: _probe,
        error: _error,
      );

  void _notify() => onChanged?.call();

  void _onEngineEvent(EngineEvent event) {
    if (event.kind == 'status') {
      final addr = event.tunAddress;
      if (addr != null && addr.isNotEmpty && event.state != 'stopped') {
        _tunAddress = addr;
        _notify();
      }
      if (event.state == 'stopped' && !_intentionalStop && _state == TunnelState.connected) {
        _logger?.error('core terminated unexpectedly while connected');
        _opGen++;
        _activeHost = null;
        _tunAddress = null;
        _probe = null;
        _error = const AppError(AppErrorCode.coreExited, detail: 'core exited unexpectedly');
        _state = TunnelState.error;
        _notify();
      }
    } else if (event.kind == 'error' && !_intentionalStop && _state == TunnelState.connected) {
      _logger?.error('runtime core error: ${event.error?.code.name ?? 'unknown'}');
      _opGen++;
      _activeHost = null;
      _tunAddress = null;
      _error = event.error ?? AppError(AppErrorCode.coreExited, detail: event.message);
      _state = TunnelState.error;
      _notify();
    }
  }

  Future<void> connect({
    required AuthSession session,
    required ServerNode node,
    List<ServerNode> siblings = const <ServerNode>[],
  }) async {
    if (isBusy) return;
    final gen = ++_opGen;
    await _establish(
      gen: gen,
      session: session,
      node: node,
      siblings: siblings,
      switching: _state == TunnelState.connected,
    );
  }

  Future<void> switchServer({
    required AuthSession session,
    required ServerNode node,
    List<ServerNode> siblings = const <ServerNode>[],
  }) =>
      connect(session: session, node: node, siblings: siblings);

  Future<void> _establish({
    required int gen,
    required AuthSession session,
    required ServerNode node,
    required List<ServerNode> siblings,
    required bool switching,
  }) async {
    final candidates = <ServerNode>[
      node,
      ...siblings.where(
        (s) => s.dcId == node.dcId && s.hostname != node.hostname && !s.locked,
      ),
    ];
    _state = switching ? TunnelState.switching : TunnelState.connecting;
    _error = null;
    _probe = null;
    _activeHost = null;
    _tunAddress = null;
    _node = node;
    _notify();

    ProxyCredentials credentials;
    try {
      credentials = await _loadCredentials(session, forceRefresh: false);
    } on AppError catch (err) {
      if (gen != _opGen) return;
      await _safeStop();
      _fail(err);
      return;
    }
    if (gen != _opGen) return;

    AppError? lastError;
    for (final candidate in candidates) {
      if (gen != _opGen) return;
      _node = candidate;
      _notify();
      var refreshed = false;
      while (true) {
        if (gen != _opGen) return;
        try {
          await _startAndProbe(gen, candidate, credentials);
          if (gen != _opGen) return;
          _activeHost = candidate.hostname;
          _state = TunnelState.connected;
          _error = null;
          _logger?.info(
            'connected host=${candidate.hostname} '
            'rtt=${_probe?.rttMs}ms warm=${_probe?.rttIsWarm == true} '
            'total=${_probe?.totalMs ?? _probe?.rttMs}ms',
          );
          _notify();
          return;
        } on AppError catch (err) {
          if (gen != _opGen) return;
          if (err.code == AppErrorCode.proxyAuthRequired) {
            if (!refreshed) {
              refreshed = true;
              _logger?.warn('proxy returned 407; refreshing credentials once');
              try {
                credentials = await _loadCredentials(session, forceRefresh: true);
              } on AppError catch (refreshErr) {
                if (gen != _opGen) return;
                await _safeStop();
                _fail(refreshErr);
                return;
              }
              continue;
            }
            lastError = err;
            await _safeStop();
            _fail(lastError);
            return;
          }
          lastError = err;
          if (_isFailoverError(err)) {
            _logger?.warn(
              'probe failed (${err.code.name}); trying next host in datacenter',
            );
            await _safeStop();
            break;
          }
          await _safeStop();
          _fail(err);
          return;
        }
      }
    }

    if (gen != _opGen) return;
    await _safeStop();
    _fail(lastError ?? const AppError(AppErrorCode.coreStartFailed));
  }

  Future<ProxyCredentials> _loadCredentials(
    AuthSession session, {
    required bool forceRefresh,
  }) async {
    if (!forceRefresh) {
      final cached = await _store.readProxyCredentials();
      if (cached != null) return cached;
    }
    return _provider.fetchProxyCredentials(session);
  }

  Future<void> _startAndProbe(
    int gen,
    ServerNode node,
    ProxyCredentials credentials,
  ) async {
    final configJson = _configBuilder.buildJson(
      hostname: node.hostname,
      username: credentials.username,
      password: credentials.password,
    );
    final probeConfigJson = _configBuilder.buildProbeJson(
      hostname: node.hostname,
      username: credentials.username,
      password: credentials.password,
    );
    _logger?.info('starting core for host=${node.hostname}');
    _intentionalStop = true;
    try {
      await _engine.start(configJson, probeConfigJson: probeConfigJson);
    } finally {
      _intentionalStop = false;
    }
    if (gen != _opGen) {
      await _safeStop();
      return;
    }
    final result = await _engine.probe(
      targetHost: SingboxConfigBuilder.defaultProbeTarget,
      timeoutMs: 8000,
      detailed: false,
    );
    if (gen != _opGen) return;
    _probe = result;
    _notify();
    if (result.ok) return;
    throw _probeToError(result);
  }

  AppError _probeToError(ProbeResult result) {
    switch (result.status) {
      case ProbeStatus.proxyAuthRequired:
        return AppError(AppErrorCode.proxyAuthRequired, detail: result.error);
      case ProbeStatus.tlsError:
        return AppError(AppErrorCode.tlsError, detail: result.error);
      case ProbeStatus.timeout:
        return AppError(AppErrorCode.probeTimeout, detail: result.error);
      case ProbeStatus.connectFailed:
      case ProbeStatus.ok:
        return AppError(AppErrorCode.probeFailed, detail: result.error);
    }
  }

  bool _isFailoverError(AppError error) =>
      error.code == AppErrorCode.probeTimeout ||
      error.code == AppErrorCode.probeFailed ||
      error.code == AppErrorCode.tlsError;

  /// Manual re-check while connected. When [detailed] is true, runs the
  /// full per-phase timing breakdown (DNS, TCP, proxy TLS, auth, target TLS,
  /// HTTP, warm RTT). A failed probe tears the tunnel down and moves to the
  /// error state instead of claiming a dead tunnel is up.
  Future<ProbeResult?> probeNow({
    String targetHost = SingboxConfigBuilder.defaultProbeTarget,
    int timeoutMs = 10000,
    bool detailed = true,
  }) async {
    if (_state != TunnelState.connected) return null;
    final gen = _opGen;
    final result = await _engine.probe(
      targetHost: targetHost,
      timeoutMs: timeoutMs,
      detailed: detailed,
    );
    if (gen != _opGen || _state != TunnelState.connected) return null;
    _probe = result;
    if (result.ok) {
      _notify();
      return result;
    }
    _logger?.warn('manual probe failed (${result.status.name}); stopping tunnel');
    await _safeStop();
    _activeHost = null;
    _tunAddress = null;
    _error = _probeToError(result);
    _state = TunnelState.error;
    _notify();
    return result;
  }

  Future<void> disconnect() async {
    if (_state == TunnelState.disconnected || _state == TunnelState.disconnecting) return;
    _opGen++;
    _state = TunnelState.disconnecting;
    _notify();
    await _safeStop();
    _state = TunnelState.disconnected;
    _activeHost = null;
    _tunAddress = null;
    _probe = null;
    _error = null;
    _notify();
  }

  /// Stops the tunnel and resets state to disconnected (used on sign out).
  Future<void> reset() async {
    _opGen++;
    await _safeStop();
    _state = TunnelState.disconnected;
    _node = null;
    _activeHost = null;
    _tunAddress = null;
    _probe = null;
    _error = null;
    _notify();
  }

  Future<void> _safeStop() async {
    _intentionalStop = true;
    try {
      await _engine.stop();
    } catch (_) {
      // Stop failures must not mask the original error.
    } finally {
      _intentionalStop = false;
    }
  }

  void _fail(AppError error) {
    _logger?.error('tunnel failed: ${error.code.name}');
    _state = TunnelState.error;
    _error = error;
    _activeHost = null;
    _tunAddress = null;
    _notify();
  }

  void dispose() {
    unawaited(_eventSub?.cancel());
    _eventSub = null;
    onChanged = null;
  }
}
