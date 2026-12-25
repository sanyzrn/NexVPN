import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('SharedPreferences is overridden in main()'),
);

class SettingsState {
  const SettingsState({required this.themeMode, required this.locale});

  final ThemeMode themeMode;
  final Locale locale;
}

class SettingsNotifier extends Notifier<SettingsState> {
  static const _themeKey = 'theme_mode';
  // Retained for future re-enablement of multi-language support.
  // ignore: unused_field
  static const _languageKey = 'language';

  @override
  SettingsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final themeName = prefs.getString(_themeKey) ?? 'system';
    // English-only for now regardless of device locale or stored preference.
    return SettingsState(
      themeMode: _parseTheme(themeName),
      locale: const Locale('en'),
    );
  }

  static ThemeMode _parseTheme(String value) {
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  static String _themeName(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      case ThemeMode.system:
        return 'system';
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_themeKey, _themeName(mode));
    state = SettingsState(themeMode: mode, locale: const Locale('en'));
  }

  Future<void> toggleTheme(Brightness platformBrightness) async {
    final isDark = state.themeMode == ThemeMode.dark ||
        (state.themeMode == ThemeMode.system && platformBrightness == Brightness.dark);
    await setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  /// Kept as a compatibility hook; language selection is currently locked to
  /// English while Persian translations and RTL layout code remain retained.
  Future<void> setLanguage(String languageCode) async {
    state = SettingsState(themeMode: state.themeMode, locale: const Locale('en'));
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, SettingsState>(
  SettingsNotifier.new,
);
