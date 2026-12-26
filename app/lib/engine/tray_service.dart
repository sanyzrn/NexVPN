import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../core/domain/connection_state.dart';
import '../state/auth_controller.dart';
import '../state/tunnel_provider.dart';
import 'tunnel_controller.dart';

/// Windows System Tray controller + close-to-tray lifecycle handler.
///
/// Clicking the window Close button hides the UI to the System Tray without
/// disconnecting the VPN. Explicit Exit disconnects cleanly, destroys the tray
/// icon, and terminates the process.
class WindowsTrayHost extends ConsumerStatefulWidget {
  const WindowsTrayHost({
    super.key,
    required this.onOpenAccount,
    required this.child,
  });

  final VoidCallback onOpenAccount;
  final Widget child;

  @override
  ConsumerState<WindowsTrayHost> createState() => _WindowsTrayHostState();
}

class _WindowsTrayHostState extends ConsumerState<WindowsTrayHost>
    with TrayListener, WindowListener {
  bool get _enabled => !kIsWeb && Platform.isWindows;
  bool _exiting = false;
  bool _initialized = false;
  String? _lastIconPath;
  String? _lastTooltip;
  (TunnelState, bool)? _lastMenuState;

  static const _kOpen = 'open';
  static const _kToggle = 'toggle';
  static const _kExit = 'exit';

  @override
  void initState() {
    super.initState();
    if (_enabled) {
      trayManager.addListener(this);
      windowManager.addListener(this);
      unawaited(_initTray());
    }
  }

  Future<void> _initTray() async {
    try {
      await windowManager.setPreventClose(true);
      _initialized = true;
      await _syncTray(ref.read(tunnelProvider));
    } catch (_) {
      // Ignore in test/headless environments without native tray plugin.
    }
  }

  String _iconForState(TunnelState state) => switch (state) {
        TunnelState.connected => 'assets/icons/tray_connected.ico',
        TunnelState.connecting ||
        TunnelState.switching ||
        TunnelState.reconnecting ||
        TunnelState.disconnecting =>
          'assets/icons/tray_connecting.ico',
        TunnelState.error => 'assets/icons/tray_error.ico',
        TunnelState.disconnected => 'assets/icons/tray_disconnected.ico',
      };

  String _tooltipFor(TunnelSnapshot snap) {
    final city = snap.node?.city;
    final rtt = snap.rttMs;
    return switch (snap.state) {
      TunnelState.connected => city != null && city.isNotEmpty
          ? 'NexVPN — Connected ($city${rtt != null ? ' · $rtt ms' : ''})'
          : 'NexVPN — Connected',
      TunnelState.connecting => 'NexVPN — Connecting...',
      TunnelState.switching => 'NexVPN — Switching...',
      TunnelState.reconnecting => 'NexVPN — Reconnecting...',
      TunnelState.disconnecting => 'NexVPN — Disconnecting...',
      TunnelState.error => 'NexVPN — Connection failed',
      TunnelState.disconnected => 'NexVPN — Not connected',
    };
  }

  Future<void> _syncTray(TunnelSnapshot snap) async {
    if (!_enabled || !_initialized || _exiting) return;
    try {
      final iconPath = _iconForState(snap.state);
      if (iconPath != _lastIconPath) {
        _lastIconPath = iconPath;
        await trayManager.setIcon(iconPath);
      }
      final tip = _tooltipFor(snap);
      if (tip != _lastTooltip) {
        _lastTooltip = tip;
        await trayManager.setToolTip(tip);
      }
      if ((snap.state, snap.requiresDisconnect) != _lastMenuState) {
        _lastMenuState = (snap.state, snap.requiresDisconnect);
        final isConnected = snap.state == TunnelState.connected || snap.requiresDisconnect;
        await trayManager.setContextMenu(Menu(items: <MenuItem>[
          MenuItem(key: _kOpen, label: 'Open NexVPN'),
          MenuItem(
            key: _kToggle,
            label: isConnected
                ? 'Disconnect'
                : (snap.canCancel ? 'Cancel' : 'Connect'),
            disabled: snap.state == TunnelState.disconnecting || snap.isCancelling,
          ),
          MenuItem.separator(),
          MenuItem(key: _kExit, label: 'Exit'),
        ]));
      }
    } catch (_) {}
  }

  Future<void> _showWindow() async {
    try {
      await windowManager.show();
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.focus();
    } catch (_) {}
  }

  Future<void> _toggleConnection() async {
    final snap = ref.read(tunnelProvider);
    final notifier = ref.read(tunnelProvider.notifier);
    if (snap.state == TunnelState.connected || snap.requiresDisconnect) {
      await notifier.disconnect();
      return;
    }
    if (snap.canCancel) {
      await notifier.cancel();
      return;
    }
    if (snap.isBusy) return;
    if (ref.read(authProvider).session == null && ref.read(otherAuthProvider).session == null) {
      await _showWindow();
      widget.onOpenAccount();
      return;
    }
    final node = snap.node;
    if (node != null && ref.read(authProvider).session?.isActive == true) {
      final servers = ref.read(serversStateProvider).nodes;
      final siblings = servers.where((s) => s.dcId == node.dcId).toList(growable: false);
      await notifier.connect(node, siblings: siblings);
    } else {
      await notifier.connectAutopilot();
    }
  }

  Future<void> _exitApp() async {
    if (_exiting) return;
    _exiting = true;
    try {
      await ref.read(tunnelProvider.notifier).disconnect();
    } catch (_) {}
    try {
      await trayManager.destroy();
    } catch (_) {}
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {}
    exit(0);
  }

  @override
  void onWindowClose() {
    if (_exiting) return;
    // Hide to tray instead of terminating so the active VPN stays up.
    unawaited(windowManager.hide());
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(_showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(trayManager.popUpContextMenu());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case _kOpen:
        unawaited(_showWindow());
        break;
      case _kToggle:
        unawaited(_toggleConnection());
        break;
      case _kExit:
        unawaited(_exitApp());
        break;
    }
  }

  @override
  void dispose() {
    if (_enabled) {
      trayManager.removeListener(this);
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_enabled) {
      ref.listen<TunnelSnapshot>(tunnelProvider, (_, next) {
        unawaited(_syncTray(next));
      });
    }
    return widget.child;
  }
}
