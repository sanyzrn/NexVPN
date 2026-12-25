import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

class GooeyNavItem {
  const GooeyNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
}

/// Lightweight bottom navigation bar with a sticky, gooey liquid capsule
/// indicator drawn with pure vector Bezier geometry (zero blur, zero
/// shaders, zero `saveLayer`). Fully RTL-aware, keyboard-focusable, and
/// honors reduced-motion preferences.
class GooeyNavBar extends StatefulWidget {
  const GooeyNavBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<GooeyNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  State<GooeyNavBar> createState() => _GooeyNavBarState();
}

class _GooeyNavBarState extends State<GooeyNavBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _fromIndex;
  late double _toIndex;

  // Leading edge sprints ahead; trailing edge stays sticky then snaps in.
  static const Curve _leadingCurve = Cubic(0.18, 0.96, 0.24, 1.0);
  static const Curve _trailingCurve = Cubic(0.58, 0.0, 0.20, 1.0);

  @override
  void initState() {
    super.initState();
    _fromIndex = widget.selectedIndex.toDouble();
    _toIndex = widget.selectedIndex.toDouble();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant GooeyNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      final t = _controller.value;
      // Preserve visual continuity when switching mid-flight.
      final curLead = _lerpEdge(isLeading: true, t: t);
      final curTrail = _lerpEdge(isLeading: false, t: t);
      _fromIndex = (curLead + curTrail) / 2.0;
      _toIndex = widget.selectedIndex.toDouble();
      final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (reduceMotion) {
        _fromIndex = _toIndex;
        _controller.value = 1.0;
      } else {
        _controller.forward(from: 0.0);
      }
    }
  }

  double _lerpEdge({required bool isLeading, required double t}) {
    final curve = isLeading ? _leadingCurve : _trailingCurve;
    return _fromIndex + (_toIndex - _fromIndex) * curve.transform(t);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final count = widget.items.length;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    return Container(
      height: 58,
      decoration: BoxDecoration(
        color: c.shellBg,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final height = constraints.maxHeight;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              // Gooey vector droplet indicator painted behind icons & labels.
              Positioned.fill(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      final t = _controller.value;
                      final movingRightVisual =
                          isRtl ? (_toIndex < _fromIndex) : (_toIndex > _fromIndex);
                      final edgeA = _lerpEdge(isLeading: true, t: t);
                      final edgeB = _lerpEdge(isLeading: false, t: t);

                      double visualSlot(double logical) =>
                          isRtl ? (count - 1 - logical) : logical;

                      final va = visualSlot(edgeA);
                      final vb = visualSlot(edgeB);
                      final leftSlot = movingRightVisual ? vb : va;
                      final rightSlot = movingRightVisual ? va : vb;

                      return CustomPaint(
                        painter: _GooeyPillPainter(
                          count: count,
                          leftSlot: leftSlot,
                          rightSlot: rightSlot,
                          fillColor: c.accentDim,
                          borderColor: c.accent.withValues(alpha: 0.28),
                          dotColor: c.accent,
                          pillHeight: math.min(height, 46),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < count; i++)
                    Expanded(
                      child: _NavTabButton(
                        item: widget.items[i],
                        selected: i == widget.selectedIndex,
                        onTap: () => widget.onChanged(i),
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

class _NavTabButton extends StatefulWidget {
  const _NavTabButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final GooeyNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_NavTabButton> createState() => _NavTabButtonState();
}

class _NavTabButtonState extends State<_NavTabButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = widget.selected
        ? c.text
        : (_hovered ? c.textSecondary : c.textMuted);
    final iconColor = widget.selected
        ? c.accent
        : (_hovered ? c.textSecondary : c.textMuted);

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
            alignment: Alignment.center,
            decoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.accent, width: 1.4),
                  )
                : null,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedScale(
                  scale: widget.selected ? 1.06 : 1.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: Icon(
                    widget.selected ? widget.item.activeIcon : widget.item.icon,
                    size: 18,
                    color: iconColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.1,
                    fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GooeyPillPainter extends CustomPainter {
  const _GooeyPillPainter({
    required this.count,
    required this.leftSlot,
    required this.rightSlot,
    required this.fillColor,
    required this.borderColor,
    required this.dotColor,
    required this.pillHeight,
  });

  final int count;
  final double leftSlot;
  final double rightSlot;
  final Color fillColor;
  final Color borderColor;
  final Color dotColor;
  final double pillHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (count <= 0 || size.width <= 0) return;
    final slotW = size.width / count;
    final restPillW = math.max(52.0, slotW - 10.0);
    final leftCenter = (leftSlot + 0.5) * slotW;
    final rightCenter = (rightSlot + 0.5) * slotW;
    final minCenter = math.min(leftCenter, rightCenter);
    final maxCenter = math.max(leftCenter, rightCenter);
    final stretch = (maxCenter - minCenter).abs();
    final stretchRatio = (stretch / math.max(slotW, 1.0)).clamp(0.0, 1.0);

    // Subtle volume conservation when stretched mid-flight.
    final h = pillHeight - stretchRatio * 4.5;
    final r = math.min(h / 2.0, 13.0);
    final cy = size.height / 2.0;
    final top = cy - h / 2.0;
    final bottom = cy + h / 2.0;
    final left = minCenter - restPillW / 2.0;
    final right = maxCenter + restPillW / 2.0;
    final midX = (left + right) / 2.0;

    final path = Path();
    if (stretchRatio < 0.04) {
      path.addRRect(RRect.fromRectAndRadius(
        Rect.fromLTRB(left, top, right, bottom),
        Radius.circular(r),
      ));
    } else {
      // Viscous sticky waist pinch along top and bottom edges using pure
      // cubic Beziers (gives organic liquid stretch without any blur pass).
      final pinch = stretchRatio * math.min(7.5, h * 0.24);
      path
        ..moveTo(left + r, top)
        ..cubicTo(
          left + restPillW * 0.55,
          top,
          midX - stretch * 0.16,
          top + pinch,
          midX,
          top + pinch,
        )
        ..cubicTo(
          midX + stretch * 0.16,
          top + pinch,
          right - restPillW * 0.55,
          top,
          right - r,
          top,
        )
        ..quadraticBezierTo(right, top, right, top + r)
        ..lineTo(right, bottom - r)
        ..quadraticBezierTo(right, bottom, right - r, bottom)
        ..cubicTo(
          right - restPillW * 0.55,
          bottom,
          midX + stretch * 0.16,
          bottom - pinch,
          midX,
          bottom - pinch,
        )
        ..cubicTo(
          midX - stretch * 0.16,
          bottom - pinch,
          left + restPillW * 0.55,
          bottom,
          left + r,
          bottom,
        )
        ..quadraticBezierTo(left, bottom, left, bottom - r)
        ..lineTo(left, top + r)
        ..quadraticBezierTo(left, top, left + r, top)
        ..close();
    }

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    canvas.drawPath(path, fillPaint);

    final strokePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawPath(path, strokePaint);

    // Sleek accent top bar droplet pinned cleanly along the pill top edge.
    final barW = 20.0 + stretchRatio * 14.0;
    final barRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(midX, top + 0.2), width: barW, height: 2.2),
      const Radius.circular(2),
    );
    canvas.drawRRect(barRect, Paint()..color = dotColor);
  }

  @override
  bool shouldRepaint(covariant _GooeyPillPainter oldDelegate) =>
      oldDelegate.leftSlot != leftSlot ||
      oldDelegate.rightSlot != rightSlot ||
      oldDelegate.count != count ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.dotColor != dotColor ||
      oldDelegate.pillHeight != pillHeight;
}
