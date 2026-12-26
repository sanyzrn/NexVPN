import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/config/singbox_config_builder.dart';
import '../core/domain/app_error.dart';
import '../core/domain/connection_state.dart';
import '../core/domain/server_node.dart';
import '../core/domain/provider_metadata.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/logging/redacted_logger.dart';
import '../core/storage/secure_credential_store.dart';
import 'latency_service.dart';

typedef ServerCandidate = ({ServerNode node, List<ServerNode> siblings});

typedef ReplacementFinder = Future<List<ServerCandidate>> Function({
  required AuthSession session,
  required int excludeDcId,
  required Map<int, DateTime> cooldowns,
  required List<int> ports,
  required String? excludeTunIp,
});

/// Snapshot of the tunnel state for the UI.
class TunnelSnapshot {
  const TunnelSnapshot({
    required this.state,
    this.phase = TunnelPhase.idle,
    this.isCancelling = false,
    this.requiresDisconnect = false,
    this.node,
    this.activeHost,
    this.activePort,
    this.tunAddress,
    this.probe,
    this.error,
    this.autoSwitchEnabled = false,
    this.autoSwitchIntervalSeconds = 15,
    this.lastSwitchReason,
    this.lastSwitchFromDcId,
    this.reconnectAttempt = 0,
  });

  final TunnelState state;
  final TunnelPhase phase;
  final bool isCancelling;
  final bool requiresDisconnect;
  final ServerNode? node;
  final String? activeHost;
  final int? activePort;
  final String? tunAddress;
  final ProbeResult? probe;
  final AppError? error;
  final bool autoSwitchEnabled;
  final int autoSwitchIntervalSeconds;
  final String? lastSwitchReason;
  final int? lastSwitchFromDcId;
  final int reconnectAttempt;

  int? get rttMs => probe?.ok == true ? probe?.rttMs : null;

  bool get isBusy =>
      isCancelling ||
      state == TunnelState.connecting ||
      state == TunnelState.switching ||
      state == TunnelState.reconnecting ||
      state == TunnelState.disconnecting;

  bool get canCancel =>
      !isCancelling &&
      (state == TunnelState.connecting ||
          state == TunnelState.switching ||
          state == TunnelState.reconnecting);
}

/// Finite state machine for the tunnel:
/// disconnected -> connecting -> connected -> switching / reconnecting ->
/// disconnecting, with explicit cancel and typed error states.
///
/// Design invariants:
/// - Reports `connected` ONLY after the engine started and a real probe through
///   the `proxy` outbound succeeded.
/// - Supports verified Windscribe HTTPS proxy ports only (`443` and `9443`),
///   with optional `Auto` failover (never bypassing TLS or falling back on 407
///   or DNS failures).
/// - Optional Auto-switch periodically verifies real traffic through the active
///   tunnel, confirms loss with a second target before switching, uses cooldown
///   and a circuit breaker to prevent flapping/loops, keeps DNS hijacked while
///   searching/switching, and NEVER reconnects after manual disconnect/cancel.
class TunnelController {
  TunnelController({
    required VpnProvider provider,
    required TunnelEngine engine,
    required CredentialStore store,
    HostLatencyProber? latencyProber,
    void Function(List<HostLatencyEntry>)? onHostsMeasured,
    Map<String, HostLatencyEntry> Function()? latencySnapshot,
    List<String> Function()? extraRemoteDomains,
    ReplacementFinder? findReplacementCandidates,
    void Function(AppError error)? onSessionFatal,
    void Function(String reason)? onNetworkChanged,
    ProxyPortMode initialPortMode = ProxyPortMode.auto,
    bool initialAutoSwitchEnabled = false,
    int initialAutoSwitchIntervalSeconds = 15,
    Duration? confirmDelay,
    Duration? autoSwitchCooldownOverride,
    Duration? retryBackoffOverride,
    DateTime Function()? now,
    RedactedLogger? logger,
  })  :         _provider = provider,
        _engine = engine,
        _store = store,
        _latencyProber = latencyProber,
        _onHostsMeasured = onHostsMeasured,
        _latencySnapshot = latencySnapshot,
        _extraRemoteDomains = extraRemoteDomains,
        _findReplacementCandidates = findReplacementCandidates,
        _onSessionFatal = onSessionFatal,
        _onNetworkChanged = onNetworkChanged,
        _portMode = initialPortMode,
        _autoSwitchEnabled = initialAutoSwitchEnabled,
        _autoSwitchIntervalSeconds = _normalizeInterval(initialAutoSwitchIntervalSeconds),
        _confirmDelay = confirmDelay ?? const Duration(milliseconds: 1200),
        _autoSwitchCooldownOverride = autoSwitchCooldownOverride,
        _retryBackoffOverride = retryBackoffOverride,
        _now = now ?? DateTime.now,
        _logger = logger {
    _eventSub = _engine.events.listen(_onEngineEvent);
  }

  static const List<int> allowedIntervals = <int>[5, 10, 15, 30, 60];
  static const int _maxSwitchesPerWindow = 3;
  static const Duration _switchWindow = Duration(minutes: 5);
  static const Duration _dcCooldownDuration = Duration(minutes: 2);

  static int _normalizeInterval(int seconds) =>
      allowedIntervals.contains(seconds) ? seconds : 15;

  VpnProvider _provider;
  VpnProvider? _pendingProvider;
  ProbeResult? _probeBeforeSwitch;
  VpnProvider get _target => _pendingProvider ?? _provider;
  VpnProviderId get serviceId => _provider.providerId;
  AuthSession? get connectedSession => _activeSession;

  void selectIdleProvider(VpnProvider service) {
    if (!_coreRunning && !isBusy) _provider = service;
  }
  final TunnelEngine _engine;
  final CredentialStore _store;
  final HostLatencyProber? _latencyProber;
  final void Function(List<HostLatencyEntry>)? _onHostsMeasured;
  final Map<String, HostLatencyEntry> Function()? _latencySnapshot;
  final List<String> Function()? _extraRemoteDomains;
  final ReplacementFinder? _findReplacementCandidates;
  final void Function(AppError error)? _onSessionFatal;
  final void Function(String reason)? _onNetworkChanged;
  final Duration _confirmDelay;
  final Duration? _autoSwitchCooldownOverride;
  final Duration? _retryBackoffOverride;
  final DateTime Function() _now;
  final RedactedLogger? _logger;

  StreamSubscription<EngineEvent>? _eventSub;
  void Function()? onChanged;

  TunnelState _state = TunnelState.disconnected;
  TunnelPhase _phase = TunnelPhase.idle;
  bool _isCancelling = false;
  ServerNode? _node;
  ServerNode? _connectedNode;
  List<ServerNode> _activeSiblings = const <ServerNode>[];
  AuthSession? _activeSession;
  String? _activeHost;
  int? _activePort;
  int? _workingPort;
  String? _tunAddress;
  ProbeResult? _probe;
  AppError? _error;

  ProxyPortMode _portMode;
  bool _autoSwitchEnabled;
  int _autoSwitchIntervalSeconds;
  String? _lastSwitchReason;
  int? _lastSwitchFromDcId;
  int _reconnectAttempt = 0;

  int _opGen = 0;
  int _networkEpoch = 0;
  bool _engineRecoveryUsed = false;
  bool _manualProbe = false;
  DateTime? _lastCheck;
  int get networkEpoch => _networkEpoch;

  void onResume() {
    final last = _lastCheck;
    if (_state == TunnelState.connected && _autoSwitchEnabled &&
        (last == null || _now().difference(last).inSeconds >= _autoSwitchIntervalSeconds)) {
      unawaited(_runHealthCheck());
    }
  }

  void networkChanged(String reason) =>
      _onEngineEvent(EngineEvent(kind: 'network_changed', message: reason));
  bool _intentionalStop = false;
  bool _manualDisconnect = false;
  bool _networkLost = false;
  bool _coreRunning = false;
  bool _healthCheckInFlight = false;
  bool _autoSwitchInFlight = false;
  bool _activeOpIsAutoSwitch = false;
  bool _pausedByNetworkLoss = false;
  bool _switchCommittedToEngine = false;
  Timer? _healthTimer;
  Timer? _retrySearchTimer;
  final List<DateTime> _switchTimestamps = <DateTime>[];
  final Map<int, DateTime> _dcCooldowns = <int, DateTime>{};

  TunnelState get state => _state;
  ServerNode? get node => _node;
  String? get activeHost => _activeHost;
  int? get activePort => _activePort;
  String? get tunAddress => _tunAddress;
  ProbeResult? get probe => _probe;
  AppError? get error => _error;
  bool get isBusy =>
      _isCancelling ||
      _state == TunnelState.connecting ||
      _state == TunnelState.switching ||
      _state == TunnelState.reconnecting ||
      _state == TunnelState.disconnecting;

  TunnelSnapshot get snapshot => TunnelSnapshot(
        state: _state,
        phase: _phase,
        isCancelling: _isCancelling,
        requiresDisconnect: _coreRunning && (_state == TunnelState.error ||
            (_switchCommittedToEngine && _connectedNode != null)),
        node: _node,
        activeHost: _activeHost,
        activePort: _activePort,
        tunAddress: _tunAddress,
        probe: _probe,
        error: _error,
        autoSwitchEnabled: _autoSwitchEnabled,
        autoSwitchIntervalSeconds: _autoSwitchIntervalSeconds,
        lastSwitchReason: _lastSwitchReason,
        lastSwitchFromDcId: _lastSwitchFromDcId,
        reconnectAttempt: _reconnectAttempt,
      );

  void _notify() => onChanged?.call();

  void updatePortMode(ProxyPortMode mode) {
    if (_portMode == mode) return;
    _portMode = mode;
    if (mode != ProxyPortMode.auto) {
      _workingPort = mode.primaryPort;
    }
    _notify();
  }

  void updateAutoSwitch({required bool enabled, required int intervalSeconds}) {
    final safeInterval = _normalizeInterval(intervalSeconds);
    final changed = _autoSwitchEnabled != enabled || _autoSwitchIntervalSeconds != safeInterval;
    _autoSwitchEnabled = enabled;
    _autoSwitchIntervalSeconds = safeInterval;
    if (!enabled) {
      _cancelHealthTimers();
      // Abort any in-flight auto-switch search / pre-commit switch immediately
      // so turning Auto-switch off never completes a pending server change.
      if ((_activeOpIsAutoSwitch || _autoSwitchInFlight || _state == TunnelState.reconnecting) &&
          !_switchCommittedToEngine &&
          !_isCancelling) {
        _opGen++;
        _restoreAfterAbortedAutoSwitch();
      }
    } else if (_state == TunnelState.connected && !_manualDisconnect && !_networkLost) {
      _scheduleHealthCheck();
    }
    if (changed) _notify();
  }

  void _restoreAfterAbortedAutoSwitch() {
    _cancelHealthTimers();
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _pausedByNetworkLoss = false;
    _isCancelling = false;
    _phase = TunnelPhase.idle;
    if (_coreRunning && _connectedNode != null) {
      if (_pendingProvider != null || _state == TunnelState.switching) {
        _pendingProvider = null;
        _probe = _probeBeforeSwitch;
      }
      _state = TunnelState.connected;
      _node = _connectedNode;
      _error = null;
    } else if (_state == TunnelState.reconnecting || _state == TunnelState.switching) {
      _state = TunnelState.disconnected;
      _activeHost = null;
      _activePort = null;
      _tunAddress = null;
    }
    _notify();
  }

  /// Candidate proxy ports for a specific server node. Mixed-port server
  /// lists resolve each node's own port instead of reusing the connected or
  /// last selected node's port.
  List<int> candidatePortsFor(ServerNode? node) => _target.candidatePorts(
        portMode: _portMode,
        workingPort: _pendingProvider == null ? _workingPort : null,
        node: node,
      );

  List<int> get candidatePorts => candidatePortsFor(_connectedNode ?? _node);

  void _cancelHealthTimers() {
    _healthTimer?.cancel();
    _healthTimer = null;
    _retrySearchTimer?.cancel();
    _retrySearchTimer = null;
  }

  void _pruneSwitchHistory(DateTime now) {
    _switchTimestamps.removeWhere((t) => now.difference(t) > _switchWindow);
    _dcCooldowns.removeWhere((_, until) => !now.isBefore(until));
  }

  Duration get _minSwitchCooldown {
    if (_autoSwitchCooldownOverride != null) return _autoSwitchCooldownOverride;
    final secs = _autoSwitchIntervalSeconds < 15 ? 15 : (_autoSwitchIntervalSeconds > 30 ? 30 : _autoSwitchIntervalSeconds);
    return Duration(seconds: secs);
  }

  void _scheduleHealthCheck() {
    _healthTimer?.cancel();
    _healthTimer = null;
    if (!_autoSwitchEnabled ||
        _manualDisconnect ||
        _networkLost ||
        _state != TunnelState.connected ||
        _activeSession == null ||
        _node == null) {
      return;
    }
    _healthTimer = Timer(Duration(seconds: _autoSwitchIntervalSeconds), () {
      unawaited(_runHealthCheck());
    });
  }

  @visibleForTesting
  Future<void> runHealthCheckForTest() => _runHealthCheck();

  Future<void> _runHealthCheck() async {
    if (_manualProbe) {
      _scheduleHealthCheck();
      return;
    }
    if (_healthCheckInFlight ||
        !_autoSwitchEnabled ||
        _manualDisconnect ||
        _networkLost ||
        _state != TunnelState.connected ||
        _activeSession == null ||
        _node == null) {
      return;
    }
    final gen = _opGen;
    final network = _networkEpoch;
    _lastCheck = _now();
    _healthCheckInFlight = true;
    try {
      final first = await _engine.probe(
        targetHost: SingboxConfigBuilder.defaultProbeTarget,
        timeoutMs: 4500,
        detailed: false,
      );
      if (gen != _opGen || network != _networkEpoch ||
          !_autoSwitchEnabled ||
          _manualDisconnect ||
          _state != TunnelState.connected) {
        return;
      }
      if (first.ok) {
        if (_probe?.ok == false) _logger?.info('active path recovered without switching');
        _error = null;
        _probe = first;
        _reconnectAttempt = 0;
        _notify();
        return;
      }

      // 407 affects credentials globally; do NOT bounce between servers blindly.
      if (first.status == ProbeStatus.proxyAuthRequired) {
        await _recoverFrom407DuringHealthCheck(gen);
        return;
      }

      _logger?.warn('health primary=${first.status.name} phase=${first.phase} ms=${first.totalMs}');
      // Two failed synthetic destinations are evidence, not proof of an outage.
      if (_confirmDelay > Duration.zero) {
        await Future<void>.delayed(_confirmDelay);
      }
      if (gen != _opGen || network != _networkEpoch ||
          !_autoSwitchEnabled ||
          _manualDisconnect ||
          _networkLost ||
          _state != TunnelState.connected) {
        return;
      }
      final confirm = await _engine.probe(
        targetHost: SingboxConfigBuilder.secondaryProbeTarget,
        timeoutMs: 4500,
        detailed: false,
      );
      if (gen != _opGen || network != _networkEpoch ||
          !_autoSwitchEnabled ||
          _manualDisconnect ||
          _networkLost ||
          _state != TunnelState.connected) {
        return;
      }
      if (confirm.ok) {
        _logger?.info('auto-switch confirmation succeeded; keeping current server');
        _error = null;
        _reconnectAttempt = 0;
        _probe = confirm;
        _notify();
        return;
      }
      if (confirm.status == ProbeStatus.proxyAuthRequired) {
        await _recoverFrom407DuringHealthCheck(gen);
        return;
      }

      _probe = confirm;
      _logger?.warn('health secondary=${confirm.status.name} phase=${confirm.phase} ms=${confirm.totalMs}; searching');
      await _triggerAutoSwitch(gen);
    } finally {
      _healthCheckInFlight = false;
      if (gen == _opGen &&
          _state == TunnelState.connected &&
          _autoSwitchEnabled &&
          !_manualDisconnect &&
          !_networkLost) {
        _scheduleHealthCheck();
      }
    }
  }

  Future<void> _recoverFrom407DuringHealthCheck(int gen) async {
    final session = _activeSession;
    final node = _node;
    if (session == null || node == null) return;
    _logger?.warn('health check returned 407; refreshing proxy credentials once');
    _state = TunnelState.reconnecting;
    _phase = TunnelPhase.verifyingPath;
    _notify();
    try {
      final creds = await _provider.fetchProxyCredentials(session);
      if (gen != _opGen || _manualDisconnect) return;
      final port = _activePort ??
          _provider.candidatePorts(
            portMode: _portMode,
            workingPort: _workingPort,
            node: node,
          ).first;
      await _startAndProbe(
        gen,
        node,
        creds,
        _activeSiblings
            .where((s) => candidatePortsFor(s).contains(port))
            .map((s) => s.hostname)
            .toList(growable: false),
        port: port,
        preferReload: _coreRunning,
      );
      if (gen != _opGen || _manualDisconnect) return;
      _switchCommittedToEngine = false;
      _connectedNode = node;
      _state = TunnelState.connected;
      _phase = TunnelPhase.idle;
      _error = null;
      _notify();
    } on AppError catch (err) {
      if (gen != _opGen || _manualDisconnect) return;
      await _attemptFailed(gen, err);
    }
  }

  Future<void> _triggerAutoSwitch(int gen, {bool isRetry = false}) async {
    if (_manualDisconnect || gen != _opGen) return;
    if (!_autoSwitchEnabled) {
      if (_state == TunnelState.reconnecting) {
        _restoreAfterAbortedAutoSwitch();
      }
      return;
    }
    if (_networkLost) {
      if (_state == TunnelState.reconnecting) {
        _pausedByNetworkLoss = true;
      }
      return;
    }
    final session = _activeSession;
    final failedNode = _connectedNode ?? _node;
    final finder = _findReplacementCandidates;
    if (session == null || failedNode == null || finder == null) {
      if (_state == TunnelState.reconnecting) {
        _restoreAfterAbortedAutoSwitch();
      }
      return;
    }

    final now = _now();
    _pruneSwitchHistory(now);

    // Enforce anti-flap cooldown between consecutive automatic switches, but
    // never leave an already-reconnecting state stranded without a retry timer.
    if (!isRetry && _switchTimestamps.isNotEmpty) {
      final elapsed = now.difference(_switchTimestamps.last);
      if (elapsed < _minSwitchCooldown) {
        _logger?.info('auto-switch deferred by cooldown (${elapsed.inSeconds}s)');
        return;
      }
    }

    // Never open the default route just because a probe budget ran out.
    if (_switchTimestamps.length >= _maxSwitchesPerWindow) {
      _logger?.warn('switch budget reached; preserving tunnel and monitoring');
      _restoreAfterAbortedAutoSwitch();
      _scheduleHealthCheck();
      return;
    }

    final switchGen = ++_opGen;
    _cancelHealthTimers();
    _pausedByNetworkLoss = false;
    _autoSwitchInFlight = true;
    _activeOpIsAutoSwitch = true;
    final watch = Stopwatch()..start();
    _dcCooldowns[failedNode.dcId] = now.add(_dcCooldownDuration);
    _reconnectAttempt++;

    // Keep the current tunnel active (strict_route + hijacked DNS) while searching
    // for a healthy replacement so traffic and DNS do not leak to the ISP.
    _state = TunnelState.reconnecting;
    _phase = TunnelPhase.findingHealthyServer;
    _error = null;
    _notify();

    try {
      List<ServerCandidate> replacements = const <ServerCandidate>[];
      try {
        replacements = await finder(
          session: session,
          excludeDcId: failedNode.dcId,
          cooldowns: Map<int, DateTime>.from(_dcCooldowns),
          ports: candidatePorts,
          excludeTunIp: _tunAddress,
        ).timeout(const Duration(seconds: 16));
      } catch (_) {
        replacements = const <ServerCandidate>[];
      }
      if (switchGen != _opGen || _manualDisconnect) return;
      if (!_autoSwitchEnabled) {
        _restoreAfterAbortedAutoSwitch();
        return;
      }
      if (_networkLost) {
        _pausedByNetworkLoss = true;
        return;
      }

      _logger?.info('search healthy=${replacements.length} ms=${watch.elapsedMilliseconds}');
      final current = await _engine.probe(
        targetHost: SingboxConfigBuilder.defaultProbeTarget, timeoutMs: 4500);
      if (switchGen != _opGen || _manualDisconnect || _networkLost) return;
      _probe = current;
      if (current.ok) {
        _logger?.info('current path recovered during search; retained dc=${failedNode.dcId} ms=${watch.elapsedMilliseconds}');
        _reconnectAttempt = 0;
        _restoreAfterAbortedAutoSwitch();
        _scheduleHealthCheck();
        return;
      }
      if (current.status == ProbeStatus.proxyAuthRequired) {
        await _recoverFrom407DuringHealthCheck(switchGen);
        if (switchGen == _opGen) _scheduleHealthCheck();
        return;
      }
      if (replacements.isEmpty) {
        final retryDelay = _retryBackoffOverride ??
            Duration(seconds: (_autoSwitchIntervalSeconds * (1 << _reconnectAttempt.clamp(1, 3))).clamp(15, 120));
        _logger?.warn('no healthy replacement found; retrying search in ${retryDelay.inSeconds}s');
        _retrySearchTimer = Timer(retryDelay, () {
          if (switchGen != _opGen || _manualDisconnect) return;
          if (!_autoSwitchEnabled) {
            _restoreAfterAbortedAutoSwitch();
            return;
          }
          if (_networkLost) {
            _pausedByNetworkLoss = true;
            return;
          }
          _retrySearchTimer = null;
          _restoreAfterAbortedAutoSwitch();
          unawaited(_runHealthCheck());
        });
        return;
      }

      _switchTimestamps.add(_now());
      _logger?.info('current path still failing; verifying replacement dc=${replacements.first.node.dcId}');
      await _establish(
        gen: switchGen,
        session: session,
        primary: replacements.first,
        fallbacks: replacements.skip(1).toList(growable: false),
        switching: true,
        isAutoSwitch: true,
      );
    } finally {
      if (switchGen == _opGen) {
        _autoSwitchInFlight = false;
        _activeOpIsAutoSwitch = false;
        // Guarantee we never remain stranded in `reconnecting` with neither a
        // retry timer nor a network-loss pause flag waiting to resume.
        if (_state == TunnelState.reconnecting &&
            !_pausedByNetworkLoss &&
            _retrySearchTimer == null &&
            !_manualDisconnect &&
            !_isCancelling) {
          _restoreAfterAbortedAutoSwitch();
        }
      }
    }
  }

  void _onEngineEvent(EngineEvent event) {
    if (event.kind == 'network_changed') {
      _networkEpoch++;
      final reason = event.message ?? 'changed';
      _logger?.info('network changed: $reason');
      _workingPort = null;
      if (reason == 'switched' && _autoSwitchInFlight && !_switchCommittedToEngine) {
        _opGen++;
        _restoreAfterAbortedAutoSwitch();
      }
      if (reason == 'lost') {
        _networkLost = true;
        _cancelHealthTimers();
        if ((_state == TunnelState.reconnecting || _activeOpIsAutoSwitch) &&
            !_manualDisconnect && !_isCancelling && !_switchCommittedToEngine) {
          _state = TunnelState.reconnecting;
          _pausedByNetworkLoss = true;
          if (!_switchCommittedToEngine) {
            _opGen++;
            _autoSwitchInFlight = false;
            _activeOpIsAutoSwitch = false;
          }
        }
      } else {
        _networkLost = false;
        _dcCooldowns.clear();
        if (_state == TunnelState.reconnecting && !_manualDisconnect && !_isCancelling) {
          if (_pausedByNetworkLoss || (!_autoSwitchInFlight && _retrySearchTimer == null)) {
            _pausedByNetworkLoss = false;
            if (_autoSwitchEnabled && _activeSession != null && (_connectedNode ?? _node) != null) {
              _restoreAfterAbortedAutoSwitch();
              _scheduleHealthCheck();
              unawaited(_runHealthCheck());
            } else {
              _restoreAfterAbortedAutoSwitch();
            }
          }
        } else if (_state == TunnelState.connected && _autoSwitchEnabled && !_manualDisconnect) {
          _scheduleHealthCheck();
        }
      }
      _onNetworkChanged?.call(reason);
      return;
    }
    if (event.kind == 'status') {
      if (event.state == 'stopped' && ['manual', 'revoked'].contains(event.message)) {
        _pendingProvider = null;
        _manualDisconnect = true;
        ++_opGen;
        _cancelHealthTimers();
        _coreRunning = _switchCommittedToEngine = _autoSwitchInFlight = _activeOpIsAutoSwitch = false;
        _connectedNode = _node = null;
        _activeHost = _tunAddress = null;
        _activePort = null;
        _probe = null;
        _error = null;
        _state = TunnelState.disconnected;
        _phase = TunnelPhase.idle;
        _notify();
        return;
      }
      final addr = event.tunAddress;
      if (addr != null && addr.isNotEmpty && event.state != 'stopped') {
        _tunAddress = addr;
        _notify();
      }
      if (event.state == 'stopped' &&
          !_intentionalStop &&
          (_state == TunnelState.connected || _state == TunnelState.reconnecting || _state == TunnelState.switching)) {
        _pendingProvider = null;
        final recovery = _connectedNode;
        final session = _activeSession;
        final eligible = event.message == 'unexpected_exit' && _autoSwitchEnabled &&
            !_manualDisconnect && !_networkLost && !_engineRecoveryUsed;
        _logger?.error('core terminated unexpectedly; tunnel protection unavailable');
        _cancelHealthTimers();
        _coreRunning = false;
        _autoSwitchInFlight = false;
        _activeOpIsAutoSwitch = false;
        _pausedByNetworkLoss = false;
        _switchCommittedToEngine = false;
        _connectedNode = null;
        _opGen++;
        _activeHost = null;
        _activePort = null;
        _tunAddress = null;
        _probe = null;
        _isCancelling = false;
        _phase = TunnelPhase.idle;
        _error = const AppError(AppErrorCode.coreExited, detail: 'core exited unexpectedly');
        _state = TunnelState.error;
        if (eligible && session != null && recovery != null) {
          _engineRecoveryUsed = true;
          final gen = _opGen;
          _retrySearchTimer = Timer(const Duration(seconds: 3), () {
            if (_opGen != gen || _manualDisconnect || !_autoSwitchEnabled || _networkLost) return;
            _logger?.info('one recovery attempt after unexpected core exit');
            unawaited(_establish(gen: gen, session: session,
              primary: (node: recovery, siblings: _activeSiblings), fallbacks: const [],
              switching: false, isAutoSwitch: false));
          });
        }
        _notify();
      }
    } else if (event.kind == 'error' &&
        !_intentionalStop &&
        (_state == TunnelState.connected || _state == TunnelState.reconnecting || _state == TunnelState.switching)) {
      _logger?.error('runtime core error: ${event.error?.code.name ?? 'unknown'}');
      _cancelHealthTimers();
      _coreRunning = false;
      _autoSwitchInFlight = false;
      _activeOpIsAutoSwitch = false;
      _pausedByNetworkLoss = false;
      _switchCommittedToEngine = false;
      _connectedNode = null;
      _opGen++;
      _activeHost = null;
      _activePort = null;
      _tunAddress = null;
      _isCancelling = false;
      _phase = TunnelPhase.idle;
      _error = event.error ?? AppError(AppErrorCode.coreExited, detail: event.message);
      _state = TunnelState.error;
      _notify();
    }
  }

  Future<void> connect({
    VpnProvider? service,
    required AuthSession session,
    required ServerNode node,
    List<ServerNode> siblings = const <ServerNode>[],
    List<ServerCandidate> fallbackCandidates = const <ServerCandidate>[],
  }) async {
    if (isBusy || node.locked || (_coreRunning && _connectedNode == null)) return;
    if ((service ?? _provider).providerId != session.providerId || !session.isActive) return;
    _pendingProvider = service != null && service.providerId != serviceId ? service : null;
    _engineRecoveryUsed = false;
    _manualDisconnect = false;
    _networkLost = false;
    _pausedByNetworkLoss = false;
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _cancelHealthTimers();
    _switchTimestamps.clear();
    _reconnectAttempt = 0;
    _lastSwitchReason = null;
    _lastSwitchFromDcId = null;
    final wasConnected = _state == TunnelState.connected && _coreRunning;
    final gen = ++_opGen;
    await _establish(
      gen: gen,
      session: session,
      primary: (node: node, siblings: siblings),
      fallbacks: fallbackCandidates,
      switching: wasConnected,
      isAutoSwitch: false,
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
    required ServerCandidate primary,
    required List<ServerCandidate> fallbacks,
    required bool switching,
    required bool isAutoSwitch,
  }) async {
    if (!switching && _pendingProvider == null) _activeSession = session;
    _probeBeforeSwitch = switching && !isAutoSwitch ? _probe : null;
    _activeOpIsAutoSwitch = isAutoSwitch;
    _state = switching ? TunnelState.switching : TunnelState.connecting;
    _phase = isAutoSwitch ? TunnelPhase.autoSwitching : TunnelPhase.resolving;
    _isCancelling = false;
    _error = null;
    _probe = null;
    if (!switching) {
      _activeHost = null;
      _activePort = null;
      _tunAddress = null;
    }
    if (!switching) _node = primary.node;
    _notify();

    ProxyCredentials credentials;
    try {
      credentials = await _loadCredentials(session, forceRefresh: false);
    } on AppError catch (err) {
      if (gen != _opGen || _manualDisconnect) return;
      await _attemptFailed(gen, err);
      return;
    } catch (_) {
      await _attemptFailed(gen, const AppError(AppErrorCode.serverUnavailable));
      return;
    }
    if (gen != _opGen || _manualDisconnect) return;
    if (isAutoSwitch && !_autoSwitchEnabled) {
      _restoreAfterAbortedAutoSwitch();
      return;
    }
    if (isAutoSwitch && _networkLost) {
      _state = TunnelState.reconnecting;
      _phase = TunnelPhase.findingHealthyServer;
      _pausedByNetworkLoss = true;
      _notify();
      return;
    }

    // Bound total datacenter attempts (preferred + up to 2 fallback DCs).
    final dcAttempts = <ServerCandidate>[
      primary,
      for (final fb in fallbacks)
        if (fb.node.dcId != primary.node.dcId && !fb.node.locked) fb,
    ];
    final maxDcAttempts = dcAttempts.length > 3 ? 3 : dcAttempts.length;


    AppError? lastError;
    var credRefreshed = false;

    for (var i = 0; i < maxDcAttempts; i++) {
      final attempt = dcAttempts[i];
      final measured = _latencySnapshot?.call()[attempt.node.hostname];
      final candidates = <ServerNode>[
        attempt.node,
        ...attempt.siblings.where(
          (s) => s.dcId == attempt.node.dcId && s.hostname != attempt.node.hostname && !s.locked,
        ),
      ];
      // Mixed-port server lists (for example Firefox locations on 443 next to
      // locations on 2499) can contain siblings with different ports in one
      // datacenter. Build the port order from the nodes themselves and, inside
      // each port attempt, only use nodes that support that port. A sing-box
      // urltest group still shares one server port, so mismatched siblings are
      // never injected into its config.
      final ports = <int>[];
      for (final n in candidates) {
        for (final p in candidatePortsFor(n)) {
          if (!ports.contains(p)) ports.add(p);
        }
      }
      if (ports.isEmpty) continue;
      final preferred = measured?.port;
      if (preferred != null && measured!.isFresh() &&
          measured.state == HostLatencyState.reachable && ports.contains(preferred)) {
        ports.remove(preferred);
        ports.insert(0, preferred);
      }
      final portsToTry = isAutoSwitch ? [ports.first] : ports;
      if (gen != _opGen || _manualDisconnect) return;
      if (isAutoSwitch && !_autoSwitchEnabled) {
        _restoreAfterAbortedAutoSwitch();
        return;
      }
      if (isAutoSwitch && _networkLost) {
        _state = TunnelState.reconnecting;
        _phase = TunnelPhase.findingHealthyServer;
        _pausedByNetworkLoss = true;
        _notify();
        return;
      }
      if (!switching) _node = attempt.node;
      _notify();

      for (var pIdx = 0; pIdx < portsToTry.length; pIdx++) {
        final port = portsToTry[pIdx];
        final portCandidates = candidates
            .where((n) => candidatePortsFor(n).contains(port))
            .toList(growable: false);
        if (portCandidates.isEmpty) continue;
        if (gen != _opGen || _manualDisconnect) return;
        var retrySamePortAfter407 = false;
        var skipRemainingPortsForDc = false;

        do {
          retrySamePortAfter407 = false;
          if (gen != _opGen || _manualDisconnect) return;
          if (isAutoSwitch && !_autoSwitchEnabled) {
            _restoreAfterAbortedAutoSwitch();
            return;
          }
          if (isAutoSwitch && _networkLost) {
            _state = TunnelState.reconnecting;
            _phase = TunnelPhase.findingHealthyServer;
            _pausedByNetworkLoss = true;
            _notify();
            return;
          }

          var ordered = portCandidates;
          if (_latencyProber != null && !isAutoSwitch) {
            _phase = isAutoSwitch ? TunnelPhase.autoSwitching : TunnelPhase.resolving;
            _notify();
            final existing = <String, HostLatencyEntry>{
              for (final e in (_latencySnapshot?.call() ?? const <String, HostLatencyEntry>{}).entries)
                if (e.value.isFresh(expectedPort: port)) e.key: e.value,
            };
            final poolCandidates = portCandidates.take(6).toList(growable: false);
            final toProbe = poolCandidates
                .where((n) => !(existing[n.hostname]?.isFresh(expectedPort: port) ?? false))
                .map((c) => c.hostname)
                .toList(growable: false);
            var merged = existing;
            if (toProbe.isNotEmpty) {
              _logger?.info('probing ${toProbe.length} sibling host(s) for dc=${attempt.node.dcId} port=$port');
              final network = _networkEpoch;
              final measured = await _latencyProber.probeHosts(
                hosts: toProbe,
                credentials: credentials,
                port: port,
                timeoutMs: 3200,
                concurrency: 6,
                excludeTunIp: _tunAddress,
                isCancelled: () => gen != _opGen || _manualDisconnect,
              );
              if (gen != _opGen || _manualDisconnect) return;
              if (network != _networkEpoch) { merged = {}; } else if (measured.isNotEmpty) {
                _onHostsMeasured?.call(measured);
                final authFailed = measured.every((m) => m.state == HostLatencyState.authError);
                if (authFailed && !credRefreshed) {
                  credRefreshed = true;
                  _logger?.warn('sibling probe returned 407; refreshing credentials once');
                  try {
                    credentials = await _loadCredentials(session, forceRefresh: true);
                  } on AppError catch (refreshErr) {
                    if (gen != _opGen || _manualDisconnect) return;
                    await _attemptFailed(gen, refreshErr);
                    return;
                  }
                  retrySamePortAfter407 = true;
                  continue;
                }
                if (authFailed) {
                  await _attemptFailed(gen, const AppError(AppErrorCode.proxyAuthRequired, detail: 'proxy authentication required'));
                  return;
                }
                final allDnsFailed = measured.every((m) => m.status == ProbeStatus.dnsError);
                if (allDnsFailed) {
                  lastError = const AppError(AppErrorCode.dnsError, detail: 'dns lookup failed');
                  skipRemainingPortsForDc = true;
                  break;
                }
                merged = <String, HostLatencyEntry>{
                  ...existing,
                  for (final m in measured) m.host: m,
                };
              }
            }
            ordered = orderSiblingsByLatency(portCandidates, merged);
            final reachableOnly = ordered
                .where((n) => merged[n.hostname]?.state == HostLatencyState.reachable)
                .toList(growable: false);
            final poolAllUnreachable = poolCandidates.isNotEmpty &&
                poolCandidates.every((n) =>
                    merged[n.hostname]?.state == HostLatencyState.unreachable &&
                    merged[n.hostname]?.status != ProbeStatus.timeout &&
                    (merged[n.hostname]?.port == null || merged[n.hostname]?.port == port));
            if (reachableOnly.isNotEmpty) {
              ordered = reachableOnly;
            } else if (poolAllUnreachable) {
              final sampleErr = merged[poolCandidates.first.hostname]?.status;
              lastError = _statusToError(sampleErr ?? ProbeStatus.timeout, 'no reachable host on port $port');
              if (sampleErr == ProbeStatus.dnsError || sampleErr == ProbeStatus.tlsError) {
                skipRemainingPortsForDc = true;
                break;
              }
              if (pIdx + 1 < portsToTry.length) {
                _logger?.warn('dc=${attempt.node.dcId} unreachable on port $port; trying port ${portsToTry[pIdx + 1]}');
                break;
              }
              if (i + 1 < maxDcAttempts) {
                _logger?.warn('dc=${attempt.node.dcId} has no reachable hosts; trying fallback location');
                skipRemainingPortsForDc = true;
                break;
              }
            }
          }

          if (skipRemainingPortsForDc) break;
          if (gen != _opGen || _manualDisconnect) return;
          if (isAutoSwitch && !_autoSwitchEnabled) {
            _restoreAfterAbortedAutoSwitch();
            return;
          }
          if (isAutoSwitch && _networkLost) {
            _state = TunnelState.reconnecting;
            _phase = TunnelPhase.findingHealthyServer;
            _pausedByNetworkLoss = true;
            _notify();
            return;
          }

          final primaryNode = ordered.first;
          final siblingHosts = ordered.map((c) => c.hostname).toList(growable: false);
          if (!switching) _node = primaryNode;
          _notify();

          try {
            await _startAndProbe(
              gen,
              primaryNode,
              credentials,
              siblingHosts,
              port: port,
              preferReload: _coreRunning,
            );
            if (gen != _opGen || _manualDisconnect) return;
            if (isAutoSwitch) {
              _lastSwitchFromDcId = _connectedNode?.dcId;
              _lastSwitchReason = 'traffic_lost';
            }
            _switchCommittedToEngine = false;
            _probeBeforeSwitch = null;
            _provider = _target;
            _pendingProvider = null;
            _activeSession = session;
            _node = _connectedNode = primaryNode;
            _activeSiblings = ordered;
            _reconnectAttempt = 0;
            _activeHost = primaryNode.hostname;
            _activePort = port;
            _workingPort = port;
            _activeOpIsAutoSwitch = false;
            _pausedByNetworkLoss = false;
            _state = TunnelState.connected;
            _phase = TunnelPhase.idle;
            _error = null;
            _logger?.info(
              'connected host=${primaryNode.hostname} port=$port pool=${siblingHosts.length} '
              'rtt=${_probe?.rttMs}ms warm=${_probe?.rttIsWarm == true} '
              'total=${_probe?.totalMs ?? _probe?.rttMs}ms',
            );
            _notify();
            if (_autoSwitchEnabled && !_manualDisconnect && !_networkLost) {
              _scheduleHealthCheck();
            }
            return;
          } on AppError catch (err) {
            if (gen != _opGen || _manualDisconnect) return;
            if (err.code == AppErrorCode.proxyAuthRequired && !credRefreshed) {
              credRefreshed = true;
              _logger?.warn('proxy returned 407; refreshing credentials once');
              try {
                credentials = await _loadCredentials(session, forceRefresh: true);
              } on AppError catch (refreshErr) {
                if (gen != _opGen || _manualDisconnect) return;
                await _attemptFailed(gen, refreshErr);
                return;
              }
              retrySamePortAfter407 = true;
              continue;
            }
            lastError = err;
            final canTryAnotherPort = _canRetryAlternatePort(err) && pIdx + 1 < portsToTry.length;
            final canTryAnotherDc = _canFallbackToAnotherDc(err) && i + 1 < maxDcAttempts;
            if (!canTryAnotherPort && !canTryAnotherDc) {
              await _attemptFailed(gen, lastError);
              return;
            }

            if (canTryAnotherPort) {
              _logger?.warn('dc=${attempt.node.dcId} failed on port $port (${err.code.name}); trying port ${portsToTry[pIdx + 1]}');
              break;
            }
            _logger?.warn('dc=${attempt.node.dcId} failed (${err.code.name}); trying fallback location');
            skipRemainingPortsForDc = true;
            break;
          }
        } while (retrySamePortAfter407);

        if (skipRemainingPortsForDc) break;
      }
    }

    if (gen != _opGen || _manualDisconnect) return;
    await _attemptFailed(gen, lastError ?? const AppError(AppErrorCode.probeTimeout));
  }

  bool _canRetryAlternatePort(AppError err) =>
      err.code == AppErrorCode.tcpError ||
      err.code == AppErrorCode.probeTimeout ||
      err.code == AppErrorCode.trafficError ||
      err.code == AppErrorCode.probeFailed;

  bool _canFallbackToAnotherDc(AppError err) =>
      err.code == AppErrorCode.dnsError ||
      err.code == AppErrorCode.tcpError ||
      err.code == AppErrorCode.probeTimeout ||
      err.code == AppErrorCode.trafficError ||
      err.code == AppErrorCode.probeFailed;

  Future<ProxyCredentials> _loadCredentials(
    AuthSession session, {
    required bool forceRefresh,
  }) async {
    final service = _target;
    if (!forceRefresh) {
      final cached = await _store.readProxyCredentials(provider: session.providerId);
      if (cached != null && _credentialsUsable(cached)) return cached;
    }
    return service.fetchProxyCredentials(session);
  }

  /// Basic proxy credentials stay usable until rotated. Bearer ProxyPass JWTs
  /// are checked against their `exp` claim (never logging the token) so cached
  /// credentials are skipped when they are near or past expiry.
  bool _credentialsUsable(ProxyCredentials credentials) =>
      proxyCredentialsUsable(credentials, now: _now());

  Future<void> _attemptFailed(int gen, AppError error) async {
    if (gen != _opGen || _manualDisconnect) return;
    final foreign = _pendingProvider != null;
    _pendingProvider = null;
    if (foreign && _connectedNode == null) _node = null;
    if (_coreRunning && _connectedNode != null && error.code != AppErrorCode.coreExited &&
        (foreign || (!isSessionFatal(error.code) && error.code != AppErrorCode.accountSuspended))) {
      if (error.code == AppErrorCode.coreUnavailable) {
        // Preserve the interface on lost IPC acknowledgement. Identity is unknown.
        _connectedNode = _node = null;
        _activeHost = null;
        _activePort = null;
        _state = TunnelState.error;
        _phase = TunnelPhase.idle;
        _error = error;
        _notify();
        return;
      }
      _logger?.warn('candidate rejected (${error.code.name}); retaining active route');
      _restoreAfterAbortedAutoSwitch();
      _error = error;
      _notify();
      _scheduleHealthCheck();
      return;
    }
    await _safeStop();
    if (gen != _opGen || _manualDisconnect) return;
    if (!foreign && (isSessionFatal(error.code) || error.code == AppErrorCode.accountSuspended)) {
      _onSessionFatal?.call(error);
    }
    _fail(error);
  }

  Future<void> _startAndProbe(
    int gen,
    ServerNode node,
    ProxyCredentials credentials,
    List<String> siblingHostnames, {
    required int port,
    required bool preferReload,
  }) async {
    final extraDomains = _pendingProvider?.extraRemoteDomains ?? _extraRemoteDomains?.call() ?? const <String>[];
    late String configJson;
    late String probeConfigJson;
    try {
      configJson = _target.buildTunnelConfig(
        node: node,
        credentials: credentials,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraDomains,
      );
      probeConfigJson = _target.buildProbeConfig(
        node: node,
        credentials: credentials,
        port: port,
        siblingHostnames: siblingHostnames,
        extraRemoteDomains: extraDomains,
      );
    } on AppError {
      rethrow;
    } catch (err) {
      throw AppError(AppErrorCode.coreStartFailed, detail: RedactedLogger.redact(err.toString()));
    }
    final startWatch = Stopwatch()..start();
    _phase = preferReload ? TunnelPhase.switchingServer : TunnelPhase.startingCore;
    _notify();
    _logger?.info(
      '${preferReload ? 'reloading' : 'starting'} core for host=${node.hostname} '
      'port=$port pool=${siblingHostnames.length}',
    );
    if (gen != _opGen || _manualDisconnect) return;
    final probeWatch = Stopwatch()..start();
    late ProbeResult result;
    var startElapsed = 0;
    try {
      if (preferReload) {
        final network = _networkEpoch;
        result = await _engine.reload(configJson, probeConfigJson: probeConfigJson, shouldCommit: () {
          if (gen != _opGen || _manualDisconnect || _networkLost || network != _networkEpoch) return false;
          _switchCommittedToEngine = true;
          _notify();
          return gen == _opGen && !_manualDisconnect;
        });
      } else {
        await _engine.start(configJson, probeConfigJson: probeConfigJson);
        if (gen != _opGen || _manualDisconnect) return;
        _coreRunning = true;
        _phase = TunnelPhase.verifyingPath;
        _notify();
        startElapsed = startWatch.elapsedMilliseconds;
        probeWatch.reset();
        result = await _engine.probe(
          targetHost: SingboxConfigBuilder.defaultProbeTarget, timeoutMs: 7500);
      }
    } on AppError {
      if (gen == _opGen) _switchCommittedToEngine = false;
      rethrow;
    }
    probeWatch.stop();
    if (gen != _opGen || _manualDisconnect) return;
    _probe = result;
    if (result.ok) {
      _logger?.info(
        'probe passed port=$port start=${startElapsed}ms probe=${probeWatch.elapsedMilliseconds}ms '
        'establish=${result.establishMs ?? -1}ms target_tls=${result.targetTlsMs ?? -1}ms '
        'http=${result.httpMs ?? -1}ms warm_rtt=${result.warmRttMs ?? -1}ms',
      );
      return;
    }
    _logger?.warn(
      'probe failed status=${result.status.name} phase=${result.phase ?? '-'} port=$port '
      'start=${startElapsed}ms probe=${probeWatch.elapsedMilliseconds}ms '
      'establish=${result.establishMs ?? -1}ms total=${result.totalMs ?? -1}ms'
      ' dns=${result.dnsMs ?? -1}ms',
    );
    _switchCommittedToEngine = false;
    throw _probeToError(result);
  }

  AppError _statusToError(ProbeStatus status, String? detail) {
    switch (status) {
      case ProbeStatus.dnsError:
        return AppError(AppErrorCode.dnsError, detail: detail);
      case ProbeStatus.tcpError:
        return AppError(AppErrorCode.tcpError, detail: detail);
      case ProbeStatus.proxyAuthRequired:
        return AppError(AppErrorCode.proxyAuthRequired, detail: detail);
      case ProbeStatus.tlsError:
        return AppError(AppErrorCode.tlsError, detail: detail);
      case ProbeStatus.timeout:
        return AppError(AppErrorCode.probeTimeout, detail: detail);
      case ProbeStatus.trafficError:
        return AppError(AppErrorCode.trafficError, detail: detail);
      case ProbeStatus.connectFailed:
      case ProbeStatus.ok:
        return AppError(AppErrorCode.probeFailed, detail: detail);
    }
  }

  AppError _probeToError(ProbeResult result) => _statusToError(result.status, result.error);

  /// Manual re-check while connected. When [detailed] is true, runs the
  /// full per-phase timing breakdown. A single manual probe timeout or
  /// transient failure NEVER disconnects an otherwise healthy tunnel; it
  /// updates [probe] so the UI can report the check result cleanly.
  Future<ProbeResult?> probeNow({
    String targetHost = SingboxConfigBuilder.defaultProbeTarget,
    int timeoutMs = 8000,
    bool detailed = true,
  }) async {
    if (_state != TunnelState.connected || _healthCheckInFlight || _manualProbe) return null;
    _manualProbe = true;
    try {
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
    } finally { _manualProbe = false; }
  }

  /// Cancels an in-flight connect, switch, or reconnect attempt and ensures
  /// nothing reconnects afterwards.
  Future<void> cancel() async {
    if (!snapshot.canCancel) return;
    _pendingProvider = null;
    if (_coreRunning && _connectedNode != null && !_switchCommittedToEngine) {
      ++_opGen;
      _restoreAfterAbortedAutoSwitch();
      _scheduleHealthCheck();
      return;
    }
    _manualDisconnect = true;
    _cancelHealthTimers();
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _pausedByNetworkLoss = false;
    _switchCommittedToEngine = false;
    _connectedNode = null;
    _opGen++;
    _isCancelling = true;
    _phase = TunnelPhase.cancelling;
    _notify();
    await _safeStop();
    _isCancelling = false;
    _phase = TunnelPhase.idle;
    _state = TunnelState.disconnected;
    _activeHost = null;
    _activePort = null;
    _tunAddress = null;
    _probe = null;
    _error = null;
    _reconnectAttempt = 0;
    _notify();
  }

  Future<void> disconnect() async {
    _pendingProvider = null;
    if (_state == TunnelState.disconnected || _state == TunnelState.disconnecting || _isCancelling) {
      return;
    }
    _manualDisconnect = true;
    _cancelHealthTimers();
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _pausedByNetworkLoss = false;
    _switchCommittedToEngine = false;
    _connectedNode = null;
    _opGen++;
    _state = TunnelState.disconnecting;
    _phase = TunnelPhase.cancelling;
    _isCancelling = false;
    _notify();
    await _safeStop();
    _state = TunnelState.disconnected;
    _phase = TunnelPhase.idle;
    _activeHost = null;
    _activePort = null;
    _tunAddress = null;
    _probe = null;
    _error = null;
    _reconnectAttempt = 0;
    _notify();
  }

  /// Stops the tunnel and resets state to disconnected (used on sign out).
  Future<void> reset() async {
    _pendingProvider = null;
    _manualDisconnect = true;
    _cancelHealthTimers();
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _pausedByNetworkLoss = false;
    _switchCommittedToEngine = false;
    _connectedNode = null;
    _switchTimestamps.clear();
    _dcCooldowns.clear();
    _opGen++;
    await _safeStop();
    _isCancelling = false;
    _phase = TunnelPhase.idle;
    _state = TunnelState.disconnected;
    _node = null;
    _activeSiblings = const <ServerNode>[];
    _activeSession = null;
    _activeHost = null;
    _activePort = null;
    _workingPort = null;
    _tunAddress = null;
    _probe = null;
    _error = null;
    _lastSwitchReason = null;
    _lastSwitchFromDcId = null;
    _reconnectAttempt = 0;
    _notify();
  }

  Future<void> _safeStop() async {
    _intentionalStop = true;
    try {
      await _engine.stop();
    } catch (_) {
      // Stop failures must not mask the original error.
    } finally {
      _coreRunning = false;
      _intentionalStop = false;
    }
  }

  void _fail(AppError error) {
    _pendingProvider = null;
    _cancelHealthTimers();
    _autoSwitchInFlight = false;
    _activeOpIsAutoSwitch = false;
    _pausedByNetworkLoss = false;
    _switchCommittedToEngine = false;
    _connectedNode = null;
    _logger?.error('tunnel failed: ${error.code.name}');
    _isCancelling = false;
    _phase = TunnelPhase.idle;
    _state = TunnelState.error;
    _error = error;
    _activeHost = null;
    _activePort = null;
    _tunAddress = null;
    _notify();
  }

  void dispose() {
    _manualDisconnect = true;
    _opGen++;
    _cancelHealthTimers();
    unawaited(_eventSub?.cancel());
    _eventSub = null;
    onChanged = null;
  }
}
