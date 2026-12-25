import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/app_error.dart';
import '../../core/domain/connection_state.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/vpn_provider.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

class ConnectView extends ConsumerWidget {
  const ConnectView({super.key, required this.onOpenServers});

  final VoidCallback onOpenServers;

  Future<ServerNode?> _resolveBestNode(WidgetRef ref, List<ServerNode> servers) async {
    final session = ref.read(authProvider).session;
    if (session != null) {
      try {
        final best = await ref.read(vpnProviderProvider).fetchBestLocation(session);
        if (best != null) {
          for (final node in servers) {
            if (node.hostname == best.hostname) return node;
          }
          return ServerNode(
            dcId: best.dcId,
            city: best.cityName,
            nick: best.shortName,
            countryCode: best.countryCode,
            countryName: best.locationName,
            hostname: best.hostname,
            weight: 1,
            health: 1,
            isPro: session.isPremium,
            locked: false,
          );
        }
      } catch (_) {
        // Fall through to the first unlocked server.
      }
    }
    final unlocked = servers.where((n) => !n.locked).toList();
    if (unlocked.isEmpty) return null;
    final firstDc = <ServerHost>[
      for (final n in unlocked.where((n) => n.dcId == unlocked.first.dcId))
        ServerHost(hostname: n.hostname, weight: n.weight, health: n.health),
    ];
    final picked = selectWeightedHost(firstDc);
    return unlocked.firstWhere(
      (n) => n.hostname == picked.hostname,
      orElse: () => unlocked.first,
    );
  }

  Future<void> _onOrbTap(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final tunnel = ref.read(tunnelProvider);
    final notifier = ref.read(tunnelProvider.notifier);
    if (tunnel.state == TunnelState.connected) {
      await notifier.disconnect();
      return;
    }
    if (tunnel.state == TunnelState.connecting ||
        tunnel.state == TunnelState.switching ||
        tunnel.state == TunnelState.disconnecting) {
      return;
    }
    final cached = ref.read(serversProvider).asData?.value;
    List<ServerNode>? resolved = cached;
    try {
      resolved ??= await ref.read(serversProvider.future);
    } catch (_) {
      return;
    }
    final servers = resolved ?? const <ServerNode>[];
    var node = tunnel.node;
    node ??= await _resolveBestNode(ref, servers);
    if (node == null) {
      messenger.showSnackBar(SnackBar(content: Text(l.errorServerUnavailable)));
      return;
    }
    final siblings = servers.where((s) => s.dcId == node!.dcId).toList(growable: false);
    await notifier.connect(node, siblings: siblings);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final tunnel = ref.watch(tunnelProvider);
    final auth = ref.watch(authProvider);
    final session = auth.session;
    final state = tunnel.state;
    final probe = tunnel.probe;
    final node = tunnel.node;

    final statusText = switch (state) {
      TunnelState.connected => l.stateConnected,
      TunnelState.connecting => l.stateConnecting,
      TunnelState.switching => l.stateSwitching,
      TunnelState.disconnecting => l.stateDisconnecting,
      TunnelState.error => l.stateError,
      TunnelState.disconnected => l.stateNotConnected,
    };
    final orbLabel = switch (state) {
      TunnelState.connected => l.orbDisconnect,
      TunnelState.connecting || TunnelState.switching || TunnelState.disconnecting => l.orbBusy,
      TunnelState.error || TunnelState.disconnected => l.orbConnect,
    };
    final subtitle = (state == TunnelState.connecting || state == TunnelState.switching)
        ? l.statusProbing
        : l.protocolName;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Column(
          children: [
            const SizedBox(height: 6),
            _PowerOrb(state: state, label: orbLabel, onTap: () => _onOrbTap(context, ref)),
            const SizedBox(height: 14),
            Text(
              statusText,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: c.text),
            ),
            const SizedBox(height: 2),
            Text(subtitle, style: TextStyle(fontSize: 12, color: c.textSecondary)),
          ],
        ),
        const SizedBox(height: 14),
        if (tunnel.error != null) ...[
          ErrorBanner(message: localizeAppError(l, tunnel.error!.code)),
          const SizedBox(height: 10),
        ],
        if (Platform.isWindows && tunnel.error?.code == AppErrorCode.adminRequired) ...[
          AppCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, size: 15, color: c.warn),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(l.adminHint, style: TextStyle(fontSize: 11.5, color: c.textSecondary, height: 1.35)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        _ServerPill(node: node, rttMs: tunnel.rttMs, onTap: onOpenServers),
        const SizedBox(height: 10),
        CompactExpansion(
          title: l.connectionDetails,
          child: Column(
            children: [
              _DetailRow(
                label: l.proxyProbe,
                value: probe == null
                    ? l.probeNotRun
                    : (probe.ok
                        ? '${l.probeOk} · ${probe.rttMs ?? 0} ms'
                        : l.probeFailedLabel),
                valueColor: probe == null ? c.textSecondary : (probe.ok ? c.accent : c.danger),
              ),
              const SizedBox(height: 8),
              _DetailRow(
                label: l.activeServer,
                value: node?.hostname ?? '—',
                ltr: true,
                valueColor: c.text,
              ),
              const SizedBox(height: 8),
              _DetailRow(label: l.protocolName, value: '443 · HTTPS CONNECT', ltr: true),
              const SizedBox(height: 8),
              _DetailRow(label: l.probeTargetLabel, value: 'cp.cloudflare.com:443', ltr: true),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: SecondaryButton(
                  label: l.runProbe,
                  icon: Icons.network_check,
                  onPressed: state == TunnelState.connected
                      ? () => ref.read(tunnelProvider.notifier).probeNow()
                      : null,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (session != null) _QuotaCard(session: session),
      ],
    );
  }
}

class _PowerOrb extends StatelessWidget {
  const _PowerOrb({required this.state, required this.label, required this.onTap});

  final TunnelState state;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final connected = state == TunnelState.connected;
    final busy = state == TunnelState.connecting || state == TunnelState.switching;
    final List<Color> gradient;
    final Color ink;
    if (connected) {
      gradient = [c.orbConnA, c.orbConnB];
      ink = c.accentInk;
    } else if (busy) {
      gradient = [c.orbWarnA, c.orbWarnB];
      ink = const Color(0xFF14110A);
    } else {
      gradient = [c.orbIdleA, c.orbIdleB];
      ink = c.text;
    }
    final ringColor = connected
        ? c.accentGlow
        : (busy ? c.warn : c.borderStrong);

    return SizedBox(
      width: 152,
      height: 152,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 152,
            height: 152,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ringColor),
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 128,
            height: 128,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ringColor.withValues(alpha: 0.6)),
            ),
          ),
          GestureDetector(
            key: const Key('powerOrb'),
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 108,
              height: 108,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: gradient,
                ),
                border: Border.all(color: connected ? Colors.white24 : c.borderStrong),
                boxShadow: [
                  if (connected)
                    BoxShadow(color: c.accentGlow, blurRadius: 36, spreadRadius: 2)
                  else if (busy)
                    BoxShadow(color: c.warnDim, blurRadius: 28)
                  else
                    BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 22, offset: const Offset(0, 8)),
                ],
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.power_settings_new, size: 30, color: ink),
                  const SizedBox(height: 4),
                  Text(
                    label.toUpperCase(),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                      color: connected || busy ? ink : c.textSecondary,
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

class _ServerPill extends StatelessWidget {
  const _ServerPill({required this.node, required this.rttMs, required this.onTap});

  final ServerNode? node;
  final int? rttMs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final node = this.node;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.surfaceMuted,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: c.border),
              ),
              child: Text(
                node == null ? '🌐' : countryFlag(node.countryCode),
                style: const TextStyle(fontSize: 14),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    node?.city ?? l.chooseServer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    node == null
                        ? l.bestLocationSubtitle
                        : '${node.countryName} · ${l.protocolName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.textMuted),
                  ),
                ],
              ),
            ),
            if (rttMs != null) ...[
              const SizedBox(width: 8),
              Text(
                '${rttMs!} ms',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: rttMs! < 150 ? c.accent : (rttMs! < 350 ? c.warn : c.danger),
                ),
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value, this.valueColor, this.ltr = false});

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
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: valueColor ?? c.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 11.5, color: c.textMuted)),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: ltr ? Directionality(textDirection: TextDirection.ltr, child: text) : text,
        ),
      ],
    );
  }
}

class _QuotaCard extends StatelessWidget {
  const _QuotaCard({required this.session});

  final AuthSession session;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final bool isPremium = session.isPremium;
    final bool unlimited = session.isUnlimited;
    final int used = session.trafficUsed;
    final int max = session.trafficMax;
    final double? progress = unlimited || max <= 0 ? null : (used / max).clamp(0.0, 1.0);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SectionLabel(l.dataUsed),
              const Spacer(),
              StatusBadge(
                text: isPremium ? l.planPro : l.planFree,
                foreground: isPremium ? c.accent : c.textSecondary,
                background: isPremium ? c.accentDim : c.surfaceMuted,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            unlimited ? l.unlimited : l.quotaOf(formatBytes(used), formatBytes(max)),
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
          ),
          if (progress != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: c.surfaceMuted,
                valueColor: AlwaysStoppedAnimation<Color>(progress > 0.9 ? c.danger : c.accent),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

