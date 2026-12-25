import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/app_error.dart';
import '../../core/domain/connection_state.dart';
import '../../core/domain/server_node.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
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
      final best = await ref.read(vpnProviderProvider).fetchBestLocation(session);
      List<ServerNode> servers;
      try {
        servers = await ref.read(serversProvider.future);
      } catch (_) {
        servers = const <ServerNode>[];
      }
      ServerNode? node;
      if (best != null) {
        for (final candidate in servers) {
          if (candidate.hostname == best.hostname && !candidate.locked) {
            node = candidate;
            break;
          }
        }
        node ??= ServerNode(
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
      } else {
        final unlocked = servers.where((n) => !n.locked).toList();
        if (unlocked.isNotEmpty) node = unlocked.first;
      }
      if (!mounted) return;
      if (node == null) {
        _snack(l.errorServerUnavailable);
        return;
      }
      final siblings = servers.where((s) => s.dcId == node!.dcId).toList(growable: false);
      await ref.read(tunnelProvider.notifier).connect(node, siblings: siblings);
      if (!mounted) return;
      final result = ref.read(tunnelProvider);
      if (result.state == TunnelState.connected) {
        widget.onConnected();
      } else if (result.error != null) {
        _snack(localizeAppError(l, result.error!.code));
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
    final servers = ref.read(serversProvider).asData?.value ?? const <ServerNode>[];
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
    final serversAsync = ref.watch(serversProvider);
    final tunnel = ref.watch(tunnelProvider);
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
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: c.text),
                    ),
                  ),
                  SecondaryButton(
                    label: l.retry,
                    icon: Icons.refresh,
                    onPressed: () {
                      ref.read(loggerProvider).info('refresh server list');
                      ref.invalidate(serversProvider);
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
              Segmented<int>(
                items: [
                  SegItem(0, l.filterAll),
                  SegItem(1, l.filterFree),
                  SegItem(2, l.filterPro),
                ],
                selected: _filter,
                onChanged: (value) => setState(() => _filter = value),
              ),
              const SizedBox(height: 10),
              serversAsync.when(
                loading: () => Padding(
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
                ),
                error: (err, _) => Column(
                  children: [
                    ErrorBanner(
                      message: err is AppError ? localizeAppError(l, err.code) : l.serversError,
                    ),
                    const SizedBox(height: 8),
                    SecondaryButton(
                      label: l.retry,
                      onPressed: () => ref.invalidate(serversProvider),
                    ),
                  ],
                ),
                data: (nodes) {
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

                  if (_expandedCountries.isEmpty && countries.isNotEmpty) {
                    _expandedCountries.add(countries.keys.first);
                  }

                  return Column(
                    children: [
                      for (final entry in countries.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: _CountryGroup(
                            countryCode: entry.value['code'] as String,
                            countryName: entry.value['name'] as String,
                            dcs: entry.value['dcs'] as Map<int, List<ServerNode>>,
                            expanded: _expandedCountries.contains(entry.key) || query.isNotEmpty,
                            selectedDcId: _staged?.dcId,
                            activeDcId: tunnel.state == TunnelState.connected || tunnel.state == TunnelState.switching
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

class _CountryGroup extends StatelessWidget {
  const _CountryGroup({
    required this.countryCode,
    required this.countryName,
    required this.dcs,
    required this.expanded,
    required this.selectedDcId,
    required this.activeDcId,
    required this.onToggle,
    required this.onPickDc,
  });

  final String countryCode;
  final String countryName;
  final Map<int, List<ServerNode>> dcs;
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
                      for (final dc in dcs.entries)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(9, 0, 9, 7),
                          child: _DatacenterTile(
                            city: dc.value.first.city.isEmpty ? dc.value.first.nick : dc.value.first.city,
                            nick: dc.value.first.nick,
                            hostCount: dc.value.length,
                            health: dc.value.first.health,
                            isPro: dc.value.first.isPro,
                            locked: dc.value.every((n) => n.locked),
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
                color: health > 0 ? c.accent : c.textMuted,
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
