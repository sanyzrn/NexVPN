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
import '../../state/catalog.dart';
import '../../state/providers.dart';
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
  final Set<String> _expandedCountries = <String>{};
  bool _userToggledExpansion = false;
  ServerNode? _staged;
  bool _bestBusy = false;
  bool _refreshingAndPinging = false;
  bool _autoSwept = false;
  bool _favoritesOnly = false;
  List<ServerNode>? _otherSwept;
  final _order = <int, int>{};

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
    final latency = ref.read(combinedLatencyProvider).byHost;
    final ordered = orderSiblingsByLatency(dcNodes, latency);
    if (ordered.isNotEmpty) {
      final top = ordered.first;
      if (latency[top.hostname]?.isFresh() == true && latency[top.hostname]?.state == HostLatencyState.reachable) {
        return top;
      }
    }
    final hosts = <ServerHost>[
      for (final n in dcNodes) ServerHost(hostname: n.hostname, weight: n.weight, health: n.health),
    ];
    final picked = selectWeightedHost(hosts, random: Random());
    return dcNodes.firstWhere((n) => n.hostname == picked.hostname, orElse: () => dcNodes.first);
  }

  /// Resolves the live fastest unlocked datacenter right now from measured
  /// latency entries (or returns null when none has been confirmed reachable yet).
  _BestLocationSnapshot _resolveBestLocation(
    List<ServerNode> unlockedNodes,
    LatencyState latency,
  ) {
    if (unlockedNodes.isEmpty) {
      return const _BestLocationSnapshot();
    }
    final byDc = <int, List<ServerNode>>{};
    for (final n in unlockedNodes) {
      byDc.putIfAbsent(n.dcId, () => <ServerNode>[]).add(n);
    }

    ServerNode? bestNode;
    HostLatencyEntry? bestEntry;
    var anyUnreachable = false;
    var anyUntested = false;

    for (final group in byDc.values) {
      final entry = latency.dcEntry(group);
      if (entry == null || entry.state == HostLatencyState.untested) {
        anyUntested = true;
        continue;
      }
      if (entry.state == HostLatencyState.reachable && entry.rttMs != null) {
        final candidate = orderSiblingsByLatency(group, latency.byHost).first;
        if (bestEntry == null ||
            entry.rttMs! < bestEntry.rttMs! ||
            (entry.rttMs == bestEntry.rttMs &&
                candidate.health > (bestNode?.health ?? -1))) {
          bestEntry = entry;
          bestNode = candidate;
        }
      } else if (entry.state == HostLatencyState.unreachable ||
          entry.state == HostLatencyState.authError) {
        anyUnreachable = true;
      }
    }

    return _BestLocationSnapshot(
      node: bestNode,
      entry: bestEntry,
      allMeasuredUnreachable:
          bestNode == null && !latency.sweeping && !anyUntested && anyUnreachable,
    );
  }

  /// Single unified Refresh + Ping action: refreshes the server list
  /// non-destructively (preserving cached servers on failure) and immediately
  /// measures latency across all unlocked datacenters. Tapping during a sweep
  /// stops the sweep cleanly.
  Future<void> _onRefreshOrStop() async {
    final latency = ref.read(combinedLatencyProvider);
    final latencyNotifier = ref.read(latencyProvider.notifier);
    if (latency.sweeping) {
      latencyNotifier.cancelSweep();
      ref.read(otherLatencyProvider.notifier).cancelSweep();
      return;
    }
    if (_refreshingAndPinging || ref.read(serversStateProvider).isRefreshing) {
      return;
    }
    setState(() => _refreshingAndPinging = true);
    try {
      final results = await Future.wait([
        ref.read(serversStateProvider.notifier).refresh(),
        ref.read(otherServersProvider.notifier).refresh(),
      ]);
      if (!mounted) return;
      final updated = results.first;
      _otherSwept = ref.read(otherServersProvider).nodes;
      unawaited(ref.read(otherLatencyProvider.notifier).measureDatacenters(results.last, force: true));
      if (!mounted) return;
      final nodes = updated.isNotEmpty ? updated : ref.read(serversStateProvider).nodes;
      if (nodes.isNotEmpty) {
        _autoSwept = true;
        unawaited(latencyNotifier.measureDatacenters(nodes, force: true));
      }
    } finally {
      if (mounted) {
        setState(() => _refreshingAndPinging = false);
      }
    }
  }

  Future<void> _useBestLocation(ServerNode? displayed) async {
    if (_bestBusy) return;
    final l = AppLocalizations.of(context);
    if (ref.read(catalogProvider).isEmpty) return;
    setState(() => _bestBusy = true);
    try {
      final tunnel = ref.read(tunnelProvider.notifier);
      final match = ref.read(catalogProvider).where((e) => e.id == displayed?.dcId &&
          e.node.hostname == displayed?.hostname && e.node.port == displayed?.port).firstOrNull;
      final ok = match != null
          ? await tunnel.connectEntry(match)
          : !_favoritesOnly && await tunnel.connectAutopilot();
      if (!mounted) return;
      final result = ref.read(tunnelProvider);
      if (ok && result.error == null) {
        setState(() => _staged = null);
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
    final entry = ref.read(catalogProvider).where((e) => e.id == staged.dcId &&
        e.node.hostname == staged.hostname && e.node.port == staged.port).firstOrNull;
    if (entry == null) return;
    final success = await ref.read(tunnelProvider.notifier).connectEntry(entry);
    if (!mounted) return;
    final result = ref.read(tunnelProvider);
    if (success && result.state == TunnelState.connected && result.error == null) {
      setState(() => _staged = null);
      widget.onConnected();
    } else if (result.error != null) {
      _snack(localizeAppError(l, result.error!.code));
    }
  }

  void _maybeAutoMeasure(List<ServerNode> nodes, ServersState serversState) {
    if (_autoSwept || nodes.isEmpty || serversState.isLoading) return;
    final tunnel = ref.read(tunnelProvider);
    if (tunnel.isBusy) return;
    if (ref.read(latencyProvider).sweeping) return;
    _autoSwept = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(nodes,ref.read(serversStateProvider).nodes)) return;
      unawaited(ref.read(latencyProvider.notifier).measureDatacenters(nodes));
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      authProvider.select((s) => s.session?.accountKey),
      (prev, next) {
        if (prev != next) {
          setState(() {
            _autoSwept = false;
            _staged = null;
            _expandedCountries.clear();
            _order.clear();
            _userToggledExpansion = false;
          });
        }
      },
    );

    final l = AppLocalizations.of(context);
    final c = context.colors;
    final session = ref.watch(authProvider.select((s) => s.session));
    final otherSession = ref.watch(otherAuthProvider).session;
    if (session == null && otherSession == null) {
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
    final other = ref.watch(otherServersProvider);
    final catalogEntries = ref.watch(catalogProvider);
    final favorites = ref.watch(favoritesProvider);
    final latency = ref.watch(combinedLatencyProvider);
    if (!identical(_otherSwept, other.nodes) && other.nodes.isNotEmpty && !tunnel.isBusy && !_refreshingAndPinging) {
      _otherSwept = other.nodes;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(other.nodes, ref.read(otherServersProvider).nodes)) {
          unawaited(ref.read(otherLatencyProvider.notifier).measureDatacenters(other.nodes));
        }
      });
    }
    final query = _searchController.text.trim().toLowerCase();

    // Only show servers unlocked for this account (Free sees its ~15 allowed
    // locations; Pro sees all unlocked locations — no redundant filter tabs).
    final unlockedNodes = [for (final e in catalogEntries)
      if (!_favoritesOnly || favorites.contains(e.favoriteKey)) e.display];
    final active = ref.watch(vpnProviderProvider).providerId;
    final activeDcId = tunnel.state == TunnelState.connected ||
            tunnel.state == TunnelState.switching ||
            tunnel.state == TunnelState.reconnecting
        ? (tunnel.node == null ? null : locationId(active,tunnel.node!.dcId))
        : null;

    // Clear stale staged node if it no longer exists in the unlocked list.
    final staged = (_staged != null && unlockedNodes.any((n) => n.dcId == _staged!.dcId && n.hostname == _staged!.hostname))
        ? _staged
        : null;

    final bestLocation = _resolveBestLocation(unlockedNodes, latency);
    final isBestActive = bestLocation.node != null &&
        activeDcId == bestLocation.node!.dcId &&
        tunnel.state == TunnelState.connected;

    final filtered = query.isEmpty
        ? unlockedNodes
        : unlockedNodes
            .where((node) =>
                node.city.toLowerCase().contains(query) ||
                node.countryName.toLowerCase().contains(query) ||
                node.nick.toLowerCase().contains(query) ||
                node.countryCode.toLowerCase().contains(query))
            .toList(growable: false);
    final shownDcCount = filtered.map((n) => n.dcId).toSet().length;

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l.serversTitle,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: _favoritesOnly ? 'Show all servers' : 'Favorites',
                    isSelected: _favoritesOnly,
                    selectedIcon: const Icon(Icons.star_rounded),
                    icon: const Icon(Icons.star_border_rounded),
                    onPressed: () => setState(() => _favoritesOnly = !_favoritesOnly),
                  ),
                  _RefreshPingButton(
                    isRefreshing: serversState.isRefreshing || _refreshingAndPinging,
                    isSweeping: latency.sweeping,
                    completed: latency.completed,
                    total: latency.total,
                    onTap: _onRefreshOrStop,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _BestLocationCard(
                snapshot: bestLocation,
                isActive: isBestActive,
                isSweeping: latency.sweeping,
                isBusy: _bestBusy,
                onTap: isBestActive ? widget.onConnected : () => _useBestLocation(bestLocation.node),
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
              const SizedBox(height: 9),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      shownDcCount > 0 ? l.locationsCount(shownDcCount) : '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.textMuted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 152,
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
              const SizedBox(height: 9),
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
                        onPressed: serversState.isRefreshing || _refreshingAndPinging
                            ? null
                            : _onRefreshOrStop,
                        child: Text(l.retry, style: TextStyle(fontSize: 11, color: c.accent)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Builder(
                builder: (context) {
                  if ((serversState.isLoading || other.isLoading) && catalogEntries.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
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
                  if (catalogEntries.isEmpty && serversState.error != null) {
                    return Column(
                      children: [
                        ErrorBanner(
                          message: localizeAppError(l, serversState.error!.code),
                        ),
                        const SizedBox(height: 8),
                        SecondaryButton(
                          label: l.retry,
                          onPressed: _onRefreshOrStop,
                        ),
                      ],
                    );
                  }
                  _maybeAutoMeasure(serversState.nodes, serversState);

                  if (filtered.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(l.serversEmpty, style: TextStyle(fontSize: 12, color: c.textSecondary)),
                      ),
                    );
                  }

                  final countries = <String, _CountryBucket>{};
                  for (final node in filtered) {
                    final key = '${node.countryCode}|${node.countryName}';
                    final bucket = countries.putIfAbsent(
                      key,
                      () => _CountryBucket(
                        code: node.countryCode,
                        name: node.countryName,
                      ),
                    );
                    bucket.dcs.putIfAbsent(node.dcId, () => <ServerNode>[]).add(node);
                  }

                  final entries = countries.entries.toList();
                  if (latency.sortByLatency) {
                    final rows = [for (final bucket in countries.values) ...bucket.dcs.entries];
                    final times = {for (final row in rows) row.key: latency.dcSortRtt(row.value)};
                    // Keep the user's scroll target stable during streamed probe batches.
                    rows.sort((a, b) {
                      if (latency.sweeping && _order.isNotEmpty) {
                        final prior = (_order[a.key] ?? 999999).compareTo(_order[b.key] ?? 999999);
                        if (prior != 0) return prior;
                      }
                      final byTime = times[a.key]!.compareTo(times[b.key]!);
                      return byTime != 0 ? byTime : a.key.compareTo(b.key);
                    });
                    if (!latency.sweeping || _order.isEmpty) {
                      _order.clear();
                      for (final row in rows) {
                        _order[row.key] = _order.length;
                      }
                    }
                    return Column(
                      children: [
                        for (final row in rows)
                          Padding(
                            key: ValueKey('latency-dc-${row.key}'),
                            padding: const EdgeInsets.only(bottom: 7),
                            child: _DatacenterTile(
                              location: row.key,
                              countryCode: row.value.first.countryCode,
                              city: row.value.first.city.isEmpty ? row.value.first.nick : row.value.first.city,
                              nick: row.value.first.nick.isEmpty ? 'DC ${row.key}' : row.value.first.nick,
                              hostCount: row.value.length,
                              health: row.value.first.health,
                              latencyEntry: latency.dcEntry(row.value),
                              selected: staged?.dcId == row.key,
                              active: activeDcId == row.key,
                              onTap: () => setState(() {
                                _staged = activeDcId == row.key ? null : _pickHostForDatacenter(row.value);
                              }),
                            ),
                          ),
                      ],
                    );
                  }

                  final defaultExpandedKey =
                      !_userToggledExpansion && entries.isNotEmpty ? entries.first.key : null;

                  return Column(
                    children: [
                      for (final entry in entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: _CountryGroup(
                            countryCode: entry.value.code,
                            countryName: entry.value.name,
                            dcs: entry.value.dcs,
                            latency: latency,
                            expanded: query.isNotEmpty ||
                                _expandedCountries.contains(entry.key) ||
                                entry.key == defaultExpandedKey,
                            selectedDcId: staged?.dcId,
                            activeDcId: activeDcId,
                            onToggle: () => setState(() {
                              if (!_userToggledExpansion) {
                                _userToggledExpansion = true;
                                if (defaultExpandedKey != null) {
                                  _expandedCountries.add(defaultExpandedKey);
                                }
                              }
                              if (!_expandedCountries.remove(entry.key)) {
                                _expandedCountries.add(entry.key);
                              }
                            }),
                            onPickDc: (dcId, dcNodes) {
                              if (activeDcId == dcId && tunnel.state == TunnelState.connected) {
                                setState(() => _staged = null);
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
        if (staged != null)
          _StagedServerDock(
            node: staged,
            latencyEntry: latency.byHost[staged.hostname],
            isConnected: tunnel.state == TunnelState.connected,
            isBusy: tunnel.isBusy,
            onConnect: _connectStaged,
            onDismiss: () => setState(() => _staged = null),
          ),
      ],
    );
  }
}

class _CountryBucket {
  _CountryBucket({required this.code, required this.name});
  final String code;
  final String name;
  final Map<int, List<ServerNode>> dcs = <int, List<ServerNode>>{};
}

class _BestLocationSnapshot {
  const _BestLocationSnapshot({
    this.node,
    this.entry,
    this.allMeasuredUnreachable = false,
  });

  final ServerNode? node;
  final HostLatencyEntry? entry;
  final bool allMeasuredUnreachable;
}

/// Unified Refresh + Ping pill with embedded progress bar while sweeping.
class _RefreshPingButton extends StatelessWidget {
  const _RefreshPingButton({
    required this.isRefreshing,
    required this.isSweeping,
    required this.completed,
    required this.total,
    required this.onTap,
  });

  final bool isRefreshing;
  final bool isSweeping;
  final int completed;
  final int total;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final progress = (isSweeping && total > 0) ? (completed / total).clamp(0.0, 1.0) : 0.0;
    final label = isSweeping
        ? '$completed/$total'
        : (isRefreshing ? l.updatingServers : l.refreshServers);
    final fg = isSweeping ? c.accent : c.text;
    final borderColor = isSweeping ? c.accent.withValues(alpha: 0.45) : c.borderStrong;

    return Tooltip(
      message: isSweeping ? l.stopMeasuring : '${l.refreshServers} & ${l.measureLatency}',
      child: Material(
        color: isSweeping ? c.accentDim : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('refreshAndPingButton'),
          onTap: isRefreshing && !isSweeping ? null : onTap,
          child: SizedBox(
            height: 32,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (isSweeping && progress > 0)
                  Positioned.fill(
                    child: FractionallySizedBox(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: progress,
                      child: Container(color: c.accent.withValues(alpha: 0.14)),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isRefreshing && !isSweeping)
                        SizedBox(
                          width: 12.5,
                          height: 12.5,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: c.accent,
                          ),
                        )
                      else
                        Icon(
                          isSweeping ? Icons.close_rounded : Icons.sync_rounded,
                          size: 14.5,
                          color: isSweeping ? c.accent : c.textSecondary,
                        ),
                      const SizedBox(width: 5.5),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: fg,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Live Best Location card showing the fastest unlocked server name and RTT.
class _BestLocationCard extends StatelessWidget {
  const _BestLocationCard({
    required this.snapshot,
    required this.isActive,
    required this.isSweeping,
    required this.isBusy,
    required this.onTap,
  });

  final _BestLocationSnapshot snapshot;
  final bool isActive;
  final bool isSweeping;
  final bool isBusy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final best = snapshot.node;
    final rtt = snapshot.entry?.rttMs;
    final subtitle = best != null
        ? '${best.countryName} · ${best.city.isEmpty ? best.nick : best.city}'
        : (isSweeping
            ? l.bestLocationMeasuring
            : (snapshot.allMeasuredUnreachable
                ? l.bestLocationUnreachable
                : l.bestLocationSubtitle));

    final rttColor = rtt == null
        ? c.textSecondary
        : (rtt < 180 ? c.success : (rtt < 400 ? c.warn : c.danger));
    final rttBg = rtt == null
        ? c.surfaceMuted
        : (rtt < 180 ? c.successDim : (rtt < 400 ? c.warnDim : c.dangerDim));

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('bestLocationCard'),
        borderRadius: BorderRadius.circular(13),
        onTap: isBusy ? null : onTap,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            gradient: LinearGradient(
              begin: AlignmentDirectional.topStart,
              end: AlignmentDirectional.bottomEnd,
              colors: [
                c.accentDim,
                c.surface,
              ],
            ),
            border: Border.all(color: c.accent.withValues(alpha: 0.32)),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.accent.withValues(alpha: 0.28)),
                ),
                child: best != null
                    ? CountryBadge(countryCode: best.countryCode, compact: true)
                    : Icon(Icons.auto_awesome_rounded, size: 17, color: c.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            l.bestLocation,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: c.text,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: (isActive ? c.success : c.accent).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            isActive ? l.activeTag : l.bestLocationAutoTag,
                            style: TextStyle(
                              fontSize: 8.8,
                              fontWeight: FontWeight.w700,
                              letterSpacing: isActive ? 0.2 : 0.45,
                              color: isActive ? c.success : c.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: best != null ? FontWeight.w500 : FontWeight.w400,
                        color: snapshot.allMeasuredUnreachable ? c.danger : c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isBusy || (best == null && isSweeping))
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                )
              else ...[
                if (rtt != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3),
                    decoration: BoxDecoration(
                      color: rttBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        formatLatency(rtt),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: rttColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                ],
                Icon(Icons.chevron_right_rounded, size: 18, color: c.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StagedServerDock extends StatelessWidget {
  const _StagedServerDock({
    required this.node,
    required this.latencyEntry,
    required this.isConnected,
    required this.isBusy,
    required this.onConnect,
    required this.onDismiss,
  });

  final ServerNode node;
  final HostLatencyEntry? latencyEntry;
  final bool isConnected;
  final bool isBusy;
  final VoidCallback onConnect;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final sub = node.nick.isNotEmpty
        ? '${node.countryName} · ${node.nick}'
        : node.countryName;
    final hasReachableRtt = latencyEntry?.state == HostLatencyState.reachable &&
        latencyEntry?.rttMs != null;
    final rtt = latencyEntry?.rttMs ?? 0;
    final rttColor = rtt < 180 ? c.success : (rtt < 400 ? c.warn : c.danger);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
      decoration: BoxDecoration(
        color: c.shellBg,
        border: Border(top: BorderSide(color: c.borderStrong)),
      ),
      child: Row(
        children: [
          CountryBadge(countryCode: node.countryCode, compact: true),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  node.city.isEmpty ? node.nick : node.city,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.text),
                ),
                const SizedBox(height: 1),
                Text.rich(
                  TextSpan(
                    style: TextStyle(fontSize: 10.5, color: c.textMuted),
                    children: [
                      TextSpan(text: sub),
                      if (hasReachableRtt) ...[
                        const TextSpan(text: ' · '),
                        TextSpan(
                          text: formatLatency(rtt),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: rttColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: l.cancel,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: EdgeInsets.zero,
            onPressed: onDismiss,
            icon: Icon(Icons.close_rounded, size: 16, color: c.textMuted),
          ),
          const SizedBox(width: 4),
          AccentButton(
            label: isConnected ? l.switchServer : l.connectToServer,
            onPressed: isBusy ? null : onConnect,
          ),
        ],
      ),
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
  final bool expanded;
  final int? selectedDcId;
  final int? activeDcId;
  final VoidCallback onToggle;
  final void Function(int dcId, List<ServerNode> nodes) onPickDc;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final dcEntries = dcs.entries.toList();
    final bestCountry = latency.countryBestEntry(dcs);
    final hasActive = activeDcId != null && dcs.containsKey(activeDcId);

    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: hasActive ? c.success.withValues(alpha: 0.38) : c.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
              child: Row(
                children: [
                  CountryBadge(countryCode: countryCode, compact: true),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                countryName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text),
                              ),
                            ),
                            if (hasActive && !expanded) ...[
                              const SizedBox(width: 6),
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: c.success,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (dcEntries.length > 1)
                          Text(
                            l.citiesCount(dcEntries.length),
                            style: TextStyle(fontSize: 10, color: c.textMuted),
                          ),
                      ],
                    ),
                  ),
                  if (bestCountry != null) ...[
                    _LatencyPill(entry: bestCountry),
                    const SizedBox(width: 6),
                  ],
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
                    child: Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: c.textMuted),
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
                            location: dc.key,
                            city: dc.value.first.city.isEmpty ? dc.value.first.nick : dc.value.first.city,
                            nick: dc.value.first.nick,
                            hostCount: dc.value.length,
                            health: dc.value.first.health,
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
  final int location;
  const _DatacenterTile({
    required this.location,
    this.countryCode,
    required this.city,
    required this.nick,
    required this.hostCount,
    required this.health,
    required this.latencyEntry,
    required this.selected,
    required this.active,
    required this.onTap,
  });

  final String? countryCode;
  final String city;
  final String nick;
  final int hostCount;
  final int health;
  final HostLatencyEntry? latencyEntry;
  final bool selected;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;

    final bgColor = active
        ? c.successDim.withValues(alpha: 0.65)
        : (selected ? c.accentDim : c.surfaceInset);
    final borderColor = active
        ? c.success.withValues(alpha: 0.45)
        : (selected ? c.accent.withValues(alpha: 0.48) : c.border);

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8.5),
          child: Row(
            children: [
              if (countryCode != null)
                CountryBadge(countryCode: countryCode, compact: true)
              else
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active
                      ? c.success
                      : (health > 0 ? c.success.withValues(alpha: 0.65) : c.textMuted),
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
                            style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w600, color: c.text),
                          ),
                        ),
                        if (active) ...[
                          const SizedBox(width: 5),
                          Icon(Icons.check_circle_rounded, size: 13.5, color: c.success),
                        ],
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      nick.isNotEmpty
                          ? '$nick · ${l.hostsCount(hostCount)}'
                          : l.hostsCount(hostCount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.textMuted),
                    ),
                  ],
                ),
              ),
              _LatencyPill(entry: latencyEntry),
              Consumer(builder: (context, ref, _) {
                final entry = ref.watch(catalogProvider).where((e) => e.id == location).firstOrNull;
                if (entry == null) return const SizedBox.shrink();
                final saved = ref.watch(favoritesProvider).contains(entry.favoriteKey);
                return IconButton(
                  tooltip: saved ? 'Remove favorite' : 'Add favorite',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(saved ? Icons.star_rounded : Icons.star_border_rounded, size: 19,
                      color: saved ? c.accent : c.textMuted),
                  onPressed: () => ref.read(favoritesProvider.notifier).toggle(entry.favoriteKey),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}
