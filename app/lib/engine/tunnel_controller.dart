import 'dart:async';

import '../core/config/singbox_config_builder.dart';
import '../core/domain/app_error.dart';
import '../core/domain/connection_state.dart';
import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/logging/redacted_logger.dart';
import '../core/storage/secure_credential_store.dart';
import 'latency_service.dart';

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
/// and a real probe through the `proxy` outbound succeeded. Before creating
/// TUN/VPN, it can race unlocked sibling hosts via [HostLatencyProber] (zero
/// TUN) so the fastest reachable host leads the `urltest` pool and `407`
/// credentials refresh before touching system routes.
///
/// A single manual probe timeout never disconnects an otherwise healthy tunnel.
class TunnelController {
  TunnelController({
    required VpnProvider provider,
    required TunnelEngine engine,
    required CredentialStore store,
    SingboxConfigBuilder? configBuilder,
    HostLatencyProber? latencyProber,
    void Function(List<HostLatencyEntry>)? onHostsMeasured,
    Map<String, HostLatencyEntry> Function()? latencySnapshot,
    List<String> Function()? extraRemoteDomains,
    void Function(AppError error)? onSessionFatal,
    void Function(String reason)? onNetworkChanged,
    RedactedLogger? logger,
  })  : _provider = provider,
        _engine = engine,
        _store = store,
        _configBuilder = configBuilder ?? SingboxConfigBuilder(),
        _latencyProber = latencyProber,
        _onHostsMeasured = onHostsMeasured,
        _latencySnapshot = latencySnapshot,
        _extraRemoteDomains = extraRemoteDomains,
        _onSessionFatal = onSessionFatal,
        _onNetworkChanged = onNetworkChanged,
        _logger = logger {
    _eventSub = _engine.events.listen(_onEngineEvent);
  }

  final VpnProvider _provider;
  final TunnelEngine _engine;
  final CredentialStore _store;
  final SingboxConfigBuilder _configBuilder;
  final HostLatencyProber? _latencyProber;
  final void Function(List<HostLatencyEntry>)? _onHostsMeasured;
  final Map<String, HostLatencyEntry> Function()? _latencySnapshot;
  final List<String> Function()? _extraRemoteDomains;
  final void Function(AppError error)? _onSessionFatal;
  final void Function(String reason)? _onNetworkChanged;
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
    if (event.kind == 'network_changed') {
      final reason = event.message ?? 'changed';
      _logger?.info('network changed: $reason');
      _onNetworkChanged?.call(reason);
      return;
    }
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
    List<({ServerNode node, List<ServerNode> siblings})> fallbackCandidates =
        const <({ServerNode node, List<ServerNode> siblings})>[],
  }) async {
    if (isBusy) return;
    final gen = ++_opGen;
    await _establish(
      gen: gen,
      session: session,
      primary: (node: node, siblings: siblings),
      fallbacks: fallbackCandidates,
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
    required ({ServerNode node, List<ServerNode> siblings}) primary,
    required List<({ServerNode node, List<ServerNode> siblings})> fallbacks,
    required bool switching,
  }) async {
    _state = switching ? TunnelState.switching : TunnelState.connecting;
    _error = null;
    _probe = null;
    _activeHost = null;
    _tunAddress = null;
    _node = primary.node;
    _notify();

    ProxyCredentials credentials;
    try {
      credentials = await _loadCredentials(session, forceRefresh: false);
    } on AppError catch (err) {
      if (gen != _opGen) return;
      await _safeStop();
      if (isSessionFatal(err.code) || err.code == AppErrorCode.accountSuspended) {
        _onSessionFatal?.call(err);
      }
      _fail(err);
      return;
    }
    if (gen != _opGen) return;

    // Bound total datacenter attempts (preferred + up to 1 fallback alternative).
    final dcAttempts = <({ServerNode node, List<ServerNode> siblings})>[
      primary,
      for (final fb in fallbacks)
        if (fb.node.dcId != primary.node.dcId) fb,
    ];
    final maxDcAttempts = dcAttempts.length > 2 ? 2 : dcAttempts.length;

    AppError? lastError;
    var credRefreshed = false;

    for (var i = 0; i < maxDcAttempts; i++) {
      final attempt = dcAttempts[i];
      if (gen != _opGen) return;
      final candidates = <ServerNode>[
        attempt.node,
        ...attempt.siblings.where(
          (s) => s.dcId == attempt.node.dcId && s.hostname != attempt.node.hostname && !s.locked,
        ),
      ];
      _node = attempt.node;
      _notify();

      while (true) {
        if (gen != _opGen) return;
        // Pre-order siblings via lightweight direct probe (zero TUN) so the
        // fastest healthy host leads the urltest pool instead of stalling on a
        // dead sibling. Only probe unfresh entries inside the top-6 pool.
        var ordered = candidates;
        if (_latencyProber != null) {
          final existing = _latencySnapshot?.call() ?? const <String, HostLatencyEntry>{};
          final poolCandidates = candidates.take(6).toList(growable: false);
          final toProbe = poolCandidates
              .where((n) => !(existing[n.hostname]?.isFresh() ?? false))
              .map((c) => c.hostname)
              .toList(growable: false);
          var merged = existing;
          if (toProbe.isNotEmpty) {
            _logger?.info('probing ${toProbe.length} sibling host(s) for dc=${attempt.node.dcId}');
            final measured = await _latencyProber.probeHosts(
              hosts: toProbe,
              credentials: credentials,
              timeoutMs: 3200,
              concurrency: 6,
              isCancelled: () => gen != _opGen,
            );
            if (gen != _opGen) return;
            if (measured.isNotEmpty) {
              _onHostsMeasured?.call(measured);
              final authFailed = measured.every((m) => m.state == HostLatencyState.authError);
              if (authFailed && !credRefreshed) {
                credRefreshed = true;
                _logger?.warn('sibling probe returned 407; refreshing credentials once');
                try {
                  credentials = await _loadCredentials(session, forceRefresh: true);
                } on AppError catch (refreshErr) {
                  if (gen != _opGen) return;
                  await _safeStop();
                  if (isSessionFatal(refreshErr.code) || refreshErr.code == AppErrorCode.accountSuspended) {
                    _onSessionFatal?.call(refreshErr);
                  }
                  _fail(refreshErr);
                  return;
                }
                continue;
              }
              merged = <String, HostLatencyEntry>{
                ...existing,
                for (final m in measured) m.host: m,
              };
            }
          }
          ordered = orderSiblingsByLatency(candidates, merged);
          final reachableOnly = ordered
              .where((n) => merged[n.hostname]?.state == HostLatencyState.reachable)
              .toList(growable: false);
          final poolAllUnreachable = poolCandidates.isNotEmpty &&
              poolCandidates.every((n) => merged[n.hostname]?.state == HostLatencyState.unreachable);
          if (reachableOnly.isNotEmpty) {
            ordered = reachableOnly;
          } else if (poolAllUnreachable) {
            lastError = const AppError(AppErrorCode.probeTimeout, detail: 'no reachable host in location');
            if (i + 1 < maxDcAttempts) {
              _logger?.warn('dc=${attempt.node.dcId} has no reachable hosts; trying fallback location');
              break;
            }
          }
        }

        final primaryNode = ordered.first;
        final siblingHosts = ordered.map((c) => c.hostname).toList(growable: false);
        _node = primaryNode;
        _notify();

        try {
          await _startAndProbe(gen, primaryNode, credentials, siblingHosts);
          if (gen != _opGen) return;
          _activeHost = primaryNode.hostname;
          _state = TunnelState.connected;
          _error = null;
          _logger?.info(
            'connected host=${primaryNode.hostname} pool=${siblingHosts.length} '
            'rtt=${_probe?.rttMs}ms warm=${_probe?.rttIsWarm == true} '
            'total=${_probe?.totalMs ?? _probe?.rttMs}ms',
          );
          _notify();
          return;
        } on AppError catch (err) {
          if (gen != _opGen) return;
          if (err.code == AppErrorCode.proxyAuthRequired && !credRefreshed) {
            credRefreshed = true;
            _logger?.warn('proxy returned 407; refreshing credentials once');
            await _safeStop();
            try {
              credentials = await _loadCredentials(session, forceRefresh: true);
            } on AppError catch (refreshErr) {
              if (gen != _opGen) return;
              if (isSessionFatal(refreshErr.code) || refreshErr.code == AppErrorCode.accountSuspended) {
                _onSessionFatal?.call(refreshErr);
              }
              _fail(refreshErr);
              return;
            }
            continue;
          }
          lastError = err;
          await _safeStop();
          if (_canFallbackToAnotherDc(err) && i + 1 < maxDcAttempts) {
            _logger?.warn('dc=${attempt.node.dcId} failed (${err.code.name}); trying fallback location');
            break;
          }
          _fail(lastError);
          return;
        }
      }
    }

    if (gen != _opGen) return;
    await _safeStop();
    _fail(lastError ?? const AppError(AppErrorCode.probeTimeout));
  }

  bool _canFallbackToAnotherDc(AppError err) =>
      err.code == AppErrorCode.probeTimeout ||
      err.code == AppErrorCode.probeFailed ||
      err.code == AppErrorCode.tlsError;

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
    List<String> siblingHostnames,
  ) async {
    final extraDomains = _extraRemoteDomains?.call() ?? const <String>[];
    final configJson = _configBuilder.buildJson(
      hostname: node.hostname,
      username: credentials.username,
      password: credentials.password,
      siblingHostnames: siblingHostnames,
      extraRemoteDomains: extraDomains,
    );
    final probeConfigJson = _configBuilder.buildProbeJson(
      hostname: node.hostname,
      username: credentials.username,
      password: credentials.password,
      siblingHostnames: siblingHostnames,
      extraRemoteDomains: extraDomains,
    );
    final startWatch = Stopwatch()..start();
    _logger?.info('starting core for host=${node.hostname} pool=${siblingHostnames.length}');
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
    final startElapsed = startWatch.elapsedMilliseconds;
    final probeWatch = Stopwatch()..start();
    final result = await _engine.probe(
      targetHost: SingboxConfigBuilder.defaultProbeTarget,
      timeoutMs: 7500,
      detailed: false,
    );
    probeWatch.stop();
    if (gen != _opGen) return;
    _probe = result;
    _notify();
    if (result.ok) {
      _logger?.info(
        'probe passed start=${startElapsed}ms probe=${probeWatch.elapsedMilliseconds}ms '
        'establish=${result.establishMs ?? -1}ms target_tls=${result.targetTlsMs ?? -1}ms '
        'http=${result.httpMs ?? -1}ms warm_rtt=${result.warmRttMs ?? -1}ms',
      );
      return;
    }
    final safeDetail = (result.error ?? '').trim();
    _logger?.warn(
      'probe failed status=${result.status.name} start=${startElapsed}ms '
      'probe=${probeWatch.elapsedMilliseconds}ms establish=${result.establishMs ?? -1}ms '
      'total=${result.totalMs ?? -1}ms${safeDetail.isNotEmpty ? ' err=$safeDetail' : ''}',
    );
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

  /// Manual re-check while connected. When [detailed] is true, runs the
  /// full per-phase timing breakdown. A single manual probe timeout or
  /// transient failure NEVER disconnects an otherwise healthy tunnel; it
  /// updates [probe] so the UI can report the check result cleanly.
  Future<ProbeResult?> probeNow({
    String targetHost = SingboxConfigBuilder.defaultProbeTarget,
    int timeoutMs = 8000,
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
    if (!result.ok) {
      _logger?.warn('manual probe did not pass (${result.status.name}); keeping tunnel active');
    }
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
