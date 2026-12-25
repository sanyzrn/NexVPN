import 'package:flutter/material.dart';

/// Compact "Obsidian Signal & Jade Pulse" palette adapted from
/// NexVPN-Minimal-Compact.html.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.canvasBg,
    required this.shellBg,
    required this.surface,
    required this.surfaceHover,
    required this.surfaceMuted,
    required this.surfaceInset,
    required this.border,
    required this.borderStrong,
    required this.text,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentDim,
    required this.accentGlow,
    required this.accentInk,
    required this.warn,
    required this.warnDim,
    required this.danger,
    required this.dangerDim,
    required this.info,
    required this.infoDim,
    required this.btnPrimaryBg,
    required this.btnPrimaryText,
    required this.orbIdleA,
    required this.orbIdleB,
    required this.orbConnA,
    required this.orbConnB,
    required this.orbWarnA,
    required this.orbWarnB,
  });

  final Color canvasBg;
  final Color shellBg;
  final Color surface;
  final Color surfaceHover;
  final Color surfaceMuted;
  final Color surfaceInset;
  final Color border;
  final Color borderStrong;
  final Color text;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentDim;
  final Color accentGlow;
  final Color accentInk;
  final Color warn;
  final Color warnDim;
  final Color danger;
  final Color dangerDim;
  final Color info;
  final Color infoDim;
  final Color btnPrimaryBg;
  final Color btnPrimaryText;
  final Color orbIdleA;
  final Color orbIdleB;
  final Color orbConnA;
  final Color orbConnB;
  final Color orbWarnA;
  final Color orbWarnB;

  static const dark = AppColors(
    canvasBg: Color(0xFF07080A),
    shellBg: Color(0xFF0E1013),
    surface: Color(0xFF15181C),
    surfaceHover: Color(0xFF1B1F25),
    surfaceMuted: Color(0xFF1E2229),
    surfaceInset: Color(0xFF0A0C0E),
    border: Color(0x16FFFFFF),
    borderStrong: Color(0x2BFFFFFF),
    text: Color(0xFFF3F5F7),
    textSecondary: Color(0xFFA6B0BC),
    textMuted: Color(0xFF7B8594),
    accent: Color(0xFF2EE59D),
    accentDim: Color(0x222EE59D),
    accentGlow: Color(0x472EE59D),
    accentInk: Color(0xFF071911),
    warn: Color(0xFFF4B852),
    warnDim: Color(0x24F4B852),
    danger: Color(0xFFF06482),
    dangerDim: Color(0x24F06482),
    info: Color(0xFF62C2F5),
    infoDim: Color(0x2462C2F5),
    btnPrimaryBg: Color(0xFFF3F5F7),
    btnPrimaryText: Color(0xFF0D0F12),
    orbIdleA: Color(0xFF232830),
    orbIdleB: Color(0xFF13161A),
    orbConnA: Color(0xFF4FF4B2),
    orbConnB: Color(0xFF18B879),
    orbWarnA: Color(0xFFF8CA74),
    orbWarnB: Color(0xFFD98F1E),
  );

  static const light = AppColors(
    canvasBg: Color(0xFFEAECEF),
    shellBg: Color(0xFFFFFFFF),
    surface: Color(0xFFF6F7F9),
    surfaceHover: Color(0xFFEEF0F4),
    surfaceMuted: Color(0xFFE9ECF0),
    surfaceInset: Color(0xFFF1F3F6),
    border: Color(0xFFE4E7EC),
    borderStrong: Color(0xFFC9CFD9),
    text: Color(0xFF111317),
    textSecondary: Color(0xFF4D5665),
    textMuted: Color(0xFF697382),
    accent: Color(0xFF0E9F6E),
    accentDim: Color(0x1C0E9F6E),
    accentGlow: Color(0x3D0E9F6E),
    accentInk: Color(0xFFFFFFFF),
    warn: Color(0xFFB56E08),
    warnDim: Color(0x1FC67A0A),
    danger: Color(0xFFD13557),
    dangerDim: Color(0x1CD63D5E),
    info: Color(0xFF1874B8),
    infoDim: Color(0x1C1D7EC4),
    btnPrimaryBg: Color(0xFF111317),
    btnPrimaryText: Color(0xFFFFFFFF),
    orbIdleA: Color(0xFFFFFFFF),
    orbIdleB: Color(0xFFE9ECF1),
    orbConnA: Color(0xFF25C98D),
    orbConnB: Color(0xFF0B8B5E),
    orbWarnA: Color(0xFFF4B852),
    orbWarnB: Color(0xFFC67A0A),
  );

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      canvasBg: l(canvasBg, other.canvasBg),
      shellBg: l(shellBg, other.shellBg),
      surface: l(surface, other.surface),
      surfaceHover: l(surfaceHover, other.surfaceHover),
      surfaceMuted: l(surfaceMuted, other.surfaceMuted),
      surfaceInset: l(surfaceInset, other.surfaceInset),
      border: l(border, other.border),
      borderStrong: l(borderStrong, other.borderStrong),
      text: l(text, other.text),
      textSecondary: l(textSecondary, other.textSecondary),
      textMuted: l(textMuted, other.textMuted),
      accent: l(accent, other.accent),
      accentDim: l(accentDim, other.accentDim),
      accentGlow: l(accentGlow, other.accentGlow),
      accentInk: l(accentInk, other.accentInk),
      warn: l(warn, other.warn),
      warnDim: l(warnDim, other.warnDim),
      danger: l(danger, other.danger),
      dangerDim: l(dangerDim, other.dangerDim),
      info: l(info, other.info),
      infoDim: l(infoDim, other.infoDim),
      btnPrimaryBg: l(btnPrimaryBg, other.btnPrimaryBg),
      btnPrimaryText: l(btnPrimaryText, other.btnPrimaryText),
      orbIdleA: l(orbIdleA, other.orbIdleA),
      orbIdleB: l(orbIdleB, other.orbIdleB),
      orbConnA: l(orbConnA, other.orbConnA),
      orbConnB: l(orbConnB, other.orbConnB),
      orbWarnA: l(orbWarnA, other.orbWarnA),
      orbWarnB: l(orbWarnB, other.orbWarnB),
    );
  }
}

extension AppColorsContext on BuildContext {
  AppColors get colors => Theme.of(this).extension<AppColors>()!;
}

ThemeData _buildTheme(AppColors c, Brightness brightness) {
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.accentInk,
    secondary: c.info,
    onSecondary: c.accentInk,
    error: c.danger,
    onError: Colors.white,
    surface: c.surface,
    onSurface: c.text,
    surfaceContainerHighest: c.surfaceMuted,
    outline: c.borderStrong,
    outlineVariant: c.border,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.shellBg,
    canvasColor: c.shellBg,
    fontFamily: 'Vazirmatn',
    visualDensity: VisualDensity.compact,
    splashFactory: NoSplash.splashFactory,
    extensions: <ThemeExtension<dynamic>>[c],
    dividerColor: c.border,
    focusColor: c.accent.withValues(alpha: 0.14),
    hoverColor: c.surfaceHover,
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.surfaceMuted,
      contentTextStyle: TextStyle(color: c.text, fontSize: 12, fontFamily: 'Vazirmatn'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: c.borderStrong),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surfaceInset,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      hintStyle: TextStyle(color: c.textMuted, fontSize: 12.5),
      labelStyle: TextStyle(color: c.textSecondary, fontSize: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.accent, width: 1.2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.danger),
      ),
    ),
    textTheme: ThemeData(brightness: brightness).textTheme.apply(
          bodyColor: c.text,
          displayColor: c.text,
          fontFamily: 'Vazirmatn',
        ),
  );
}

ThemeData buildLightTheme() => _buildTheme(AppColors.light, Brightness.light);

ThemeData buildDarkTheme() => _buildTheme(AppColors.dark, Brightness.dark);
