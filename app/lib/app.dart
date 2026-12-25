import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/auth/sign_in_screen.dart';
import 'features/shell/app_shell.dart';
import 'l10n/generated/app_localizations.dart';
import 'state/auth_controller.dart';
import 'state/settings_controller.dart';
import 'theme/app_theme.dart';
import 'widgets/window_chrome.dart';

class NexVpnApp extends ConsumerWidget {
  const NexVpnApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: settings.themeMode,
      themeAnimationDuration: const Duration(milliseconds: 220),
      themeAnimationCurve: Curves.easeOutCubic,
      locale: settings.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: const RootGate(),
    );
  }
}

class RootGate extends ConsumerWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final c = context.colors;
    if (auth.restoring) {
      return Scaffold(
        backgroundColor: c.shellBg,
        body: SafeArea(
          child: Column(
            children: [
              WindowChromeBar(
                onThemeTap: () => ref
                    .read(settingsProvider.notifier)
                    .toggleTheme(MediaQuery.platformBrightnessOf(context)),
              ),
              Expanded(
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return auth.session == null ? const SignInScreen() : const AppShell();
  }
}
