import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../core/domain/connection_state.dart';
import '../l10n/generated/app_localizations.dart';
import '../theme/app_theme.dart';

/// Shared NexVPN ribbon mark. Use the same artwork on every platform.
class NexBrandMark extends StatelessWidget {
  const NexBrandMark({
    super.key,
    this.size = 24,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/icons/nexvpn_mark.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    );
  }
}

/// Unified edge-to-edge header / custom Windows titlebar.
///
/// On Windows, the bar handles window dragging, double-click maximize/restore,
/// and minimal native-feeling minimize/maximize/close controls while keeping
/// native DWM resize borders, shadow, Snap, and DPI handling intact.
class WindowChromeBar extends StatefulWidget {
  const WindowChromeBar({
    super.key,
    required this.onThemeTap,
    this.state = TunnelState.disconnected,
    this.trailingPill,
    this.showDivider = true,
  });

  final VoidCallback onThemeTap;
  final TunnelState state;
  final Widget? trailingPill;
  final bool showDivider;

  @override
  State<WindowChromeBar> createState() => _WindowChromeBarState();
}

class _WindowChromeBarState extends State<WindowChromeBar> with WindowListener {
  bool _maximized = false;
  bool get _isWindows => !kIsWeb && Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (_isWindows) {
      windowManager.addListener(this);
      _syncMaximized();
    }
  }

  Future<void> _syncMaximized() async {
    try {
      final max = await windowManager.isMaximized();
      if (mounted && max != _maximized) setState(() => _maximized = max);
    } catch (_) {}
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => _maximized = true);
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => _maximized = false);
  }

  @override
  void dispose() {
    if (_isWindows) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  Future<void> _toggleMaximize() async {
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final leadingGroup = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const NexBrandMark(size: 24),
        const SizedBox(width: 7),
        Text(
          l.appTitle,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.25,
            color: c.text,
          ),
        ),
      ],
    );

    final trailingGroup = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ChromeIconButton(
          tooltip: l.toggleTheme,
          icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          size: 28,
          iconSize: 15,
          onPressed: widget.onThemeTap,
        ),
        if (_isWindows) ...[
          const SizedBox(width: 2),
          // Keep OS caption buttons in standard left-to-right physical order.
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CaptionButton(
                  tooltip: l.winMinimize,
                  icon: Icons.remove,
                  onPressed: () {
                    windowManager.minimize();
                  },
                ),
                _CaptionButton(
                  tooltip: _maximized ? l.winRestore : l.winMaximize,
                  icon: _maximized ? Icons.filter_none : Icons.crop_square,
                  iconSize: _maximized ? 11.5 : 13,
                  onPressed: _toggleMaximize,
                ),
                _CaptionButton(
                  tooltip: l.winClose,
                  icon: Icons.close,
                  isClose: true,
                  onPressed: () {
                    windowManager.close();
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );

    Widget bar = Container(
      height: 44,
      decoration: BoxDecoration(
        color: c.shellBg,
        border: widget.showDivider ? Border(bottom: BorderSide(color: c.border)) : null,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final paddedLeading = Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: leadingGroup,
          );
          final paddedTrailing = Padding(
            padding: EdgeInsetsDirectional.only(end: _isWindows ? 0 : 8),
            child: trailingGroup,
          );
          final pill = widget.trailingPill;
          if (pill == null) {
            return Row(
              children: [
                paddedLeading,
                const Spacer(),
                paddedTrailing,
              ],
            );
          }

          // Reserve symmetric horizontal clearance across the FULL bar width
          // (padding lives on leading/trailing groups so Center() lands at the
          // exact geometric center of the screen/window, zero offset drift).
          final minSideReserve = _isWindows ? 136.0 : 100.0;
          final canTrueCenter = constraints.maxWidth >= (minSideReserve * 2 + 84);
          if (canTrueCenter) {
            return Stack(
              alignment: Alignment.center,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: paddedLeading,
                ),
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth - (minSideReserve * 2) - 8,
                    ),
                    child: pill,
                  ),
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: paddedTrailing,
                ),
              ],
            );
          }

          // Narrow fallback (e.g. minimum-width desktop window) avoids overlap.
          return Row(
            children: [
              paddedLeading,
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.center,
                  child: pill,
                ),
              ),
              const SizedBox(width: 4),
              paddedTrailing,
            ],
          );
        },
      ),
    );

    if (_isWindows) {
      bar = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) {
          windowManager.startDragging();
        },
        onDoubleTap: _toggleMaximize,
        child: bar,
      );
    }

    return bar;
  }
}

class _ChromeIconButton extends StatefulWidget {
  const _ChromeIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.size = 28,
    this.iconSize = 15,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final double size;
  final double iconSize;

  @override
  State<_ChromeIconButton> createState() => _ChromeIconButtonState();
}

class _ChromeIconButtonState extends State<_ChromeIconButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: widget.tooltip,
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
              widget.onPressed();
              return null;
            }),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: widget.size,
              height: widget.size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _hovered ? c.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                border: _focused ? Border.all(color: c.accent, width: 1.3) : null,
              ),
              child: Icon(
                widget.icon,
                size: widget.iconSize,
                color: _hovered ? c.text : c.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconSize = 14,
    this.isClose = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final double iconSize;
  final bool isClose;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bg = _hovered
        ? (widget.isClose ? const Color(0xFFE81123) : c.surfaceHover)
        : Colors.transparent;
    final fg = _hovered
        ? (widget.isClose ? Colors.white : c.text)
        : c.textSecondary;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: widget.tooltip,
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
              widget.onPressed();
              return null;
            }),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 110),
              width: widget.isClose ? 36 : 32,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg,
                border: _focused
                    ? Border.all(color: widget.isClose ? const Color(0xFFE81123) : c.accent, width: 1.3)
                    : null,
              ),
              child: Icon(widget.icon, size: widget.iconSize, color: fg),
            ),
          ),
        ),
      ),
    );
  }
}
