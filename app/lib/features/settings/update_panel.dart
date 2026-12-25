import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/domain/connection_state.dart';
import '../../core/update/update_service.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

final updateServiceProvider = Provider<UpdateService>((ref) => UpdateService());

enum _UpdateStage {
  idle,
  checking,
  available,
  downloading,
  ready,
  installing,
  current,
  failed,
}

/// Only explicit button presses do network or installer work. A downloaded file
/// remains inert until the user approves the install dialog.
class UpdatePanel extends ConsumerStatefulWidget {
  const UpdatePanel({super.key});

  @override
  ConsumerState<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends ConsumerState<UpdatePanel> {
  static const _installer = MethodChannel('com.nexvpn/update');
  _UpdateStage _stage = _UpdateStage.idle;
  VerifiedUpdate? _update;
  DownloadedUpdate? _download;
  UpdateCancellation? _cancel;
  UpdateFailure? _failure;
  double _progress = 0;
  bool _permissionRequired = false;
  bool _installerOpened = false;

  UpdatePlatform? get _platform => Platform.isWindows
      ? UpdatePlatform.windows
      : Platform.isAndroid
      ? UpdatePlatform.android
      : null;

  bool get _canInstall =>
      ref.read(tunnelProvider).state == TunnelState.disconnected;

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  void _failed(Object error, {_UpdateStage stage = _UpdateStage.failed}) {
    if (!mounted) return;
    setState(() {
      _failure = error is UpdateException
          ? error.failure
          : UpdateFailure.network;
      _stage = stage;
    });
  }

  Future<void> _check() async {
    final platform = _platform;
    if (platform == null ||
        _stage == _UpdateStage.checking ||
        _stage == _UpdateStage.downloading ||
        _stage == _UpdateStage.installing) {
      return;
    }
    final service = ref.read(updateServiceProvider);
    final oldDownload = _download;
    final alreadyOpened = _installerOpened;
    final cancellation = UpdateCancellation();
    setState(() {
      _stage = _UpdateStage.checking;
      _cancel = cancellation;
      _failure = null;
      _update = null;
      _download = null;
      _permissionRequired = false;
      _installerOpened = false;
    });
    try {
      // Do not remove a file while an external installer is consuming it.
      if (oldDownload != null && !alreadyOpened) {
        await service.discard(oldDownload);
      }
      final info = await PackageInfo.fromPlatform();
      final update = await service.check(
        installedVersion: info.version,
        installedBuild: info.buildNumber,
        platform: platform,
        cancellation: cancellation,
      );
      if (!mounted) return;
      setState(() {
        _update = update;
        _stage = update == null ? _UpdateStage.current : _UpdateStage.available;
      });
    } catch (error) {
      _failed(error);
    } finally {
      if (identical(_cancel, cancellation)) _cancel = null;
    }
  }

  Future<void> _downloadUpdate() async {
    final update = _update;
    if (update == null ||
        _stage == _UpdateStage.downloading ||
        _stage == _UpdateStage.installing) {
      return;
    }
    final service = ref.read(updateServiceProvider);
    final cancellation = UpdateCancellation();
    setState(() {
      _stage = _UpdateStage.downloading;
      _cancel = cancellation;
      _failure = null;
      _progress = 0;
    });
    try {
      final support = await getApplicationSupportDirectory();
      final file = await service.download(
        update,
        supportDirectory: support,
        cancellation: cancellation,
        onProgress: (progress) {
          if (!mounted || (progress - _progress < .01 && progress != 1)) return;
          setState(() => _progress = progress);
        },
      );
      if (!mounted) {
        await service.discard(file);
        return;
      }
      setState(() {
        _download = file;
        _stage = _UpdateStage.ready;
      });
    } catch (error) {
      _failed(error, stage: _UpdateStage.available);
    } finally {
      if (identical(_cancel, cancellation)) _cancel = null;
    }
  }

  Future<void> _installUpdate() async {
    final downloaded = _download;
    if (downloaded == null || _stage != _UpdateStage.ready) return;
    if (!_canInstall) {
      _failed(
        const UpdateException(UpdateFailure.tunnelActive),
        stage: _UpdateStage.ready,
      );
      return;
    }
    final l = AppLocalizations.of(context);
    // Lock the action while confirmation is open so keyboard and pointer
    // activation cannot create overlapping installer requests.
    setState(() {
      _stage = _UpdateStage.installing;
      _failure = null;
      _permissionRequired = false;
    });
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.updateInstallTitle(downloaded.update.version.toString())),
        content: Text(l.updateInstallConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.updateCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.updateInstall),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      setState(() => _stage = _UpdateStage.ready);
      return;
    }
    try {
      final service = ref.read(updateServiceProvider);
      await service.verifyForInstall(downloaded);
      if (!mounted) return;
      // Re-evaluate after the dialog and file I/O. Never disconnect on behalf
      // of the user or launch an installer during an active or uncertain tunnel.
      if (!_canInstall) throw const UpdateException(UpdateFailure.tunnelActive);
      final result = await _installer.invokeMethod<String>('install', {
        'path': downloaded.file.path,
        'sha256': downloaded.update.asset.sha256,
        'version': downloaded.update.version.toString(),
        'build': downloaded.update.build,
      });
      if (!mounted) return;
      if (result != 'launched' &&
          result != 'permissionRequired' &&
          result != 'cancelled') {
        throw const UpdateException(UpdateFailure.installFailed);
      }
      setState(() {
        _stage = _UpdateStage.ready;
        _permissionRequired = result == 'permissionRequired';
        _installerOpened = _installerOpened || result == 'launched';
      });
    } catch (error) {
      // If the verified file was altered, discard the handle and require a new download.
      if (error is UpdateException &&
          error.failure == UpdateFailure.invalidDownload) {
        if (!mounted) return;
        setState(() => _download = null);
        await ref.read(updateServiceProvider).discard(downloaded);
        _failed(error, stage: _UpdateStage.available);
      } else {
        _failed(
          error is UpdateException
              ? error
              : const UpdateException(UpdateFailure.installFailed),
          stage: _UpdateStage.ready,
        );
      }
    }
  }

  String _failureText(AppLocalizations l, UpdateFailure failure) =>
      switch (failure) {
        UpdateFailure.unavailable => l.updateUnavailable,
        UpdateFailure.network => l.updateNetworkFailed,
        UpdateFailure.invalidRelease ||
        UpdateFailure.invalidSignature => l.updateVerificationFailed,
        UpdateFailure.invalidDownload => l.updateDownloadFailed,
        UpdateFailure.cancelled => l.updateCancelled,
        UpdateFailure.installFailed => l.updateInstallFailed,
        UpdateFailure.tunnelActive => l.updateDisconnectFirst,
      };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final service = ref.watch(updateServiceProvider);
    final tunnel = ref.watch(
      tunnelProvider.select((snapshot) => snapshot.state),
    );
    if (_platform == null) return const SizedBox.shrink();
    final canInstall = tunnel == TunnelState.disconnected;
    final checking = _stage == _UpdateStage.checking;
    final downloading = _stage == _UpdateStage.downloading;
    final installing = _stage == _UpdateStage.installing;
    final update = _update;
    final isBusy = checking || downloading || installing;
    final isCurrent = _stage == _UpdateStage.current;
    final failure = _failure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(color: c.border, height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                l.updateTitle,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ),
            if (isCurrent)
              StatusBadge(
                text: l.updateCurrent,
                foreground: c.success,
                background: c.successDim,
              ),
          ],
        ),
        if (!service.isConfigured) ...[
          const SizedBox(height: 4),
          Text(
            l.updateUnavailable,
            style: TextStyle(fontSize: 11, color: c.textMuted),
          ),
        ] else ...[
          const SizedBox(height: 6),
          if (update != null) ...[
            Text(
              l.updateAvailable(update.version.toString()),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c.accent,
              ),
            ),
            Text(
              l.updateSize(
                (update.asset.size / (1024 * 1024)).toStringAsFixed(1),
              ),
              style: TextStyle(fontSize: 10.5, color: c.textMuted),
            ),
            if (update.notes.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                l.updateChanges,
                style: TextStyle(
                  fontSize: 11,
                  color: c.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 144),
                child: SingleChildScrollView(
                  child: SelectableText(
                    update.notes.trim(),
                    style: TextStyle(
                      fontSize: 11,
                      color: c.textSecondary,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
          ],
          if (failure != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _failureText(l, failure),
                style: TextStyle(
                  fontSize: 11,
                  color: failure == UpdateFailure.cancelled
                      ? c.textMuted
                      : c.danger,
                ),
              ),
            ),
          if (_permissionRequired)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                l.updateInstallPermission,
                style: TextStyle(fontSize: 11, color: c.warn),
              ),
            ),
          if (_installerOpened)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                l.updateInstallerOpened,
                style: TextStyle(fontSize: 11, color: c.textSecondary),
              ),
            ),
          if (downloading || checking || installing) ...[
            LinearProgressIndicator(value: downloading ? _progress : null),
            const SizedBox(height: 5),
            Text(
              downloading
                  ? l.updateProgress((_progress * 100).round())
                  : (checking ? l.updateChecking : l.updatePreparing),
              style: TextStyle(fontSize: 10.5, color: c.textMuted),
            ),
            const SizedBox(height: 6),
          ],
          if (_stage == _UpdateStage.available)
            PrimaryButton(
              label: l.updateDownload,
              icon: Icons.download_outlined,
              onPressed: _downloadUpdate,
            )
          else if (_stage == _UpdateStage.ready) ...[
            if (!canInstall)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  l.updateDisconnectFirst,
                  style: TextStyle(fontSize: 11, color: c.warn),
                ),
              ),
            PrimaryButton(
              label: l.updateInstall,
              icon: Icons.system_update_alt,
              onPressed: canInstall ? _installUpdate : null,
            ),
          ] else if (checking || downloading)
            SecondaryButton(
              label: l.updateCancel,
              onPressed: () => _cancel?.cancel(),
            ),
          if (!isBusy && _stage != _UpdateStage.idle && !_installerOpened)
            const SizedBox(height: 5),
          if (!isBusy && !_installerOpened)
            SecondaryButton(
              label: l.updateCheck,
              icon: Icons.refresh,
              onPressed: _check,
            ),
        ],
      ],
    );
  }
}
