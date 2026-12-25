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

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          l.settingsTitle,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: c.text),
        ),
        const SizedBox(height: 12),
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
                        color: c.surfaceMuted,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.border),
                      ),
                      child: Text(
                        session.username.isEmpty ? '?' : session.username.substring(0, 1).toUpperCase(),
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text),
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
                                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text),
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
                            style: TextStyle(fontSize: 11, color: c.textMuted),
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
                const SizedBox(height: 12),
                Divider(color: c.border, height: 1),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SectionLabel(l.dataUsed),
                          const SizedBox(height: 3),
                          Text(
                            session.isUnlimited
                                ? l.unlimited
                                : l.quotaOf(formatBytes(session.trafficUsed), formatBytes(session.trafficMax)),
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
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
          const SizedBox(height: 10),
        ],
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 2),
              SectionLabel(l.appearance),
              const SizedBox(height: 8),
              Text(l.theme, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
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
              const SizedBox(height: 12),
              Text(l.language, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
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
        const SizedBox(height: 10),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SectionLabel(l.diagnostics),
                  const Spacer(),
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
                  color: c.surfaceInset,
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
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              line,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 10,
                                height: 1.3,
                                color: c.textSecondary,
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(l.redactedNote, style: TextStyle(fontSize: 10.5, color: c.textMuted)),
            ],
          ),
        ),
        const SizedBox(height: 10),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionLabel(l.about),
              const SizedBox(height: 8),
              versionAsync.when(
                data: (version) => Text(
                  l.versionLabel(version),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
                ),
                loading: () => Text(
                  l.versionLabel('0.1.0'),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
                ),
                error: (_, _) => Text(
                  l.versionLabel('0.1.0'),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
                ),
              ),
              const SizedBox(height: 4),
              Text(l.licenseLabel, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
              const SizedBox(height: 4),
              Text(l.unofficialNote, style: TextStyle(fontSize: 11, color: c.textMuted)),
              if (Platform.isWindows) ...[
                const SizedBox(height: 10),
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
