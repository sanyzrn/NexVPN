import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config/singbox_config_builder.dart';
import '../core/domain/provider_metadata.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('SharedPreferences is overridden in main()'),
);

/// Supported Auto-switch check intervals (seconds).
const List<int> kAutoSwitchIntervals = <int>[5, 10, 15, 30, 60];

int normalizeAutoSwitchInterval(int? seconds) {
  if (seconds != null && kAutoSwitchIntervals.contains(seconds)) {
    return seconds;
  }
  return 15;
}

class SettingsState {
  const SettingsState({
    required this.themeMode,
    required this.locale,
    this.proxyPortMode = ProxyPortMode.auto,
    this.autoSwitchEnabled = false,
    this.autoSwitchIntervalSeconds = 15,
    this.provider = VpnProviderId.windscribe,
  });

  final ThemeMode themeMode;
  final Locale locale;
  final ProxyPortMode proxyPortMode;
  final bool autoSwitchEnabled;
  final int autoSwitchIntervalSeconds;
  final VpnProviderId provider;

  SettingsState copyWith({
    ThemeMode? themeMode,
    Locale? locale,
    ProxyPortMode? proxyPortMode,
    bool? autoSwitchEnabled,
    int? autoSwitchIntervalSeconds,
    VpnProviderId? provider,
  }) =>
      SettingsState(
        themeMode: themeMode ?? this.themeMode,
        locale: locale ?? this.locale,
        proxyPortMode: proxyPortMode ?? this.proxyPortMode,
        autoSwitchEnabled: autoSwitchEnabled ?? this.autoSwitchEnabled,
        autoSwitchIntervalSeconds:
            autoSwitchIntervalSeconds ?? this.autoSwitchIntervalSeconds,
        provider: provider ?? this.provider,
      );
}

class SettingsNotifier extends Notifier<SettingsState> {
  static const _themeKey = 'theme_mode';
  static const _proxyPortModeKey = 'proxy_port_mode_v1';
  static const _autoSwitchEnabledKey = 'auto_switch_enabled_v1';
  static const _autoSwitchIntervalKey = 'auto_switch_interval_sec_v1';
  static const _providerKey = 'vpn_provider_v1';
  // Retained for future re-enablement of multi-language support.
  // ignore: unused_field
  static const _languageKey = 'language';

  @override
  SettingsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final themeName = prefs.getString(_themeKey) ?? 'system';
    final portMode = ProxyPortMode.fromStorage(prefs.getString(_proxyPortModeKey));
    final autoSwitchEnabled = prefs.getBool(_autoSwitchEnabledKey) ?? false;
    final autoSwitchInterval =
        normalizeAutoSwitchInterval(prefs.getInt(_autoSwitchIntervalKey));
    final provider = VpnProviderId.fromStorage(prefs.getString(_providerKey));
    // English-only for now regardless of device locale or stored preference.
    return SettingsState(
      themeMode: _parseTheme(themeName),
      locale: const Locale('en'),
      proxyPortMode: portMode,
      autoSwitchEnabled: autoSwitchEnabled,
      autoSwitchIntervalSeconds: autoSwitchInterval,
      provider: provider,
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
    state = state.copyWith(themeMode: mode, locale: const Locale('en'));
  }

  Future<void> toggleTheme(Brightness platformBrightness) async {
    final isDark = state.themeMode == ThemeMode.dark ||
        (state.themeMode == ThemeMode.system && platformBrightness == Brightness.dark);
    await setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  Future<void> setProvider(VpnProviderId provider) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_providerKey, provider.storageId);
    state = state.copyWith(provider: provider);
  }

  Future<void> setProxyPortMode(ProxyPortMode mode) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_proxyPortModeKey, mode.storageValue);
    state = state.copyWith(proxyPortMode: mode);
  }

  Future<void> setAutoSwitchEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setBool(_autoSwitchEnabledKey, enabled);
    state = state.copyWith(autoSwitchEnabled: enabled);
  }

  Future<void> setAutoSwitchIntervalSeconds(int seconds) async {
    final safe = normalizeAutoSwitchInterval(seconds);
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setInt(_autoSwitchIntervalKey, safe);
    state = state.copyWith(autoSwitchIntervalSeconds: safe);
  }

  /// Kept as a compatibility hook; language selection is currently locked to
  /// English while Persian translations and RTL layout code remain retained.
  Future<void> setLanguage(String languageCode) async {
    state = state.copyWith(locale: const Locale('en'));
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, SettingsState>(
  SettingsNotifier.new,
);
