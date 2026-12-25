import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/app_error.dart';
import '../../core/domain/connection_state.dart';
import '../../core/domain/server_node.dart';
import '../../engine/latency_service.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/latency_provider.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

class ServersView extends ConsumerStatefulWidget {
  const ServersView({
    super.key,
    required this.onConnected,
    required this.onOpenAccount,
  });

  final VoidCallback onConnected;
  final VoidCallback onOpenAccount;

  @override
  ConsumerState<ServersView> createState() => _ServersViewState();
}

class _ServersViewState extends ConsumerState<ServersView> {
  final _searchController = TextEditingController();
  int _filter = 0; // 0 all, 1 free (unlocked), 2 pro
  final Set<String> _expandedCountries = <String>{};
  ServerNode? _staged;
  bool _bestBusy = false;
  bool _autoSwept = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  ServerNode _pickHostForDatacenter(List<ServerNode> dcNodes) {
    final latency = ref.read(latencyProvider).byHost;
    final ordered = orderSiblingsByLatency(dcNodes, latency);
    if (ordered.isNotEmpty) {
      final top = ordered.first;
      if (latency[top.hostname]?.state == HostLatencyState.reachable) {
        return top;
      }
    }
    final hosts = <ServerHost>[
      for (final n in dcNodes) ServerHost(hostname: n.hostname, weight: n.weight, health: n.health),
    ];
    final picked = selectWeightedHost(hosts, random: Random());
    return dcNodes.firstWhere((n) => n.hostname == picked.hostname, orElse: () => dcNodes.first);
  }

  Future<void> _useBestLocation() async {
    if (_bestBusy) return;
    final l = AppLocalizations.of(context);
    final session = ref.read(authProvider).session;
    if (session == null) return;
    setState(() => _bestBusy = true);
    try {
      final ok = await ref.read(tunnelProvider.notifier).connectAutopilot();
      if (!mounted) return;
      final result = ref.read(tunnelProvider);
      if (ok || result.state == TunnelState.connected) {
        widget.onConnected();
      } else if (result.error != null) {
        _snack(localizeAppError(l, result.error!.code));
      } else {
        _snack(l.errorServerUnavailable);
      }
    } on AppError catch (err) {
      if (mounted) _snack(localizeAppError(l, err.code));
    } catch (_) {
      if (mounted) _snack(l.errorServerUnavailable);
    } finally {
      if (mounted) setState(() => _bestBusy = false);
    }
  }

  Future<void> _connectStaged() async {
    final staged = _staged;
    if (staged == null) return;
    final l = AppLocalizations.of(context);
    final servers = ref.read(serversStateProvider).nodes;
    final siblings = servers.where((s) => s.dcId == staged.dcId).toList(growable: false);
    await ref.read(tunnelProvider.notifier).connect(staged, siblings: siblings);
    if (!mounted) return;
    final result = ref.read(tunnelProvider);
    if (result.state == TunnelState.connected) {
      widget.onConnected();
    } else if (result.error != null) {
      _snack(localizeAppError(l, result.error!.code));
    }
  }

  void _maybeAutoMeasure(List<ServerNode> nodes) {
    if (_autoSwept || nodes.isEmpty) return;
    final tunnel = ref.read(tunnelProvider);
    if (tunnel.isBusy) return;
    _autoSwept = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(latencyProvider.notifier).measureDatacenters(nodes));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final session = ref.watch(authProvider.select((s) => s.session));
    if (session == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: AppCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.public_outlined, size: 28, color: c.textMuted),
                const SizedBox(height: 10),
                Text(
                  l.serversTitle,
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text),
                ),
                const SizedBox(height: 4),
                Text(
                  l.signInToLoadServers,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
                const SizedBox(height: 12),
                SecondaryButton(
                  label: l.openSettingsAccount,
                  icon: Icons.login,
                  onPressed: widget.onOpenAccount,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final serversState = ref.watch(serversStateProvider);
    final tunnel = ref.watch(tunnelProvider);
    final latency = ref.watch(latencyProvider);
    final query = _searchController.text.trim().toLowerCase();

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.serversTitle,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: c.text,
                      ),
                    ),
                  ),
                  SecondaryButton(
                    key: const Key('measureLatencyButton'),
                    label: latency.sweeping
                        ? '${latency.completed}/${latency.total}'
                        : l.measureLatency,
                    icon: latency.sweeping ? Icons.close : Icons.speed,
                    onPressed: () {
                      final notifier = ref.read(latencyProvider.notifier);
                      if (latency.sweeping) {
                        notifier.cancelSweep();
                        return;
                      }
                      final nodes = serversState.nodes;
                      if (nodes.isNotEmpty) {
                        unawaited(notifier.measureDatacenters(nodes, force: true));
                      }
                    },
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: l.retry,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                    icon: serversState.isRefreshing
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8, color: c.textSecondary),
                          )
                        : Icon(Icons.refresh, size: 17, color: c.textSecondary),
                    onPressed: serversState.isRefreshing
                        ? null
                        : () {
                            _autoSwept = false;
                            unawaited(ref.read(serversStateProvider.notifier).refresh());
                          },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              InkWell(
                borderRadius: BorderRadius.circular(11),
                onTap: _bestBusy ? null : _useBestLocation,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: c.infoDim,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: c.info.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome, size: 15, color: c.info),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.bestLocation,
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              l.bestLocationSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10.5, color: c.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      if (_bestBusy)
                        SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: c.info),
                        )
                      else
                        Icon(Icons.chevron_right, size: 17, color: c.info),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 12.5),
                decoration: InputDecoration(
                  hintText: l.serversSearchHint,
                  prefixIcon: Icon(Icons.search, size: 16, color: c.textMuted),
                  prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 20),
                  suffixIcon: query.isNotEmpty
                      ? IconButton(
                          tooltip: l.clearSearch,
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                          },
                          icon: Icon(Icons.close, size: 15, color: c.textMuted),
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Segmented<int>(
                      items: [
                        SegItem(0, l.filterAll),
                        SegItem(1, l.filterFree),
                        SegItem(2, l.filterPro),
                      ],
                      selected: _filter,
                      onChanged: (value) => setState(() => _filter = value),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 2,
                    child: Segmented<bool>(
                      key: const Key('latencySortToggle'),
                      items: [
                        SegItem(false, l.sortDefault),
                        SegItem(true, l.sortLatency),
                      ],
                      selected: latency.sortByLatency,
                      onChanged: (val) {
                        if (val != latency.sortByLatency) {
                          ref.read(latencyProvider.notifier).toggleSortByLatency();
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (serversState.isStale && serversState.hasNodes && serversState.error != null) ...[
                AppCard(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: [
                      Icon(Icons.cloud_off_outlined, size: 14, color: c.warn),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          l.serversStaleNote,
                          style: TextStyle(fontSize: 10.5, color: c.textSecondary),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: serversState.isRefreshing
                            ? null
                            : () => unawaited(ref.read(serversStateProvider.notifier).refresh()),
                        child: Text(l.retry, style: TextStyle(fontSize: 11, color: c.accent)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Builder(
                builder: (context) {
                  if (serversState.isLoading && !serversState.hasNodes) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Column(
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                            ),
                            const SizedBox(height: 10),
                            Text(l.serversLoading, style: TextStyle(fontSize: 12, color: c.textSecondary)),
                          ],
                        ),
                      ),
                    );
                  }
                  if (!serversState.hasNodes && serversState.error != null) {
                    return Column(
                      children: [
                        ErrorBanner(
                          message: localizeAppError(l, serversState.error!.code),
                        ),
                        const SizedBox(height: 8),
                        SecondaryButton(
                          label: l.retry,
                          onPressed: () => unawaited(ref.read(serversStateProvider.notifier).refresh()),
                        ),
                      ],
                    );
                  }
                  final nodes = serversState.nodes;
                  _maybeAutoMeasure(nodes);
                  final filtered = nodes.where((node) {
                    if (_filter == 1 && node.isPro) return false;
                    if (_filter == 2 && !node.isPro) return false;
                    if (node.locked && _filter == 1) return false;
                    if (query.isEmpty) return true;
                    return node.city.toLowerCase().contains(query) ||
                        node.countryName.toLowerCase().contains(query) ||
                        node.nick.toLowerCase().contains(query) ||
                        node.countryCode.toLowerCase().contains(query);
                  }).toList();

                  if (filtered.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(l.serversEmpty, style: TextStyle(fontSize: 12, color: c.textSecondary)),
                      ),
                    );
                  }

                  final countries = <String, Map<String, dynamic>>{};
                  for (final node in filtered) {
                    final key = '${node.countryCode}|${node.countryName}';
                    final country = countries.putIfAbsent(
                      key,
                      () => <String, dynamic>{
                        'code': node.countryCode,
                        'name': node.countryName,
                        'dcs': <int, List<ServerNode>>{},
                      },
                    );
                    final dcs = country['dcs'] as Map<int, List<ServerNode>>;
                    dcs.putIfAbsent(node.dcId, () => <ServerNode>[]).add(node);
                  }

                  final entries = countries.entries.toList();
                  if (latency.sortByLatency) {
                    entries.sort((a, b) {
                      final dcsA = a.value['dcs'] as Map<int, List<ServerNode>>;
                      final dcsB = b.value['dcs'] as Map<int, List<ServerNode>>;
                      int bestRank(Map<int, List<ServerNode>> m) {
                        var best = 3;
                        for (final list in m.values) {
                          final r = latency.dcSortRank(list);
                          if (r < best) best = r;
                        }
                        return best;
                      }

                      int bestRtt(Map<int, List<ServerNode>> m) {
                        var best = 999999;
                        for (final list in m.values) {
                          final r = latency.dcSortRtt(list);
                          if (r < best) best = r;
                        }
                        return best;
                      }

                      final rankCmp = bestRank(dcsA).compareTo(bestRank(dcsB));
                      if (rankCmp != 0) return rankCmp;
                      return bestRtt(dcsA).compareTo(bestRtt(dcsB));
                    });
                  }

                  if (_expandedCountries.isEmpty && entries.isNotEmpty) {
                    _expandedCountries.add(entries.first.key);
                  }

                  return Column(
                    children: [
                      for (final entry in entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: _CountryGroup(
                            countryCode: entry.value['code'] as String,
                            countryName: entry.value['name'] as String,
                            dcs: entry.value['dcs'] as Map<int, List<ServerNode>>,
                            latency: latency,
                            sortByLatency: latency.sortByLatency,
                            expanded: _expandedCountries.contains(entry.key) || query.isNotEmpty,
                            selectedDcId: _staged?.dcId,
                            activeDcId: tunnel.state == TunnelState.connected ||
                                    tunnel.state == TunnelState.switching
                                ? tunnel.node?.dcId
                                : null,
                            onToggle: () => setState(() {
                              if (!_expandedCountries.remove(entry.key)) {
                                _expandedCountries.add(entry.key);
                              }
                            }),
                            onPickDc: (dcId, dcNodes) {
                              if (dcNodes.any((n) => n.locked)) {
                                _snack(l.serverLockedHint);
                                return;
                              }
                              final node = _pickHostForDatacenter(dcNodes);
                              setState(() => _staged = node);
                            },
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        if (_staged != null)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
            decoration: BoxDecoration(
              color: c.shellBg,
              border: Border(top: BorderSide(color: c.borderStrong)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${l.selectedServer}: ${_staged!.city}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
                      ),
                      const SizedBox(height: 1),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          _staged!.hostname,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.5, color: c.textMuted),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                AccentButton(
                  label: tunnel.state == TunnelState.connected ? l.switchServer : l.connectToServer,
                  onPressed: tunnel.isBusy ? null : _connectStaged,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _LatencyPill extends StatelessWidget {
  const _LatencyPill({required this.entry});
  final HostLatencyEntry? entry;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final e = entry;
    if (e == null || e.state == HostLatencyState.untested) {
      return Text(
        '—',
        style: TextStyle(
          fontSize: 10.5,
          color: c.textMuted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }
    if (e.state == HostLatencyState.measuring) {
      return SizedBox(
        width: 11,
        height: 11,
        child: CircularProgressIndicator(strokeWidth: 1.5, color: c.textMuted),
      );
    }
    if (e.state == HostLatencyState.unreachable || e.state == HostLatencyState.authError) {
      return Text(
        l.latencyUnreachable,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: c.danger.withValues(alpha: 0.85)),
      );
    }
    final rtt = e.rttMs ?? 0;
    final color = rtt < 180 ? c.success : (rtt < 400 ? c.warn : c.danger);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        formatLatency(rtt),
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _CountryGroup extends StatelessWidget {
  const _CountryGroup({
    required this.countryCode,
    required this.countryName,
    required this.dcs,
    required this.latency,
    required this.sortByLatency,
    required this.expanded,
    required this.selectedDcId,
    required this.activeDcId,
    required this.onToggle,
    required this.onPickDc,
  });

  final String countryCode;
  final String countryName;
  final Map<int, List<ServerNode>> dcs;
  final LatencyState latency;
  final bool sortByLatency;
  final bool expanded;
  final int? selectedDcId;
  final int? activeDcId;
  final VoidCallback onToggle;
  final void Function(int dcId, List<ServerNode> nodes) onPickDc;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final totalHosts = dcs.values.fold<int>(0, (sum, list) => sum + list.length);
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final dcEntries = dcs.entries.toList();
    if (sortByLatency) {
      dcEntries.sort((a, b) {
        final rankCmp = latency.dcSortRank(a.value).compareTo(latency.dcSortRank(b.value));
        if (rankCmp != 0) return rankCmp;
        return latency.dcSortRtt(a.value).compareTo(latency.dcSortRtt(b.value));
      });
    }
    final bestCountry = latency.countryBestEntry(dcs);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              child: Row(
                children: [
                  CountryBadge(countryCode: countryCode, compact: true),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      countryName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text),
                    ),
                  ),
                  if (bestCountry != null) ...[
                    _LatencyPill(entry: bestCountry),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    '$totalHosts',
                    style: TextStyle(
                      fontSize: 11,
                      color: c.textMuted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
                    child: Icon(Icons.keyboard_arrow_down, size: 17, color: c.textMuted),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(
                    children: [
                      for (final dc in dcEntries)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(9, 0, 9, 7),
                          child: _DatacenterTile(
                            city: dc.value.first.city.isEmpty ? dc.value.first.nick : dc.value.first.city,
                            nick: dc.value.first.nick,
                            hostCount: dc.value.length,
                            health: dc.value.first.health,
                            isPro: dc.value.first.isPro,
                            locked: dc.value.every((n) => n.locked),
                            latencyEntry: latency.dcEntry(dc.value),
                            selected: selectedDcId == dc.key,
                            active: activeDcId == dc.key,
                            onTap: () => onPickDc(dc.key, dc.value),
                          ),
                        ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _DatacenterTile extends StatelessWidget {
  const _DatacenterTile({
    required this.city,
    required this.nick,
    required this.hostCount,
    required this.health,
    required this.isPro,
    required this.locked,
    required this.latencyEntry,
    required this.selected,
    required this.active,
    required this.onTap,
  });

  final String city;
  final String nick;
  final int hostCount;
  final int health;
  final bool isPro;
  final bool locked;
  final HostLatencyEntry? latencyEntry;
  final bool selected;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.accentDim : c.surfaceInset,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.accentGlow : c.border),
        ),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: health > 0 ? c.success : c.textMuted,
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          city,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
                        ),
                      ),
                      if (active) ...[
                        const SizedBox(width: 5),
                        Icon(Icons.check_circle, size: 13, color: c.accent),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '$nick · ${l.hostsCount(hostCount)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: c.textMuted),
                  ),
                ],
              ),
            ),
            if (!locked) ...[
              _LatencyPill(entry: latencyEntry),
              const SizedBox(width: 7),
            ],
            if (isPro)
              StatusBadge(
                text: l.serverProTag,
                foreground: c.warn,
                background: c.warnDim,
              )
            else
              StatusBadge(
                text: l.serverFreeTag,
                foreground: c.accent,
                background: c.accentDim,
              ),
            if (locked) ...[
              const SizedBox(width: 6),
              Icon(Icons.lock_outline, size: 14, color: c.textMuted),
            ],
          ],
        ),
      ),
    );
  }
}
