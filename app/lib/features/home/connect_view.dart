import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/singbox_config_builder.dart';
import '../../core/domain/app_error.dart';
import '../../core/domain/connection_state.dart';
import '../../core/domain/provider_metadata.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/tunnel_engine.dart';
import '../../core/domain/vpn_provider.dart';
import '../../engine/tunnel_controller.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/catalog.dart';
import '../../state/providers.dart';
import '../../state/settings_controller.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';
import 'connection_controls.dart';
import 'traffic_chart.dart';
import 'nexvpn_connect_button.dart';

class ConnectView extends ConsumerStatefulWidget {
  const ConnectView({
    super.key,
    required this.onOpenServers,
    required this.onOpenAccount,
  });

  final VoidCallback onOpenServers;
  final VoidCallback onOpenAccount;

  @override
  ConsumerState<ConnectView> createState() => _ConnectViewState();
}

class _ConnectViewState extends ConsumerState<ConnectView> {
  bool _probing = false;
  int _connectOpId = 0;
  int? _activeConnectOpId;

  Future<void> _onPrimaryAction() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final tunnel = ref.read(tunnelProvider);
    final notifier = ref.read(tunnelProvider.notifier);

    if (tunnel.isCancelling || tunnel.state == TunnelState.disconnecting) {
      return;
    }
    // Cancel MUST bypass the in-flight connect lock so users can abort a
    // manual connect, switch, or reconnect attempt immediately.
    if (tunnel.requiresDisconnect) {
      _activeConnectOpId = null;
      await notifier.disconnect();
      return;
    }
    if (tunnel.canCancel) {
      _activeConnectOpId = null;
      await notifier.cancel();
      return;
    }
    if (_activeConnectOpId != null) return;

    final opId = ++_connectOpId;
    _activeConnectOpId = opId;
    try {
      if (tunnel.state == TunnelState.connected) {
        await notifier.disconnect();
        return;
      }

      final auth = ref.read(authProvider);
      if (auth.session == null && ref.read(otherAuthProvider).session == null) {
        widget.onOpenAccount();
        return;
      }

      final existingNode = tunnel.node;
      if (existingNode != null && auth.session?.isActive == true &&
          ref.read(serversStateProvider).nodes.any((n) => !n.locked && n.id == existingNode.id)) {
        final servers = ref.read(serversStateProvider).nodes;
        final siblings = servers.where((s) => s.dcId == existingNode.dcId).toList(growable: false);
        await notifier.connect(existingNode, siblings: siblings);
        return;
      }

      final ok = await notifier.connectAutopilot();
      if (!mounted) return;
      if (!ok && ref.read(tunnelProvider).error == null) {
        messenger.showSnackBar(SnackBar(content: Text(l.errorServerUnavailable)));
      }
    } finally {
      if (_activeConnectOpId == opId) {
        _activeConnectOpId = null;
      }
    }
  }

  Future<void> _runProbe() async {
    if (_probing) return;
    setState(() => _probing = true);
    try {
      await ref.read(tunnelProvider.notifier).probeNow(detailed: true);
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  String _phaseSubtitle(
    AppLocalizations l,
    TunnelSnapshot tunnel,
    ProxyPortMode portMode,
    String protocolName,
    bool supportsPortSelection,
    int defaultPort,
  ) {
    if (tunnel.isCancelling) return l.phaseCancellingText;
    switch (tunnel.state) {
      case TunnelState.connecting:
      case TunnelState.switching:
      case TunnelState.reconnecting:
        return switch (tunnel.phase) {
          TunnelPhase.resolving => l.phaseResolving,
          TunnelPhase.startingCore => l.phaseStartingCore,
          TunnelPhase.verifyingPath => l.phaseVerifyingPath,
          TunnelPhase.findingHealthyServer => l.phaseFindingHealthy,
          TunnelPhase.switchingServer => l.phaseSwitchingServer,
          TunnelPhase.autoSwitching => l.phaseAutoSwitching,
          TunnelPhase.cancelling => l.phaseCancellingText,
          TunnelPhase.idle => l.statusProbing,
        };
      case TunnelState.disconnecting:
        return l.phaseCancellingText;
      case TunnelState.connected:
        final portText = tunnel.activePort ?? defaultPort;
        if (tunnel.lastSwitchReason == 'traffic_lost') {
          return '${l.autoSwitchedNote} · $portText';
        }
        return '$protocolName · $portText';
      case TunnelState.error:
        return tunnel.error != null ? localizeAppError(l, tunnel.error!.code) : l.stateError;
      case TunnelState.disconnected:
        final portText = !supportsPortSelection
            ? '$defaultPort'
            : (portMode == ProxyPortMode.auto
                ? '${l.proxyPortAuto} (443 / 9443)'
                : '${portMode.primaryPort}');
        return '$protocolName · $portText';
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final tunnel = ref.watch(tunnelProvider);
    final auth = ref.watch(authProvider);
    final settings = ref.watch(settingsProvider);
    final metadata = ref.watch(vpnProviderProvider).metadata;
    final session = auth.session ?? ref.watch(otherAuthProvider).session;
    final state = tunnel.state;
    final probe = tunnel.probe;
    final node = tunnel.node;

    final statusTitle = tunnel.isCancelling
        ? l.stateCancelling
        : switch (state) {
            TunnelState.connected => l.stateConnected,
            TunnelState.connecting => l.stateConnecting,
            TunnelState.switching => l.stateSwitching,
            TunnelState.reconnecting => l.stateReconnecting,
            TunnelState.disconnecting => l.stateDisconnecting,
            TunnelState.error => l.stateError,
            TunnelState.disconnected => l.stateNotConnected,
          };

    final buttonTitle = tunnel.requiresDisconnect ? l.orbDisconnect : tunnel.isCancelling
        ? l.stateCancelling
        : switch (state) {
            TunnelState.connected => l.orbDisconnect,
            TunnelState.connecting ||
            TunnelState.switching ||
            TunnelState.reconnecting =>
              l.orbCancel,
            TunnelState.disconnecting => l.stateDisconnecting,
            TunnelState.error => l.orbRetry,
            TunnelState.disconnected => l.orbConnect,
          };

    final buttonSubtitle = tunnel.requiresDisconnect ? 'Hold to disconnect' : tunnel.isCancelling
        ? l.phaseCancellingText
        : switch (state) {
            TunnelState.connected => tunnel.activePort != null
                ? (probe?.rttMs != null
                    ? 'Hold to disconnect · ${tunnel.activePort} · ${formatLatency(probe!.rttMs!)}'
                    : 'Hold to disconnect · ${tunnel.activePort}')
                : 'Hold to disconnect',
            TunnelState.connecting ||
            TunnelState.switching ||
            TunnelState.reconnecting =>
              l.tapToCancel,
            TunnelState.disconnecting => l.phaseCancellingText,
            TunnelState.error => tunnel.error != null
                ? localizeAppError(l, tunnel.error!.code)
                : 'Hold to connect',
            TunnelState.disconnected => node != null
                ? '${node.city} · Hold to connect'
                : 'Hold to connect',
          };

    final trailingLabel = tunnel.requiresDisconnect ? l.orbDisconnect : tunnel.canCancel
        ? l.orbCancel
        : (state == TunnelState.connected && tunnel.activePort != null
            ? '${tunnel.activePort}'
            : null);

    final heroSubtitle = _phaseSubtitle(
      l,
      tunnel,
      settings.proxyPortMode,
      metadata.protocolName,
      metadata.supportsPortSelection,
      ref.read(vpnProviderProvider).defaultPort,
    );
    final activePortLabel = tunnel.activePort != null
        ? '${tunnel.activePort}'
        : (!metadata.supportsPortSelection
            ? '${ref.read(vpnProviderProvider).defaultPort}'
            : (settings.proxyPortMode == ProxyPortMode.auto
                ? '${l.proxyPortAuto} · 443/9443'
                : '${settings.proxyPortMode.primaryPort}'));

    return Column(
      children: [
        // Top information zone: status, server selector, errors, and details.
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _StatusHeroCard(
                  state: state,
                  title: statusTitle,
                  subtitle: heroSubtitle,
                  rttMs: probe?.ok == true ? probe?.rttMs : null,
                  portLabel: activePortLabel,
                  autoSwitchLabel: settings.autoSwitchEnabled
                      ? l.autoSwitchActiveBadge(settings.autoSwitchIntervalSeconds)
                      : null,
                  session: session,
                ),
                const SizedBox(height: 8),
                _ServerPill(
                  node: node,
                  probe: probe,
                  protocolName: metadata.protocolName,
                  isFirefox: metadata.id == VpnProviderId.firefoxIpProtection,
                  onTap: widget.onOpenServers,
                ),
                if (state == TunnelState.connected || state == TunnelState.switching || state == TunnelState.reconnecting) ...[
                  const SizedBox(height: 8),
                  const TrafficChart(),
                  if (state == TunnelState.connected) const _FastestSwitch(),
                ],
                if (session == null) ...[
                  const SizedBox(height: 8),
                  AppCard(
                    child: Row(
                      children: [
                        Icon(Icons.person_outline, size: 17, color: c.accent),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                auth.restoring ? l.restoringSession : l.signInToConnect,
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                'Open Accounts to sign in to a service.',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 10.5, color: c.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        SecondaryButton(
                          key: const Key('openAccountButton'),
                          label: l.openSettingsAccount,
                          onPressed: widget.onOpenAccount,
                        ),
                      ],
                    ),
                  ),
                ],
                if (session != null && auth.sessionStale && auth.restoreFailed) ...[
                  const SizedBox(height: 8),
                  AppCard(
                    child: Row(
                      children: [
                        Icon(Icons.cloud_off_outlined, size: 15, color: c.warn),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l.sessionOfflineNote,
                            style: TextStyle(fontSize: 11, color: c.textSecondary),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SecondaryButton(
                          label: l.retry,
                          onPressed: () => ref.read(authProvider.notifier).retryRestore(),
                        ),
                      ],
                    ),
                  ),
                ],
                if (tunnel.error != null) ...[
                  const SizedBox(height: 8),
                  ErrorBanner(
                    message: localizeAppError(l, tunnel.error!.code),
                    actionLabel: node != null && !tunnel.isBusy ? l.reconnect : null,
                    onAction: node != null && !tunnel.isBusy ? _onPrimaryAction : null,
                  ),
                ],
                if (Platform.isWindows && tunnel.error?.code == AppErrorCode.adminRequired) ...[
                  const SizedBox(height: 8),
                  AppCard(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.shield_outlined, size: 15, color: c.warn),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l.adminHint,
                            style: TextStyle(fontSize: 11, color: c.textSecondary, height: 1.35),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                CompactExpansion(
                  icon: Icons.tune_rounded,
                  title: l.connectionDetails,
                  subtitle: '$activePortLabel · ${settings.autoSwitchEnabled ? l.autoSwitchActiveBadge(settings.autoSwitchIntervalSeconds) : l.autoSwitchOff}',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const ConnectionControls(compact: true),
                      const SizedBox(height: 10),
                      Divider(color: c.border, height: 1),
                      const SizedBox(height: 10),
                      _DetailRow(
                        label: l.proxyProbe,
                        value: probe == null
                            ? l.probeNotRun
                            : (probe.ok
                                ? '${l.probeOk} · ${probe.rttMs != null ? formatLatency(probe.rttMs!) : '—'}'
                                : l.probeFailedLabel),
                        valueColor: probe == null
                            ? c.textSecondary
                            : (probe.ok ? c.success : (state == TunnelState.connected ? c.warn : c.danger)),
                      ),
                      if (probe != null && !probe.ok && state == TunnelState.connected) ...[
                        const SizedBox(height: 3),
                        Text(
                          l.probeKeptActive,
                          style: TextStyle(fontSize: 10, color: c.warn),
                        ),
                      ],
                      if (probe != null && probe.ok) ...[
                        const SizedBox(height: 3),
                        Text(
                          probe.rttIsWarm ? l.warmRttHint : l.coldHttpHint,
                          style: TextStyle(fontSize: 10, color: c.textMuted),
                        ),
                        const SizedBox(height: 8),
                        _PhaseBreakdownGrid(probe: probe),
                      ],
                      const SizedBox(height: 8),
                      _DetailRow(
                        label: l.activeServer,
                        value: node?.hostname ?? '—',
                        ltr: true,
                        valueColor: c.text,
                      ),
                      const SizedBox(height: 6),
                      _DetailRow(
                        label: l.activePortLabel,
                        value: tunnel.activePort != null
                            ? '${tunnel.activePort} · HTTPS CONNECT'
                            : (!metadata.supportsPortSelection
                                ? '${ref.read(vpnProviderProvider).defaultPort} · HTTPS CONNECT'
                                : '${settings.proxyPortMode.primaryPort} · HTTPS CONNECT'),
                        ltr: true,
                      ),
                      if (tunnel.tunAddress != null && tunnel.tunAddress!.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        _DetailRow(
                          label: l.tunnelAddress,
                          value: tunnel.tunAddress!,
                          ltr: true,
                        ),
                      ],
                      const SizedBox(height: 6),
                      _DetailRow(
                        label: l.probeTargetLabel,
                        value: '${SingboxConfigBuilder.defaultProbeTarget}:443',
                        ltr: true,
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: SecondaryButton(
                          label: _probing ? l.checking : l.runProbe,
                          icon: Icons.network_check,
                          onPressed: state == TunnelState.connected && !_probing ? _runProbe : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        // Bottom thumb-reach primary action dock.
        Container(
          decoration: BoxDecoration(
            color: c.shellBg,
            border: Border(top: BorderSide(color: c.border.withValues(alpha: 0.65))),
          ),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: NexRibbonConnectButton(
            state: state,
            isCancelling: tunnel.isCancelling,
            canCancel: tunnel.canCancel && !tunnel.requiresDisconnect,
            title: buttonTitle,
            subtitle: buttonSubtitle,
            trailingLabel: trailingLabel,
            onTap: _onPrimaryAction,
          ),
        ),
      ],
    );
  }
}

class _StatusHeroCard extends StatelessWidget {
  const _StatusHeroCard({
    required this.state,
    required this.title,
    required this.subtitle,
    required this.rttMs,
    required this.portLabel,
    required this.autoSwitchLabel,
    required this.session,
  });

  final TunnelState state;
  final String title;
  final String subtitle;
  final int? rttMs;
  final String portLabel;
  final String? autoSwitchLabel;
  final AuthSession? session;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final tint = stateColor(context, state);
    final isConnected = state == TunnelState.connected;
    final session = this.session;
    final double? quotaProgress = (session == null || session.isUnlimited || session.trafficMax <= 0)
        ? null
        : (session.trafficUsed / session.trafficMax).clamp(0.0, 1.0);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 280),
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 11),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isConnected
              ? c.success.withValues(alpha: 0.35)
              : (state == TunnelState.error
                  ? c.danger.withValues(alpha: 0.35)
                  : c.border),
        ),
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            tint.withValues(alpha: isConnected ? 0.08 : (state == TunnelState.disconnected ? 0.0 : 0.05)),
            c.surface,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusDot(state: state, size: 8.5),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.35,
                    color: c.text,
                  ),
                ),
              ),
              if (isConnected && rttMs != null) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: (rttMs! < 200 ? c.successDim : (rttMs! < 550 ? c.warnDim : c.dangerDim)),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      formatLatency(rttMs!),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: rttMs! < 200 ? c.success : (rttMs! < 550 ? c.warn : c.danger),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: state == TunnelState.error ? c.danger : c.textSecondary,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              _MetaPill(
                icon: Icons.lan_outlined,
                text: portLabel,
                color: c.textSecondary,
                bg: c.surfaceMuted,
              ),
              if (autoSwitchLabel != null)
                _MetaPill(
                  icon: Icons.sync_rounded,
                  text: autoSwitchLabel!,
                  color: c.accent,
                  bg: c.accentDim,
                ),
              if (session != null)
                _MetaPill(
                  icon: Icons.workspace_premium_outlined,
                  text: session.isPremium ? l.planPro : l.planFree,
                  color: session.isPremium ? c.accent : c.textSecondary,
                  bg: session.isPremium ? c.accentDim : c.surfaceMuted,
                ),
            ],
          ),
          if (session != null) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                Text(
                  l.dataUsed,
                  style: TextStyle(fontSize: 10, color: c.textMuted, fontWeight: FontWeight.w500),
                ),
                const Spacer(),
                Text(
                  session.isUnlimited
                      ? l.unlimited
                      : l.quotaOf(
                          '\u2066${formatBytes(session.trafficUsed)}\u2069',
                          '\u2066${formatBytes(session.trafficMax)}\u2069',
                        ),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            if (quotaProgress != null) ...[
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: quotaProgress,
                  minHeight: 3.5,
                  backgroundColor: c.surfaceMuted,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    quotaProgress > 0.9 ? c.danger : c.accent,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.text,
    required this.color,
    required this.bg,
  });

  final IconData icon;
  final String text;
  final Color color;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 10.2,
              fontWeight: FontWeight.w600,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _PhaseBreakdownGrid extends StatelessWidget {
  const _PhaseBreakdownGrid({required this.probe});
  final ProbeResult probe;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tiles = <(String, String)>[
      if (probe.dnsMs != null) (l.phaseDns, formatLatency(probe.dnsMs!)),
      if (probe.tcpMs != null) (l.phaseTcp, formatLatency(probe.tcpMs!)),
      if (probe.proxyTlsMs != null) (l.phaseProxyTls, formatLatency(probe.proxyTlsMs!)),
      if (probe.proxyAuthMs != null) (l.phaseProxyAuth, formatLatency(probe.proxyAuthMs!)),
      if (probe.dnsMs == null && probe.establishMs != null)
        (l.phaseSetup, formatLatency(probe.establishMs!)),
      if (probe.targetTlsMs != null) (l.phaseTargetTls, formatLatency(probe.targetTlsMs!)),
      if (probe.httpMs != null) (l.phaseHttp, formatLatency(probe.httpMs!)),
      if (probe.warmRttMs != null) (l.phaseWarmRtt, formatLatency(probe.warmRttMs!)),
      if (probe.totalMs != null) (l.phaseTotal, formatLatency(probe.totalMs!)),
    ];
    if (tiles.isEmpty) return const SizedBox.shrink();

    final c = context.colors;
    const cols = 3;
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += cols) {
      final slice = tiles.skip(i).take(cols).toList();
      rows.add(
        Row(
          children: [
            for (var j = 0; j < cols; j++) ...[
              if (j > 0) const SizedBox(width: 6),
              Expanded(
                child: j < slice.length
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              slice[j].$1,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 9.5, color: c.textMuted),
                            ),
                            const SizedBox(height: 1),
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                slice[j].$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.text,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ],
        ),
      );
    }
    return Column(
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: 6),
          rows[r],
        ],
      ],
    );
  }
}

class _ServerPill extends StatelessWidget {
  const _ServerPill({
    required this.node,
    required this.probe,
    required this.protocolName,
    required this.isFirefox,
    required this.onTap,
  });

  final ServerNode? node;
  final ProbeResult? probe;
  final String protocolName;
  final bool isFirefox;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final node = this.node;
    final rttMs = probe?.ok == true ? probe?.rttMs : null;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            CountryBadge(countryCode: node?.countryCode),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    node?.city ?? l.chooseServer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    node == null
                        ? (isFirefox ? l.bestLocationSubtitleFirefox : l.bestLocationSubtitle)
                        : '${node.countryName} · $protocolName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                ],
              ),
            ),
            if (rttMs != null) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: probe!.rttIsWarm ? l.warmRttHint : l.coldHttpHint,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    formatLatency(rttMs),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: rttMs < 200 ? c.success : (rttMs < 550 ? c.warn : c.danger),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 17, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.valueColor,
    this.ltr = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool ltr;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.end,
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: valueColor ?? c.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 11, color: c.textMuted)),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: ltr ? Directionality(textDirection: TextDirection.ltr, child: text) : text,
        ),
      ],
    );
  }
}

class _FastestSwitch extends ConsumerStatefulWidget {
  const _FastestSwitch();
  @override
  ConsumerState<_FastestSwitch> createState() => _FastestSwitchState();
}

class _FastestSwitchState extends ConsumerState<_FastestSwitch> {
  bool checking = false;
  Timer? expiry;
  @override
  void initState() {
    super.initState();
    expiry = Timer.periodic(const Duration(seconds: 15), (_) => ref.invalidate(fasterAlternativeProvider));
  }

  @override
  void dispose() {
    expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final live = ref.watch(tunnelProvider);
    final best = ref.watch(fasterAlternativeProvider((live.activeHost, live.rttMs)));
    if (best == null || live.rttMs == null || best.ms >= live.rttMs! ||
        best.entry.node.hostname == live.activeHost) { return const SizedBox.shrink(); }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: FilledButton.tonalIcon(
        icon: const Icon(Icons.bolt_rounded, size: 18),
        label: Text(checking ? 'Checking…' : 'Fastest Switch · ${best.entry.node.city} · ${best.ms} ms',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        onPressed: checking ? null : () async {
          setState(() => checking = true);
          try {
            await ref.read(tunnelProvider.notifier).fastestSwitch();
          } finally {
            if (mounted) setState(() => checking = false);
          }
        },
      ),
    );
  }
}
