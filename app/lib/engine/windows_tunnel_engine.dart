import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/domain/app_error.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/logging/redacted_logger.dart';

/// Windows engine: drives `singbox-core.exe` over stdin/stdout.
///
/// The GUI stays unelevated. When [probeConfigJson] is provided, an unelevated
/// `--precheck` validates reachability and proxy auth before triggering the
/// UAC prompt so bad credentials never prompt for admin or touch routes.
/// The elevated core receives config JSON strictly in memory over an
/// ACL-protected Named Pipe relay.
class WindowsTunnelEngine implements TunnelEngine {
  WindowsTunnelEngine({RedactedLogger? logger}) : _logger = logger;

  static final RegExp _safeProbeHost = RegExp(r'^[A-Za-z0-9._:\-\[\]]+$');
  static final RegExp _ansiEscape = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

  final RedactedLogger? _logger;
  final StreamController<EngineEvent> _events = StreamController<EngineEvent>.broadcast();

  Process? _process;
  Completer<void>? _startCompleter;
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

  Future<void> _runPrecheck(String corePath, String probeConfigJson) async {
    _logger?.info('running unelevated precheck');
    final Process proc;
    try {
      proc = await Process.start(corePath, const <String>['--precheck'], runInShell: false);
    } catch (err) {
      throw AppError(AppErrorCode.coreUnavailable, detail: _sanitizeLine(err.toString()));
    }
    ProbeResult? probeResult;
    AppError? coreError;

    final stderrDone = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final safe = _sanitizeLine(line);
          if (safe.isNotEmpty) _logger?.warn('precheck: $safe');
        }, onError: (_) {})
        .asFuture<void>()
        .catchError((_) {});

    final stdoutDone = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isEmpty) return;
          try {
            final decoded = jsonDecode(line);
            if (decoded is! Map) return;
            final map = Map<String, dynamic>.from(decoded);
            if (map['event'] == 'probe' && map['probe'] is Map) {
              probeResult = ProbeResult.fromJson(Map<String, dynamic>.from(map['probe'] as Map));
            } else if (map['event'] == 'error') {
              coreError = _mapCoreError(
                (map['code'] ?? '').toString(),
                (map['message'] ?? '').toString(),
              );
            }
          } catch (_) {
            final safe = _sanitizeLine(line);
            if (safe.isNotEmpty) _logger?.warn('precheck: $safe');
          }
        }, onError: (_) {})
        .asFuture<void>()
        .catchError((_) {});

    try {
      proc.stdin.writeln(probeConfigJson);
      await proc.stdin.flush();
      await proc.stdin.close();
    } catch (_) {
      proc.kill();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'precheck stdin failed');
    }

    try {
      await proc.exitCode.timeout(const Duration(seconds: 20));
      await Future.wait(<Future<void>>[stdoutDone, stderrDone]).timeout(const Duration(seconds: 2));
    } on TimeoutException {
      proc.kill();
      throw const AppError(AppErrorCode.probeTimeout, detail: 'precheck timed out');
    }

    if (probeResult != null) {
      final res = probeResult!;
      if (res.ok) {
        _logger?.info('precheck passed rtt=${res.rttMs}ms total=${res.totalMs}ms');
        return;
      }
      switch (res.status) {
        case ProbeStatus.proxyAuthRequired:
          throw AppError(AppErrorCode.proxyAuthRequired, detail: res.error);
        case ProbeStatus.tlsError:
          throw AppError(AppErrorCode.tlsError, detail: res.error);
        case ProbeStatus.timeout:
          throw AppError(AppErrorCode.probeTimeout, detail: res.error);
        case ProbeStatus.connectFailed:
        case ProbeStatus.ok:
          throw AppError(AppErrorCode.probeFailed, detail: res.error);
      }
    }
    if (coreError != null) throw coreError!;
    throw const AppError(AppErrorCode.probeFailed, detail: 'precheck failed without result');
  }

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    await stop();
    final corePath = await resolveCorePath();
    if (corePath == null) {
      throw const AppError(AppErrorCode.coreUnavailable, detail: 'singbox-core.exe not found');
    }
    if (probeConfigJson != null && probeConfigJson.isNotEmpty) {
      await _runPrecheck(corePath, probeConfigJson);
    }

    _startedOk = false;
    _stopping = false;
    final Process process;
    try {
      process = await Process.start(corePath, const <String>[], runInShell: false);
    } catch (err) {
      throw AppError(AppErrorCode.coreUnavailable, detail: _sanitizeLine(err.toString()));
    }
    _process = process;
    _startCompleter = Completer<void>();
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
      await stop();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'cannot write config to core');
    }

    try {
      // Allow enough time for the user to approve the Windows UAC prompt.
      await _startCompleter!.future.timeout(const Duration(seconds: 60));
      _startedOk = true;
    } on TimeoutException {
      await stop();
      throw const AppError(AppErrorCode.coreStartFailed, detail: 'core start timed out');
    } on AppError {
      await stop();
      rethrow;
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
    int timeoutMs = 8000,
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
      return await completer.future.timeout(Duration(milliseconds: safeTimeout + 4000));
    } on TimeoutException {
      return ProbeResult.failure(ProbeStatus.timeout, 'probe command timed out');
    } finally {
      if (_probeCompleter == completer) _probeCompleter = null;
    }
  }

  @override
  Future<void> stop() async {
    final process = _process;
    _stopping = true;
    _startedOk = false;
    final start = _startCompleter;
    _startCompleter = null;
    final probe = _probeCompleter;
    _probeCompleter = null;
    if (start != null && !start.isCompleted) {
      start.completeError(const AppError(AppErrorCode.coreStartFailed, detail: 'start cancelled'));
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
