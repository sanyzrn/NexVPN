import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/connection_state.dart';
import '../../engine/tray_service.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/settings_controller.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/gooey_nav_bar.dart';
import '../../widgets/ui.dart';
import '../../widgets/window_chrome.dart';
import '../auth/account_panel.dart';
import '../home/connect_view.dart';
import '../servers/servers_view.dart';
import '../settings/settings_view.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> with WidgetsBindingObserver {
  int _tab = 0;


  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(tunnelProvider.notifier).controller.onResume();
      unawaited(ref.read(authProvider.notifier).refreshIfStale());
      unawaited(ref.read(serversStateProvider.notifier).refreshIfStale());
      unawaited(ref.read(otherAuthProvider.notifier).refreshIfStale());
      unawaited(ref.read(otherServersProvider.notifier).refreshIfStale());
    }
  }

  void _openAccount() {
    setState(() {
      _tab = 2;

    });
  }

  String _stateLabel(AppLocalizations l, TunnelState state) {
    switch (state) {
      case TunnelState.connected:
        return l.stateConnected;
      case TunnelState.connecting:
        return l.stateConnecting;
      case TunnelState.switching:
        return l.stateSwitching;
      case TunnelState.reconnecting:
        return l.stateReconnecting;
      case TunnelState.disconnecting:
        return l.stateDisconnecting;
      case TunnelState.error:
        return l.stateError;
      case TunnelState.disconnected:
        return l.stateNotConnected;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final tunnel = ref.watch(tunnelProvider);
    final state = tunnel.state;
    final auraColor = stateColor(context, state);
    final auraAlpha = switch (state) {
      TunnelState.connected => 0.16,
      TunnelState.connecting ||
      TunnelState.switching ||
      TunnelState.reconnecting ||
      TunnelState.disconnecting =>
        0.16,
      TunnelState.error => 0.11,
      TunnelState.disconnected => 0.0,
    };

    return WindowsTrayHost(
      onOpenAccount: _openAccount,
      child: Scaffold(
      backgroundColor: c.shellBg,
      body: SafeArea(
        child: Stack(
          children: [
            // Lightweight radial gradient ambient glow (zero GPU blur pass).
            Positioned(
              top: -70,
              left: 0,
              right: 0,
              height: 220,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOutCubic,
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, -0.35),
                      radius: 0.78,
                      colors: [
                        auraColor.withValues(alpha: auraAlpha),
                        auraColor.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Column(
              children: [
                WindowChromeBar(
                  state: state,
                  trailingPill: _StatusChip(
                    key: const Key('headerStatusPill'),
                    state: state,
                    label: tunnel.isCancelling ? l.stateCancelling : _stateLabel(l, state),
                    onTap: () => setState(() => _tab = 0),
                  ),
                  onThemeTap: () => ref
                      .read(settingsProvider.notifier)
                      .toggleTheme(MediaQuery.platformBrightnessOf(context)),
                ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: IndexedStack(
                        index: _tab,
                        children: [
                          ConnectView(
                            onOpenServers: () => setState(() => _tab = 1),
                            onOpenAccount: _openAccount,
                          ),
                          ServersView(
                            onConnected: () => setState(() => _tab = 0),
                            onOpenAccount: _openAccount,
                          ),
                          ListView(
                            padding: const EdgeInsets.all(14),
                            children: const [AppCard(child: AccountPanel())],
                          ),
                          const SettingsView(),
                        ],
                      ),
                    ),
                  ),
                ),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: GooeyNavBar(
                      selectedIndex: _tab,
                      onChanged: (value) => setState(() => _tab = value),
                      items: [
                        GooeyNavItem(
                          icon: Icons.shield_outlined,
                          activeIcon: Icons.shield,
                          label: l.navConnect,
                        ),
                        GooeyNavItem(
                          icon: Icons.public_outlined,
                          activeIcon: Icons.public,
                          label: l.navServers,
                        ),
                        const GooeyNavItem(
                          icon: Icons.person_outline,
                          activeIcon: Icons.person,
                          label: 'Accounts',
                        ),
                        GooeyNavItem(
                          icon: Icons.settings_outlined,
                          activeIcon: Icons.settings,
                          label: l.navSettings,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    super.key,
    required this.state,
    required this.label,
    required this.onTap,
  });

  final TunnelState state;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: c.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusDot(state: state, size: 6),
              const SizedBox(width: 5.5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: c.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
