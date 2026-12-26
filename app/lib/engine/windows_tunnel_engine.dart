import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/domain/app_error.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/logging/redacted_logger.dart';

/// Windows engine: drives `singbox-core.exe` over stdin/stdout.
///
/// The GUI stays unelevated. When `NexVPNService` is installed, `singbox-core.exe`
/// connects over the ACL-protected Named Pipe with zero UAC prompts. In
/// portable/dev runs without the service, `singbox-core.exe` transparently falls
/// back to its on-demand UAC Named Pipe relay.
///
/// Endpoint selection and auth verification now happen via lightweight direct
/// HTTPS CONNECT batch probes (`--probe-batch`) before calling [start], so we
/// no longer waste 3–10 seconds spawning a redundant full sing-box precheck
/// subprocess or tearing down/restarting WinTUN.
class WindowsTunnelEngine implements TunnelEngine {
  WindowsTunnelEngine({RedactedLogger? logger}) : _logger = logger;

  static final RegExp _safeProbeHost = RegExp(r'^[A-Za-z0-9._:\-\[\]]+$');
  static final RegExp _ansiEscape = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

  final RedactedLogger? _logger;
  final StreamController<EngineEvent> _events = StreamController<EngineEvent>.broadcast();

  int _lifecycle = 0;
  Process? _process;

  void sampleTraffic() {
    if (_startedOk && !_stopping) {
      try {
        _process?.stdin.writeln('traffic');
      } on StateError {
        // Process already closed.
      }
    }
  }
  Completer<void>? _startCompleter;
  Completer<ProbeResult>? _reloadCompleter;
  Completer<ProbeResult>? _probeCompleter;
  bool _startedOk = false;
  bool _stopping = false;

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<bool> isAvailable() async => (await resolveCorePath()) != null;

  static String _sanitizeLine(String raw) =>
      RedactedLogger.redact(raw.replaceAll(_ansiEscape, '')).trim();

  static Future<String?> resolveCorePath() async {
    final candidates = <String>[];
    final env = Platform.environment['NEXVPN_CORE_PATH'];
    if (env != null && env.isNotEmpty) candidates.add(env);
    final sep = Platform.pathSeparator;
    final exeDir = File(Platform.resolvedExecutable).parent;
    candidates.add('${exeDir.path}${sep}singbox-core.exe');
    for (final start in <Directory>[Directory.current, exeDir, exeDir.parent, exeDir.parent.parent]) {
      candidates.add('${start.path}${sep}core${sep}bin${sep}singbox-core.exe');
    }
    for (final candidate in candidates) {
      final file = File(candidate);
      if (await file.exists()) return file.absolute.path;
    }
    return null;
  }

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    final intent = _lifecycle + 1;
    await stop();
    final corePath = await resolveCorePath();
    if (intent != _lifecycle) throw const AppError(AppErrorCode.coreStartFailed);
    if (corePath == null) {
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'singbox-core.exe not found');
    }

    _startedOk = false;
    _stopping = false;
    final Process process;
    try {
      process = await Process.start(corePath, const <String>[], runInShell: false);
    } catch (err) {
      throw AppError(AppErrorCode.coreUnavailable, detail: _sanitizeLine(err.toString()));
    }
    if (intent != _lifecycle) {
      process.kill();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'start cancelled');
    }
    _process = process;
    final started = _startCompleter = Completer<void>();
    started.future.ignore(); // Stop may complete it before stdin.flush returns.
    _logger?.info('core started pid=${process.pid}');

    process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (line) {
        if (_process != process) return;
        final safe = _sanitizeLine(line);
        if (safe.isNotEmpty) _logger?.warn('core: $safe');
      },
      onError: (_) {},
    );
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (line) => _onLine(process, line),
      onDone: () => _onProcessDone(process),
      onError: (Object err) {
        if (_process == process) _logger?.error('core stdout error');
      },
    );

    try {
      process.stdin.writeln(configJson);
      await process.stdin.flush();
    } catch (_) {
      if (intent == _lifecycle) await stop();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'cannot write config to core');
    }

    try {
      // Generous timeout handles first-time portable UAC prompt approval while
      // service-backed connections normally complete in ~2-3 seconds.
      await started.future.timeout(const Duration(seconds: 45));
      if (_process != process || intent != _lifecycle) throw const AppError(AppErrorCode.coreExited);
      _startedOk = true;
    } on TimeoutException {
      if (intent == _lifecycle) await stop();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'core start timed out');
    } on AppError {
      if (intent == _lifecycle) await stop();
      rethrow;
    }
  }

  @override
  Future<ProbeResult> reload(String configJson, {required bool Function() shouldCommit, String? probeConfigJson}) async {
    final process = _process;
    if (process == null || !_startedOk || _stopping) {
      throw const AppError(AppErrorCode.coreExited);
    }
    if (_reloadCompleter != null) return ProbeResult.failure(ProbeStatus.connectFailed, 'reload busy');
    final staged = await _reloadCommand(process, 'stage_reload $configJson');
    if (!staged.ok) return staged;
    final id = staged.reloadId;
    if (id == null || !RegExp(r'^[0-9]+$').hasMatch(id)) throw const AppError(AppErrorCode.coreUnavailable);
    if (_process != process || _stopping) throw const AppError(AppErrorCode.coreExited);
    final command = shouldCommit() ? 'commit_reload' : 'abort_reload';
    return _reloadCommand(process, '$command $id');
  }

  Future<ProbeResult> _reloadCommand(Process process, String command) async {
    if (_process != process || _stopping) {
      throw const AppError(AppErrorCode.coreExited);
    }
    final completer = Completer<ProbeResult>();
    _reloadCompleter = completer;
    try {
      completer.future.ignore();
      process.stdin.writeln(command);
      await process.stdin.flush();
      return await completer.future.timeout(const Duration(seconds: 30));
    } on AppError {
      rethrow;
    } catch (_) {
      // An unknown commit outcome must not be presented as the old server.
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'reload outcome unknown');
    } finally {
      if (_reloadCompleter == completer) _reloadCompleter = null;
    }
  }

  void _onLine(Process process, String line) {
    if (_process != process) return;
    if (line.trim().isEmpty) return;
    Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return;
      map = Map<String, dynamic>.from(decoded);
    } catch (_) {
      final safe = _sanitizeLine(line);
      if (safe.isNotEmpty) _logger?.warn('core: $safe');
      return;
    }
    final kind = (map['event'] ?? '').toString();
    if (kind == 'traffic') {
      if (!_events.isClosed) {
        _events.add(EngineEvent(kind: kind, down: map['down'] as int? ?? 0, up: map['up'] as int? ?? 0));
      }
      return;
    }
    switch (kind) {
      case 'status':
        final state = (map['state'] ?? '').toString();
        final tunAddr = map['tun_address']?.toString();
        final replaced = map['replaced'] == true;
        if (state == 'tun_selected' && tunAddr != null && tunAddr.isNotEmpty) {
          _logger?.info('tun selected=$tunAddr replaced=$replaced');
        } else {
          _logger?.info('core state=$state${tunAddr != null && tunAddr.isNotEmpty ? ' tun=$tunAddr' : ''}');
        }
        if (state == 'running' && _startCompleter != null && !_startCompleter!.isCompleted) {
          _startCompleter!.complete();
        }
        if (!_events.isClosed) {
          _events.add(EngineEvent(
            kind: 'status',
            state: state,
            tunAddress: tunAddr,
            replaced: replaced,
            message: map['message']?.toString(),
          ));
        }
        break;
      case 'reload_ok':
        final tunAddr = map['tun_address']?.toString();
        final replaced = map['replaced'] == true;
        final reloadComp = _reloadCompleter;
        if (reloadComp != null && !reloadComp.isCompleted) {
          final raw = map['probe'];
          if (raw is Map) {
            reloadComp.complete(ProbeResult.fromJson(Map<String, dynamic>.from(raw)));
          } else {
            reloadComp.completeError(const AppError(AppErrorCode.coreUnavailable));
          }
        }
        if (!_events.isClosed && tunAddr != null && tunAddr.isNotEmpty) {
          _events.add(EngineEvent(
            kind: 'status',
            state: 'tun_selected',
            tunAddress: tunAddr,
            replaced: replaced,
          ));
        }
        break;
      case 'reload_error':
        final appError = _mapCoreError((map['code'] ?? '').toString(), (map['message'] ?? '').toString());
        _logger?.error('core reload error ${appError.code.name}');
        final reloadComp = _reloadCompleter;
        if (reloadComp != null && !reloadComp.isCompleted) {
          reloadComp.completeError(appError);
        }
        break;
      case 'probe':
        final raw = map['probe'];
        if (raw is Map) {
          final result = ProbeResult.fromJson(Map<String, dynamic>.from(raw));
          final completer = _probeCompleter;
          if (completer != null && !completer.isCompleted) {
            completer.complete(result);
          }
        }
        break;
      case 'error':
        final appError = _mapCoreError((map['code'] ?? '').toString(), (map['message'] ?? '').toString());
        _logger?.error('core error ${appError.code.name}');
        final completer = _startCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.completeError(appError);
        }
        if (!_events.isClosed) {
          _events.add(EngineEvent(kind: 'error', error: appError, message: appError.detail));
        }
        break;
      default:
        break;
    }
  }

  AppError _mapCoreError(String code, String message) {
    final safe = _sanitizeLine(message);
    switch (code) {
      case 'admin_required':
        return AppError(AppErrorCode.adminRequired, detail: safe);
      case 'elevation_cancelled':
        return AppError(AppErrorCode.elevationCancelled, detail: safe);
      case 'wintun_missing':
        return AppError(AppErrorCode.wintunMissing, detail: safe);
      case 'tun_collision':
        return AppError(AppErrorCode.tunCollision, detail: safe);
      case 'config_invalid':
      case 'config_missing':
      case 'core_start_failed':
        return AppError(AppErrorCode.coreStartFailed, detail: safe);
      default:
        return AppError(AppErrorCode.coreStartFailed, detail: safe.isEmpty ? code : safe);
    }
  }

  void _onProcessDone(Process process) {
    // Ignore late callbacks from an earlier terminated core process.
    if (_process != process) return;
    final wasStopping = _stopping;
    _process = null;
    _startedOk = false;
    _logger?.info(wasStopping ? 'core exited cleanly' : 'core exited unexpectedly');

    final start = _startCompleter;
    _startCompleter = null;
    if (start != null && !start.isCompleted) {
      start.completeError(const AppError(AppErrorCode.coreStartFailed, detail: 'core exited during start'));
    }
    final reload = _reloadCompleter;
    _reloadCompleter = null;
    if (reload != null && !reload.isCompleted) {
      reload.completeError(const AppError(AppErrorCode.coreExited, detail: 'core exited during reload'));
    }
    final probe = _probeCompleter;
    _probeCompleter = null;
    if (probe != null && !probe.isCompleted) {
      probe.complete(ProbeResult.failure(ProbeStatus.connectFailed, 'core exited'));
    }
    if (!wasStopping && !_events.isClosed) {
      _events.add(const EngineEvent(kind: 'status', state: 'stopped', message: 'unexpected_exit'));
    }
  }

  @override
  Future<ProbeResult> probe({
    String targetHost = 'cp.cloudflare.com',
    int timeoutMs = 6000,
    bool detailed = false,
  }) async {
    final process = _process;
    if (process == null || !_startedOk || _stopping) {
      return ProbeResult.failure(ProbeStatus.connectFailed, 'core is not running');
    }
    final cleanTarget = targetHost.trim();
    if (cleanTarget.isEmpty || !_safeProbeHost.hasMatch(cleanTarget)) {
      return ProbeResult.failure(ProbeStatus.connectFailed, 'invalid probe target');
    }
    final safeTimeout = timeoutMs.clamp(500, 60000);
    final completer = Completer<ProbeResult>();
    _probeCompleter = completer;
    final cmd = detailed ? 'probe_diag' : 'probe';
    try {
      process.stdin.writeln('$cmd $cleanTarget $safeTimeout');
      await process.stdin.flush();
    } catch (_) {
      if (_probeCompleter == completer) _probeCompleter = null;
      return ProbeResult.failure(ProbeStatus.connectFailed, 'cannot send probe command');
    }
    try {
      return await completer.future.timeout(Duration(milliseconds: safeTimeout + 3000));
    } on TimeoutException {
      return ProbeResult.failure(ProbeStatus.timeout, 'probe command timed out');
    } finally {
      if (_probeCompleter == completer) _probeCompleter = null;
    }
  }

  @override
  Future<void> stop() async {
    ++_lifecycle;
    final process = _process;
    _stopping = true;
    _startedOk = false;
    final start = _startCompleter;
    _startCompleter = null;
    final reload = _reloadCompleter;
    _reloadCompleter = null;
    final probe = _probeCompleter;
    _probeCompleter = null;
    if (start != null && !start.isCompleted) {
      start.completeError(const AppError(AppErrorCode.coreStartFailed, detail: 'start cancelled'));
    }
    if (reload != null && !reload.isCompleted) {
      reload.completeError(const AppError(AppErrorCode.coreStartFailed, detail: 'reload cancelled'));
    }
    if (probe != null && !probe.isCompleted) {
      probe.complete(ProbeResult.failure(ProbeStatus.connectFailed, 'tunnel stopped'));
    }
    if (process == null) {
      _stopping = false;
      return;
    }
    try {
      process.stdin.writeln('stop');
      await process.stdin.flush();
      await process.stdin.close();
    } catch (_) {
      // stdin may already be closed.
    }
    try {
      await process.exitCode.timeout(const Duration(seconds: 6));
    } on TimeoutException {
      process.kill();
      _logger?.warn('core did not exit in time; killed');
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {}
    } finally {
      if (_process == process) _process = null;
      _stopping = false;
    }
    _logger?.info('core stopped');
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
  }
}
