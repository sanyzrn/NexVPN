import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/app_error.dart';
import '../../core/domain/connection_state.dart';
import '../../core/domain/server_node.dart';
import '../../core/domain/tunnel_engine.dart';
import '../../core/domain/vpn_provider.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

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

  Future<ServerNode?> _resolveBestNode(List<ServerNode> servers) async {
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

  Future<void> _onOrbTap() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final tunnel = ref.read(tunnelProvider);
    final notifier = ref.read(tunnelProvider.notifier);
    if (tunnel.state == TunnelState.connected) {
      await notifier.disconnect();
      return;
    }
    if (tunnel.isBusy) return;

    final auth = ref.read(authProvider);
    if (auth.session == null) {
      widget.onOpenAccount();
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
    node ??= await _resolveBestNode(servers);
    if (!mounted) return;
    if (node == null) {
      messenger.showSnackBar(SnackBar(content: Text(l.errorServerUnavailable)));
      return;
    }
    final siblings = servers.where((s) => s.dcId == node!.dcId).toList(growable: false);
    await notifier.connect(node, siblings: siblings);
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

  @override
  Widget build(BuildContext context) {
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
        : (state == TunnelState.connected && probe?.rttMs != null
            ? '${l.protocolName} · \u2066${formatLatency(probe!.rttMs!)}\u2069'
            : l.protocolName);

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              _PowerOrb(
                state: state,
                label: orbLabel,
                onTap: _onOrbTap,
              ),
              const SizedBox(height: 10),
              Text(
                statusText,
                style: TextStyle(
                  fontSize: 19.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.35,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: c.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (session == null) ...[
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
                        l.signInToConnectHint,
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
          const SizedBox(height: 8),
        ],
        if (tunnel.error != null) ...[
          ErrorBanner(
            message: localizeAppError(l, tunnel.error!.code),
            actionLabel: node != null && !tunnel.isBusy ? l.reconnect : null,
            onAction: node != null && !tunnel.isBusy ? _onOrbTap : null,
          ),
          const SizedBox(height: 8),
        ],
        if (Platform.isWindows && tunnel.error?.code == AppErrorCode.adminRequired) ...[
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
          const SizedBox(height: 8),
        ],
        _ServerPill(
          node: node,
          probe: probe,
          onTap: widget.onOpenServers,
        ),
        const SizedBox(height: 8),
        CompactExpansion(
          title: l.connectionDetails,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _DetailRow(
                label: l.proxyProbe,
                value: probe == null
                    ? l.probeNotRun
                    : (probe.ok
                        ? '${l.probeOk} · ${probe.rttMs != null ? formatLatency(probe.rttMs!) : '—'}'
                        : l.probeFailedLabel),
                valueColor: probe == null ? c.textSecondary : (probe.ok ? c.accent : c.danger),
              ),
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
              if (tunnel.tunAddress != null && tunnel.tunAddress!.isNotEmpty) ...[
                const SizedBox(height: 6),
                _DetailRow(
                  label: l.tunnelAddress,
                  value: tunnel.tunAddress!,
                  ltr: true,
                ),
              ],
              const SizedBox(height: 6),
              _DetailRow(label: l.protocolName, value: '443 · HTTPS CONNECT', ltr: true),
              const SizedBox(height: 6),
              _DetailRow(label: l.probeTargetLabel, value: 'cp.cloudflare.com:443', ltr: true),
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
        if (session != null) ...[
          const SizedBox(height: 8),
          _QuotaCard(session: session),
        ],
      ],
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
                          color: c.surfaceInset,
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

class _PowerOrb extends StatefulWidget {
  const _PowerOrb({
    required this.state,
    required this.label,
    required this.onTap,
  });

  final TunnelState state;
  final String label;
  final VoidCallback onTap;

  @override
  State<_PowerOrb> createState() => _PowerOrbState();
}

class _PowerOrbState extends State<_PowerOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _ringController;
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _ringController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _PowerOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) _syncAnimation();
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final busy = widget.state == TunnelState.connecting ||
        widget.state == TunnelState.switching ||
        widget.state == TunnelState.disconnecting;
    final connected = widget.state == TunnelState.connected;

    if (reduceMotion) {
      _ringController.stop();
      _ringController.value = 0;
      return;
    }
    if (busy) {
      _ringController.duration = const Duration(milliseconds: 2200);
      if (!_ringController.isAnimating) _ringController.repeat();
    } else if (connected) {
      _ringController.duration = const Duration(seconds: 24);
      if (!_ringController.isAnimating) _ringController.repeat();
    } else {
      _ringController.stop();
      _ringController.value = 0;
    }
  }

  @override
  void dispose() {
    _ringController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final connected = widget.state == TunnelState.connected;
    final busy = widget.state == TunnelState.connecting ||
        widget.state == TunnelState.switching ||
        widget.state == TunnelState.disconnecting;
    final isError = widget.state == TunnelState.error;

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
        : (busy ? c.warn : (isError ? c.danger.withValues(alpha: 0.45) : c.borderStrong));
    final dashedColor = connected
        ? c.accent.withValues(alpha: 0.42)
        : (busy ? c.warn.withValues(alpha: 0.8) : c.borderStrong.withValues(alpha: 0.45));

    final scale = _pressed ? 0.96 : (_hovered ? 1.03 : 1.0);

    return SizedBox(
      width: 132,
      height: 132,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 132,
            height: 132,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ringColor),
            ),
          ),
          RepaintBoundary(
            child: RotationTransition(
              turns: _ringController,
              child: CustomPaint(
                size: const Size.square(112),
                painter: _DashedRingPainter(dashedColor),
              ),
            ),
          ),
          Semantics(
            button: true,
            label: widget.label,
            child: FocusableActionDetector(
              onShowFocusHighlight: (v) => setState(() => _focused = v),
              onShowHoverHighlight: (v) => setState(() => _hovered = v),
              mouseCursor: SystemMouseCursors.click,
              shortcuts: const <ShortcutActivator, Intent>{
                SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
              },
              actions: <Type, Action<Intent>>{
                ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
                  widget.onTap();
                  return null;
                }),
              },
              child: GestureDetector(
                key: const Key('powerOrb'),
                onTapDown: (_) => setState(() => _pressed = true),
                onTapUp: (_) => setState(() => _pressed = false),
                onTapCancel: () => setState(() => _pressed = false),
                onTap: widget.onTap,
                child: AnimatedScale(
                  scale: scale,
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 280),
                    width: 94,
                    height: 94,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        center: const Alignment(-0.35, -0.45),
                        radius: 0.95,
                        colors: gradient,
                      ),
                      border: Border.all(
                        color: _focused
                            ? c.accent
                            : (connected ? Colors.white24 : c.borderStrong),
                        width: _focused ? 2.0 : 1.0,
                      ),
                      boxShadow: [
                        if (connected)
                          BoxShadow(color: c.accentGlow, blurRadius: 24, spreadRadius: 1)
                        else if (busy)
                          BoxShadow(color: c.warnDim, blurRadius: 20)
                        else
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.2),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                      ],
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.power_settings_new, size: 28, color: ink),
                        const SizedBox(height: 3),
                        Text(
                          widget.label.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.35,
                            color: connected || busy ? ink : c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DashedRingPainter extends CustomPainter {
  const _DashedRingPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.width / 2;
    final center = Offset(radius, radius);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    const dashes = 28;
    const sweep = (2 * math.pi) / dashes;
    final rect = Rect.fromCircle(center: center, radius: radius - 0.5);
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(rect, i * sweep, sweep * 0.45, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRingPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _ServerPill extends StatelessWidget {
  const _ServerPill({
    required this.node,
    required this.probe,
    required this.onTap,
  });

  final ServerNode? node;
  final ProbeResult? probe;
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
                        ? l.bestLocationSubtitle
                        : '${node.countryName} · ${l.protocolName}',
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
                      color: rttMs < 200 ? c.accent : (rttMs < 550 ? c.warn : c.danger),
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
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
          const SizedBox(height: 5),
          Text(
            unlimited
                ? l.unlimited
                : l.quotaOf('\u2066${formatBytes(used)}\u2069', '\u2066${formatBytes(max)}\u2069'),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.text,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4.5,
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
