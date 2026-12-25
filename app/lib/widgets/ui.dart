import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/domain/connection_state.dart';
import '../theme/app_theme.dart';

class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: child,
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.45,
        color: context.colors.textMuted,
      ),
    );
  }
}

class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.text,
    required this.foreground,
    required this.background,
  });

  final String text;
  final Color foreground;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: foreground),
      ),
    );
  }
}

class SegItem<T> {
  const SegItem(this.value, this.label);
  final T value;
  final String label;
}

/// Compact segmented control with a sliding active capsule and keyboard focus.
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  final List<SegItem<T>> items;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final count = items.length;
    final idx = items.indexWhere((i) => i.value == selected).clamp(0, count - 1);
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final alignX = count <= 1
        ? 0.0
        : (isRtl ? (1.0 - (2.0 * idx) / (count - 1)) : (-1.0 + (2.0 * idx) / (count - 1)));
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceInset,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pillW = count > 0 ? constraints.maxWidth / count : constraints.maxWidth;
          return Stack(
            children: [
              Positioned.fill(
                child: AnimatedAlign(
                  alignment: Alignment(alignX, 0),
                  duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    width: pillW,
                    decoration: BoxDecoration(
                      color: c.surfaceMuted,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.border),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (final item in items)
                    Expanded(
                      child: _SegButton<T>(
                        item: item,
                        selected: item.value == selected,
                        onTap: () => onChanged(item.value),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SegButton<T> extends StatefulWidget {
  const _SegButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final SegItem<T> item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SegButton<T>> createState() => _SegButtonState<T>();
}

class _SegButtonState<T> extends State<_SegButton<T>> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.item.label,
      child: FocusableActionDetector(
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onTap();
            return null;
          }),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            alignment: Alignment.center,
            decoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.accent, width: 1.2),
                  )
                : null,
            child: Text(
              widget.item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                color: widget.selected
                    ? c.text
                    : (_hovered ? c.textSecondary : c.textMuted),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 36,
      width: double.infinity,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: danger ? c.dangerDim : c.btnPrimaryBg,
          foregroundColor: danger ? c.danger : c.btnPrimaryText,
          disabledBackgroundColor: c.surfaceMuted,
          disabledForegroundColor: c.textMuted,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, fontFamily: 'Vazirmatn'),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 15), const SizedBox(width: 6)],
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }
}

class AccentButton extends StatelessWidget {
  const AccentButton({super.key, required this.label, this.onPressed, this.icon});

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 32,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: c.accentInk,
          disabledBackgroundColor: c.surfaceMuted,
          disabledForegroundColor: c.textMuted,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, fontFamily: 'Vazirmatn'),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 14), const SizedBox(width: 5)],
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }
}

class SecondaryButton extends StatelessWidget {
  const SecondaryButton({super.key, required this.label, this.onPressed, this.icon});

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 30,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: c.surfaceMuted,
          foregroundColor: c.text,
          side: BorderSide(color: c.border),
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, fontFamily: 'Vazirmatn'),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 13), const SizedBox(width: 5)],
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }
}

class CompactExpansion extends StatefulWidget {
  const CompactExpansion({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.icon,
    this.trailing,
    this.initiallyOpen = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget child;
  final Widget? trailing;
  final bool initiallyOpen;

  @override
  State<CompactExpansion> createState() => _CompactExpansionState();
}

class _CompactExpansionState extends State<CompactExpansion> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              child: Row(
                children: [
                  if (widget.icon != null) ...[
                    Container(
                      width: 26,
                      height: 26,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.surfaceMuted,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Icon(widget.icon, size: 14, color: c.textSecondary),
                    ),
                    const SizedBox(width: 9),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text),
                        ),
                        if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            widget.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.textMuted),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: 6),
                    widget.trailing!,
                  ],
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                    child: Icon(Icons.keyboard_arrow_down, size: 18, color: c.textMuted),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _open
                ? Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: widget.icon != null ? c.surfaceInset : null,
                      border: Border(top: BorderSide(color: c.border)),
                    ),
                    padding: const EdgeInsets.all(10),
                    child: widget.child,
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class ErrorBanner extends StatelessWidget {
  const ErrorBanner({
    super.key,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.dangerDim,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.danger.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 15, color: c.danger),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 11.5, color: c.text, height: 1.35),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 4),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 26),
                padding: const EdgeInsets.symmetric(horizontal: 7),
                foregroundColor: c.danger,
                textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, fontFamily: 'Vazirmatn'),
              ),
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

Color stateColor(BuildContext context, TunnelState state) {
  final c = context.colors;
  switch (state) {
    case TunnelState.connected:
      return c.success;
    case TunnelState.connecting:
    case TunnelState.switching:
    case TunnelState.reconnecting:
    case TunnelState.disconnecting:
      return c.warn;
    case TunnelState.error:
      return c.danger;
    case TunnelState.disconnected:
      return c.textMuted;
  }
}

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.state, this.size = 6.5});
  final TunnelState state;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = stateColor(context, state);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: state == TunnelState.connected
            ? [BoxShadow(color: color.withValues(alpha: 0.65), blurRadius: 6)]
            : null,
      ),
    );
  }
}

/// Converts an ISO country code (e.g. "DE") to a flag emoji.
String countryFlag(String countryCode) {
  final code = countryCode.trim().toUpperCase();
  if (code.length != 2 || !RegExp(r'^[A-Z]{2}$').hasMatch(code)) return '🌐';
  final buffer = StringBuffer();
  for (final rune in code.runes) {
    buffer.writeCharCode(0x1F1E6 + (rune - 0x41));
  }
  return buffer.toString();
}

/// Compact country badge: crisp ISO-2 monogram on Windows (where system
/// emoji fonts omit color flag glyphs) and native color flag emoji elsewhere.
class CountryBadge extends StatelessWidget {
  const CountryBadge({super.key, this.countryCode, this.compact = false});

  final String? countryCode;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final code = (countryCode ?? '').trim().toUpperCase();
    final validCode = code.length == 2 && RegExp(r'^[A-Z]{2}$').hasMatch(code);
    final width = compact ? 26.0 : 30.0;
    final height = compact ? 19.0 : 22.0;

    Widget inner;
    if (!validCode) {
      inner = Icon(Icons.public, size: compact ? 13 : 14.5, color: c.info);
    } else if (!kIsWeb && Platform.isWindows) {
      inner = Text(
        code,
        style: TextStyle(
          fontSize: compact ? 9.5 : 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: c.textSecondary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    } else {
      inner = Text(countryFlag(code), style: TextStyle(fontSize: compact ? 12.5 : 14));
    }

    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.surfaceMuted,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.border),
      ),
      child: inner,
    );
  }
}

/// Formats byte counts compactly (KB/MB/GB).
String formatBytes(int bytes) {
  if (bytes < 0) return '∞';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final fixed = unit == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  return '$fixed ${units[unit]}';
}

/// Formats milliseconds compactly ("42 ms" below 1000 ms, "4.2 s" above).
String formatLatency(int ms) {
  if (ms >= 1000) {
    return '${(ms / 1000).toStringAsFixed(1)} s';
  }
  return '$ms ms';
}
