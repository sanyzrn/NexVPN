import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/singbox_config_builder.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
import '../../state/settings_controller.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';
import '../../widgets/window_chrome.dart';
import '../auth/account_panel.dart';
import '../home/connection_controls.dart';
import 'update_panel.dart';

class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key, this.expandAccountSignal = 0});

  final int expandAccountSignal;

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final auth = ref.watch(authProvider);
    final settings = ref.watch(settingsProvider);
    final metadata = ref.watch(vpnProviderProvider).metadata;
    final logger = ref.watch(loggerProvider);
    final versionAsync = ref.watch(appVersionProvider);
    final session = auth.session;

    final themeSummary = switch (settings.themeMode) {
      ThemeMode.light => l.themeLight,
      ThemeMode.dark => l.themeDark,
      ThemeMode.system => l.themeSystem,
    };
    final versionText = versionAsync.asData?.value ?? '0.2.3';

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      children: [
        Text(
          l.settingsTitle,
          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: c.text),
        ),
        const SizedBox(height: 10),
        if (session != null) ...[
          const AppCard(child: AccountPanel()),
          const SizedBox(height: 8),
        ] else ...[
          CompactExpansion(
            key: ValueKey<int>(widget.expandAccountSignal),
            icon: Icons.person_outline,
            title: l.accountSection,
            subtitle: auth.restoring ? l.restoringSession : l.signedOutLabel,
            initiallyOpen: true,
            child: const AccountPanel(),
          ),
          const SizedBox(height: 8),
        ],
        CompactExpansion(
          icon: Icons.tune_rounded,
          title: l.connectionSection,
          subtitle: '${metadata.supportsPortSelection ? (settings.proxyPortMode == ProxyPortMode.auto ? l.proxyPortAuto : settings.proxyPortMode.primaryPort) : '${ref.read(vpnProviderProvider).defaultPort}'} · ${settings.autoSwitchEnabled ? l.autoSwitchActiveBadge(settings.autoSwitchIntervalSeconds) : l.autoSwitchOff}',
          child: const ConnectionControls(),
        ),
        const SizedBox(height: 8),
        CompactExpansion(
          key: ValueKey<String>('appearance-${session != null}'),
          icon: Icons.palette_outlined,
          title: l.appearance,
          subtitle: themeSummary,
          initiallyOpen: session != null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.theme, style: TextStyle(fontSize: 11, color: c.textSecondary)),
              const SizedBox(height: 5),
              Segmented<ThemeMode>(
                items: [
                  SegItem(ThemeMode.system, l.themeSystem),
                  SegItem(ThemeMode.light, l.themeLight),
                  SegItem(ThemeMode.dark, l.themeDark),
                ],
                selected: settings.themeMode,
                onChanged: (mode) => ref.read(settingsProvider.notifier).setThemeMode(mode),
              ),
              // Language selector is intentionally hidden while English-only.
              // Persian translations and RTL layout code remain retained.
            ],
          ),
        ),
        const SizedBox(height: 8),
        CompactExpansion(
          icon: Icons.terminal_outlined,
          title: l.diagnostics,
          subtitle: l.logsTitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(l.redactedNote, style: TextStyle(fontSize: 10.5, color: c.textMuted))),
                  const SizedBox(width: 8),
                  SecondaryButton(
                    label: l.copyLogs,
                    icon: Icons.copy,
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: logger.export()));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(SnackBar(content: Text(l.logsCopied)));
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                height: 140,
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.shellBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.border),
                ),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ValueListenableBuilder<int>(
                    valueListenable: logger.revision,
                    builder: (context, _, _) {
                      final lines = logger.lines;
                      if (lines.isEmpty) {
                        return Center(
                          child: Text(l.logsEmpty, style: TextStyle(fontSize: 11, color: c.textMuted)),
                        );
                      }
                      return ListView.builder(
                        reverse: true,
                        itemCount: lines.length,
                        itemBuilder: (context, index) {
                          final line = lines[lines.length - 1 - index];
                          final color = line.contains('[ERROR]')
                              ? c.danger
                              : (line.contains('[WARN]') ? c.warn : c.textSecondary);
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              line,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 10,
                                height: 1.32,
                                color: color,
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        CompactExpansion(
          icon: Icons.info_outline,
          title: l.about,
          subtitle: l.versionLabel(versionText),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const NexBrandMark(size: 36),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.appTitle, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
                        Text(l.versionLabel(versionText), style: TextStyle(fontSize: 11, color: c.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(l.licenseLabel, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
              const SizedBox(height: 4),
              Text(l.unofficialNote, style: TextStyle(fontSize: 11, color: c.textMuted)),
              const UpdatePanel(),
              if (Platform.isWindows) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.shield_outlined, size: 14, color: c.warn),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        l.adminHint,
                        style: TextStyle(fontSize: 11, color: c.textSecondary, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
