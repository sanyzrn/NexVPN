import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
import '../../state/settings_controller.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

class SettingsView extends ConsumerWidget {
  const SettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final auth = ref.watch(authProvider);
    final settings = ref.watch(settingsProvider);
    final logger = ref.watch(loggerProvider);
    final versionAsync = ref.watch(appVersionProvider);
    final session = auth.session;

    final themeSummary = switch (settings.themeMode) {
      ThemeMode.light => l.themeLight,
      ThemeMode.dark => l.themeDark,
      ThemeMode.system => l.themeSystem,
    };
    final langSummary =
        settings.locale.languageCode == 'fa' ? l.languagePersian : l.languageEnglish;
    final versionText = versionAsync.asData?.value ?? '0.1.0';

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      children: [
        Text(
          l.settingsTitle,
          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: c.text),
        ),
        const SizedBox(height: 10),
        if (session != null) ...[
          AppCard(
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.accentDim,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.accentGlow),
                      ),
                      child: Text(
                        session.username.isEmpty ? '?' : session.username.substring(0, 1).toUpperCase(),
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.accent),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    session.username,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              StatusBadge(
                                text: session.isPremium ? l.planPro : l.planFree,
                                foreground: session.isPremium ? c.accent : c.textSecondary,
                                background: session.isPremium ? c.accentDim : c.surfaceMuted,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l.sessionSecured,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: c.textMuted),
                          ),
                        ],
                      ),
                    ),
                    StatusBadge(
                      text: session.isActive ? l.accountStatusActive : l.accountStatusExpired,
                      foreground: session.isActive ? c.accent : c.warn,
                      background: session.isActive ? c.accentDim : c.warnDim,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Divider(color: c.border, height: 1),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SectionLabel(l.dataUsed),
                          const SizedBox(height: 2),
                          Text(
                            session.isUnlimited
                                ? l.unlimited
                                : l.quotaOf(
                                    '\u2066${formatBytes(session.trafficUsed)}\u2069',
                                    '\u2066${formatBytes(session.trafficMax)}\u2069',
                                  ),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.text,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SecondaryButton(
                      label: l.signOut,
                      icon: Icons.logout,
                      onPressed: () => ref.read(authProvider.notifier).signOut(),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        CompactExpansion(
          icon: Icons.palette_outlined,
          title: l.appearance,
          subtitle: '$themeSummary · $langSummary',
          initiallyOpen: true,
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
              const SizedBox(height: 10),
              Text(l.language, style: TextStyle(fontSize: 11, color: c.textSecondary)),
              const SizedBox(height: 5),
              Segmented<String>(
                items: [
                  SegItem('en', l.languageEnglish),
                  SegItem('fa', l.languagePersian),
                ],
                selected: settings.locale.languageCode,
                onChanged: (code) => ref.read(settingsProvider.notifier).setLanguage(code),
              ),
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
              Text(
                l.versionLabel(versionText),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
              ),
              const SizedBox(height: 4),
              Text(l.licenseLabel, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
              const SizedBox(height: 4),
              Text(l.unofficialNote, style: TextStyle(fontSize: 11, color: c.textMuted)),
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
