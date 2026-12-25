import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../core/domain/connection_state.dart';
import '../l10n/generated/app_localizations.dart';
import '../theme/app_theme.dart';

/// Geometric "N"-node brand mark from NexVPN-Minimal-Compact.html.
class NexBrandMark extends StatelessWidget {
  const NexBrandMark({
    super.key,
    this.size = 24,
    this.state = TunnelState.disconnected,
  });

  final double size;
  final TunnelState state;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final connected = state == TunnelState.connected;
    final busy = state == TunnelState.connecting || state == TunnelState.switching;
    final bg = connected ? c.accentDim : (busy ? c.warnDim : c.surfaceMuted);
    final border = connected ? c.accentGlow : (busy ? c.warn.withValues(alpha: 0.45) : c.border);
    final stroke = connected ? c.accent : (busy ? c.warn : c.text);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.29),
        border: Border.all(color: border),
      ),
      child: CustomPaint(
        size: Size.square(size * 0.58),
        painter: _BrandMarkPainter(stroke),
      ),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  const _BrandMarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4 * sx
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      ..moveTo(5 * sx, 19 * sy)
      ..lineTo(5 * sx, 5 * sy)
      ..lineTo(19 * sx, 19 * sy)
      ..lineTo(19 * sx, 5 * sy);
    canvas.drawPath(path, paint);

    final fill = Paint()..color = color;
    canvas.drawCircle(Offset(5 * sx, 5 * sy), 1.9 * sx, fill);
    canvas.drawCircle(Offset(19 * sx, 19 * sy), 1.9 * sx, fill);
  }

  @override
  bool shouldRepaint(covariant _BrandMarkPainter oldDelegate) =>
      oldDelegate.color != color;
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

    Widget bar = Container(
      height: 44,
      decoration: BoxDecoration(
        color: c.shellBg,
        border: widget.showDivider ? Border(bottom: BorderSide(color: c.border)) : null,
      ),
      padding: EdgeInsetsDirectional.only(
        start: 12,
        end: _isWindows ? 0 : 8,
      ),
      child: Row(
        children: [
          NexBrandMark(size: 22, state: widget.state),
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
          if (widget.trailingPill != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.center,
                child: widget.trailingPill!,
              ),
            ),
          ] else
            const Spacer(),
          const SizedBox(width: 4),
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
