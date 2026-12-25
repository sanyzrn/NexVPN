import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/connection_state.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/settings_controller.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';
import '../home/connect_view.dart';
import '../servers/servers_view.dart';
import '../settings/settings_view.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  int _tab = 0;

  String _stateLabel(AppLocalizations l, TunnelState state) {
    switch (state) {
      case TunnelState.connected:
        return l.stateConnected;
      case TunnelState.connecting:
        return l.stateConnecting;
      case TunnelState.switching:
        return l.stateSwitching;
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

    return Scaffold(
      backgroundColor: c.canvasBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 404),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: Container(
                  decoration: BoxDecoration(
                    color: c.shellBg,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: c.border),
                  ),
                  child: Stack(
                    children: [
                      // Ambient top glow reflecting tunnel state.
                      Positioned(
                        top: -60,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: Center(
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 450),
                              width: 280,
                              height: 160,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: stateColor(context, state)
                                        .withValues(alpha: state == TunnelState.disconnected ? 0.0 : 0.18),
                                    blurRadius: 70,
                                    spreadRadius: 20,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Column(
                        children: [
                          _Header(
                            statusLabel: _stateLabel(l, state),
                            state: state,
                            onStatusTap: () => setState(() => _tab = 0),
                            onThemeTap: () => ref
                                .read(settingsProvider.notifier)
                                .toggleTheme(MediaQuery.platformBrightnessOf(context)),
                          ),
                          Expanded(
                            child: IndexedStack(
                              index: _tab,
                              children: [
                                ConnectView(onOpenServers: () => setState(() => _tab = 1)),
                                ServersView(onConnected: () => setState(() => _tab = 0)),
                                const SettingsView(),
                              ],
                            ),
                          ),
                          _BottomNav(
                            index: _tab,
                            onChanged: (value) => setState(() => _tab = value),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.statusLabel, required this.state, required this.onStatusTap, required this.onThemeTap});

  final String statusLabel;
  final TunnelState state;
  final VoidCallback onStatusTap;
  final VoidCallback onThemeTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: state == TunnelState.connected ? c.accentDim : c.surfaceMuted,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: state == TunnelState.connected ? c.accentGlow : c.border),
            ),
            child: Icon(Icons.bolt, size: 15, color: state == TunnelState.connected ? c.accent : c.text),
          ),
          const SizedBox(width: 9),
          Text(
            'NexVPN',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: c.text),
          ),
          const Spacer(),
          GestureDetector(
            onTap: onStatusTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatusDot(state: state),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      statusLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            onPressed: onThemeTap,
            tooltip: 'Theme',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            color: c.textSecondary,
            icon: const Icon(Icons.brightness_6_outlined),
          ),
        ],
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.index, required this.onChanged});

  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final items = <(IconData, String)>[
      (Icons.power_settings_new, l.navConnect),
      (Icons.public, l.navServers),
      (Icons.settings_outlined, l.navSettings),
    ];
    return Container(
      height: 54,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.border)),
        color: c.shellBg,
      ),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => onChanged(i),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      items[i].$1,
                      size: 19,
                      color: i == index ? c.accent : c.textMuted,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      items[i].$2,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: i == index ? FontWeight.w600 : FontWeight.w500,
                        color: i == index ? c.text : c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
