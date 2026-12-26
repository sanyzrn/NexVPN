import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/singbox_config_builder.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/providers.dart';
import '../../state/settings_controller.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

/// Shared connection policy controls (verified HTTPS proxy port + optional
/// Auto-switch interval) used in Settings and the Home details drawer.
class ConnectionControls extends ConsumerWidget {
  const ConnectionControls({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final settings = ref.watch(settingsProvider);
    final metadata = ref.watch(vpnProviderProvider).metadata;
    final notifier = ref.read(settingsProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (metadata.supportsPortSelection) ...[
          Text(
            l.proxyPortLabel,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary),
          ),
          const SizedBox(height: 5),
          Segmented<ProxyPortMode>(
            key: Key(compact ? 'homePortSegmented' : 'settingsPortSegmented'),
            items: [
              SegItem(ProxyPortMode.auto, l.proxyPortAuto),
              const SegItem(ProxyPortMode.port443, '443'),
              const SegItem(ProxyPortMode.port9443, '9443'),
            ],
            selected: settings.proxyPortMode,
            onChanged: notifier.setProxyPortMode,
          ),
          const SizedBox(height: 4),
          Text(
            l.proxyPortHint,
            style: TextStyle(fontSize: 10, color: c.textMuted),
          ),
        ] else ...[
          Text(
            l.proxyPortLabel,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary),
          ),
          const SizedBox(height: 4),
          Text(
            l.firefoxPortHint,
            style: TextStyle(fontSize: 10.5, color: c.textMuted),
          ),
        ],
        SizedBox(height: compact ? 10 : 12),
        Divider(color: c.border, height: 1),
        SizedBox(height: compact ? 8 : 10),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.autoSwitchLabel,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.text),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    l.autoSwitchHint,
                    style: TextStyle(fontSize: 10, color: c.textMuted, height: 1.3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch.adaptive(
              key: Key(compact ? 'homeAutoSwitchToggle' : 'settingsAutoSwitchToggle'),
              value: settings.autoSwitchEnabled,
              activeTrackColor: c.accent,
              onChanged: notifier.setAutoSwitchEnabled,
            ),
          ],
        ),
        AnimatedSize(
          duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: settings.autoSwitchEnabled
              ? Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.autoSwitchIntervalLabel,
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w500, color: c.textSecondary),
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final sec in kAutoSwitchIntervals)
                            _IntervalChip(
                              key: Key('${compact ? 'home' : 'settings'}Interval_$sec'),
                              label: l.secondsShort(sec),
                              selected: settings.autoSwitchIntervalSeconds == sec,
                              onTap: () => notifier.setAutoSwitchIntervalSeconds(sec),
                            ),
                        ],
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _IntervalChip extends StatelessWidget {
  const _IntervalChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? c.accentDim : c.surfaceInset,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? c.accent : c.border,
              width: selected ? 1.2 : 1.0,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? c.accent : c.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}
