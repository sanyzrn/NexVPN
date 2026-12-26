import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';

import '../../core/domain/connection_state.dart';
import '../../theme/app_theme.dart';

/// Bespoke NexVPN Connect/Disconnect control inspired by the folded diagonal
/// ribbon emblem (`assets/icons/nexvpn_mark.svg`), deliberately replacing the
/// generic power circle.
///
/// Visual language (pure vector `CustomPainter`, zero blur / `saveLayer`):
/// - Disconnected: two parted ribbon wings across a crisp diagonal seam.
/// - Connecting / Switching / Reconnecting: wings weave closer while an ember
///   signal sweeps along the seam; exposes an explicit Cancel affordance.
/// - Connected: wings lock seamlessly into the NexVPN ribbon bridge with a warm
///   ember crest and distinct semantic emerald status edge.
/// - Disconnecting / Cancelling: wings gracefully unweave; input is locked to
///   prevent overlapping transitions.
/// - Error: subtle crimson seam fracture with immediate Retry action.
class NexRibbonConnectButton extends StatefulWidget {
  const NexRibbonConnectButton({
    super.key,
    required this.state,
    required this.isCancelling,
    required this.canCancel,
    required this.title,
    required this.subtitle,
    required this.trailingLabel,
    required this.onTap,
  });

  final TunnelState state;
  final bool isCancelling;
  final bool canCancel;
  final String title;
  final String subtitle;
  final String? trailingLabel;
  final VoidCallback onTap;

  @override
  State<NexRibbonConnectButton> createState() => _NexRibbonConnectButtonState();
}

class _NexRibbonConnectButtonState extends State<NexRibbonConnectButton>
    with TickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final AnimationController _joinController;
  bool _hovered = false;
  bool _pressed = false;
  late final AnimationController _hold = AnimationController(vsync: this, duration: kLongPressTimeout);

  void _release() {
    _hold.reset();
    if (_pressed) setState(() => _pressed = false);
  }
  bool _focused = false;
  DateTime? _lastTapAt;
  TunnelState? _lastTapState;

  static const Duration _tapDebounce = Duration(milliseconds: 350);

  bool get _isLocked =>
      widget.isCancelling || widget.state == TunnelState.disconnecting;

  bool get _isTransitional =>
      widget.state == TunnelState.connecting ||
      widget.state == TunnelState.switching ||
      widget.state == TunnelState.reconnecting;

  bool get _isConnected => widget.state == TunnelState.connected;
  bool get _isError => widget.state == TunnelState.error;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1650),
    );
    _joinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
      value: _isConnected ? 1.0 : 0.0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimations();
  }

  @override
  void didUpdateWidget(covariant NexRibbonConnectButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state ||
        oldWidget.isCancelling != widget.isCancelling) {
      _pressed = false;
      _hold.reset();
      _syncAnimations();
    }
  }

  void _syncAnimations() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final targetJoin = _isConnected
        ? 1.0
        : (_isTransitional && !widget.isCancelling ? 0.58 : 0.0);

    if (reduceMotion) {
      _pulseController.stop();
      _pulseController.value = 0.0;
      _joinController.value = targetJoin;
      return;
    }

    _joinController.animateTo(
      targetJoin,
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
    );

    if (_isTransitional || _isLocked) {
      _pulseController.duration = const Duration(milliseconds: 1450);
      if (!_pulseController.isAnimating) _pulseController.repeat();
    } else if (_isConnected) {
      _pulseController.duration = const Duration(milliseconds: 3600);
      if (!_pulseController.isAnimating) _pulseController.repeat();
    } else {
      _pulseController.stop();
      _pulseController.value = 0.0;
    }
  }

  void _handleActivate() {
    if (_isLocked) return;
    final now = DateTime.now();
    // Debounce accidental double-taps on the same state, but allow immediate
    // Cancel after tapping Connect/Reconnect without waiting 350ms.
    if (!widget.canCancel &&
        _lastTapAt != null &&
        _lastTapState == widget.state &&
        now.difference(_lastTapAt!) < _tapDebounce) {
      return;
    }
    _lastTapAt = now;
    _lastTapState = widget.state;
    try {
      HapticFeedback.lightImpact();
    } catch (_) {}
    widget.onTap();
  }

  @override
  void dispose() {
    _hold.dispose();
    _pulseController.dispose();
    _joinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final Color bgStart;
    final Color bgEnd;
    final Color borderColor;
    final Color titleColor;
    final Color subtitleColor;
    final List<BoxShadow> shadows;

    if (_isConnected) {
      bgStart = c.orbConnA;
      bgEnd = c.orbConnB;
      borderColor = _focused ? c.success : c.success.withValues(alpha: 0.72);
      titleColor = const Color(0xFF231308);
      subtitleColor = const Color(0xFF47250B);
      shadows = [
        BoxShadow(
          color: c.accentGlow.withValues(alpha: isDark ? 0.55 : 0.38),
          blurRadius: 20,
          offset: const Offset(0, 6),
        ),
      ];
    } else if (_isTransitional) {
      bgStart = c.surfaceHover;
      bgEnd = c.surface;
      borderColor = _focused ? c.accent : c.warn.withValues(alpha: 0.65);
      titleColor = c.text;
      subtitleColor = c.warn;
      shadows = [
        BoxShadow(
          color: c.warnDim,
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
      ];
    } else if (_isLocked) {
      bgStart = c.surfaceMuted;
      bgEnd = c.surface;
      borderColor = c.borderStrong;
      titleColor = c.textSecondary;
      subtitleColor = c.textMuted;
      shadows = const <BoxShadow>[];
    } else if (_isError) {
      bgStart = c.dangerDim;
      bgEnd = c.surface;
      borderColor = _focused ? c.danger : c.danger.withValues(alpha: 0.6);
      titleColor = c.text;
      subtitleColor = c.danger;
      shadows = const <BoxShadow>[];
    } else {
      bgStart = isDark ? const Color(0xFF1F2329) : const Color(0xFFFFFFFF);
      bgEnd = isDark ? const Color(0xFF14171B) : const Color(0xFFF3F5F8);
      borderColor = _focused
          ? c.accent
          : (_hovered ? c.accent.withValues(alpha: 0.55) : c.borderStrong);
      titleColor = c.text;
      subtitleColor = c.textSecondary;
      shadows = [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.08),
          blurRadius: 16,
          offset: const Offset(0, 5),
        ),
      ];
    }

    final scale = _isLocked ? 1.0 : (_pressed ? 0.975 : (_hovered ? 1.01 : 1.0));

    return Semantics(
      button: true,
      enabled: !_isLocked,
      label: widget.title,
      value: widget.subtitle,
      child: FocusableActionDetector(
        enabled: !_isLocked,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        mouseCursor: _isLocked ? SystemMouseCursors.basic : SystemMouseCursors.click,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            _handleActivate();
            return null;
          }),
        },
        child: GestureDetector(
          key: const Key('connectButton'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.canCancel && !_isLocked ? _handleActivate : null,
          onLongPressDown: _isLocked || widget.canCancel ? null : (_) {
            setState(() => _pressed = true);
            _hold.forward(from: 0);
          },
          onLongPressCancel: _release,
          onLongPress: _isLocked || widget.canCancel ? null : () {
            if (!_pressed) return;
            _release();
            _handleActivate();
          },
          child: AnimatedScale(
            scale: scale,
            duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              height: 68,
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  begin: AlignmentDirectional.topStart,
                  end: AlignmentDirectional.bottomEnd,
                  colors: [bgStart, bgEnd],
                ),
                border: Border.all(
                  color: borderColor,
                  width: _focused ? 2.0 : (_isConnected ? 1.5 : 1.15),
                ),
                boxShadow: shadows,
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  if (_pressed)
                    Positioned.fill(child: AnimatedBuilder(
                      animation: _hold,
                      builder: (context, child) => FractionallySizedBox(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: _hold.value,
                        child: ColoredBox(color: titleColor.withValues(alpha: .18)),
                      ),
                    )),
                  // Lightweight diagonal ember ribbon sheen swept during active states.
                  if (_isTransitional || _isConnected)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, _) {
                              return CustomPaint(
                                painter: _RibbonSheenPainter(
                                  progress: _pulseController.value,
                                  color: _isConnected
                                      ? Colors.white.withValues(alpha: 0.16)
                                      : c.accent.withValues(alpha: 0.14),
                                  isActive: _isTransitional,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      children: [
                        // Signature NexVPN folded-ribbon emblem (animated N-bridge).
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: RepaintBoundary(
                            child: AnimatedBuilder(
                              animation: Listenable.merge([_joinController, _pulseController]),
                              builder: (context, _) {
                                return CustomPaint(
                                  painter: _RibbonGatePainter(
                                    join: _joinController.value,
                                    pulse: _pulseController.value,
                                    state: widget.state,
                                    isLocked: _isLocked,
                                    isDark: isDark,
                                    accent: c.accent,
                                    success: c.success,
                                    warn: c.warn,
                                    danger: c.danger,
                                    muted: c.textMuted,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.25,
                                  height: 1.15,
                                  color: titleColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _isLocked || widget.canCancel ? widget.subtitle : 'Hold to confirm  ·  ${widget.subtitle}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  height: 1.15,
                                  color: subtitleColor,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        _TrailingIndicator(
                          state: widget.state,
                          isLocked: _isLocked,
                          canCancel: widget.canCancel,
                          label: widget.trailingLabel,
                          colors: c,
                          onConnectedInk: titleColor,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TrailingIndicator extends StatelessWidget {
  const _TrailingIndicator({
    required this.state,
    required this.isLocked,
    required this.canCancel,
    required this.label,
    required this.colors,
    required this.onConnectedInk,
  });

  final TunnelState state;
  final bool isLocked;
  final bool canCancel;
  final String? label;
  final AppColors colors;
  final Color onConnectedInk;

  @override
  Widget build(BuildContext context) {
    if (isLocked) {
      return SizedBox(
        width: 28,
        height: 28,
        child: Center(
          child: SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(colors.textMuted),
            ),
          ),
        ),
      );
    }

    if (canCancel) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.warnDim,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: colors.warn.withValues(alpha: 0.45)),
        ),
        child: Text(
          label ?? 'Cancel',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: colors.warn,
          ),
        ),
      );
    }

    if (state == TunnelState.connected) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFF231308).withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0A4730),
                border: Border.all(color: colors.success, width: 1.4),
              ),
            ),
            if (label != null && label!.isNotEmpty) ...[
              const SizedBox(width: 5),
              Text(
                label!,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: onConnectedInk,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      );
    }

    final pillBg = state == TunnelState.error ? colors.danger.withValues(alpha: 0.16) : colors.accentDim;
    final pillFg = state == TunnelState.error ? colors.danger : colors.accent;
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: pillFg.withValues(alpha: 0.35)),
      ),
      child: Icon(
        state == TunnelState.error ? Icons.refresh_rounded : Icons.arrow_forward_rounded,
        size: 16,
        color: pillFg,
      ),
    );
  }
}

/// Pure vector diagonal sheen moving across the ribbon deck.
class _RibbonSheenPainter extends CustomPainter {
  const _RibbonSheenPainter({
    required this.progress,
    required this.color,
    required this.isActive,
  });

  final double progress;
  final Color color;
  final bool isActive;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;
    final bandW = isActive ? width * 0.32 : width * 0.24;
    final x = -bandW + (width + bandW * 2) * progress;
    final skew = height * 0.45;
    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x + bandW * 0.55, 0)
      ..lineTo(x + bandW * 0.55 - skew, height)
      ..lineTo(x - skew, height)
      ..close();
    final paint = Paint()
      ..shader = LinearGradient(
        colors: [
          color.withValues(alpha: 0),
          color,
          color.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromLTWH(x - skew, 0, bandW + skew, height));
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _RibbonSheenPainter old) =>
      old.progress != progress || old.color != color || old.isActive != isActive;
}

/// Stylized NexVPN interlocking diagonal ribbon bridge (inspired by the folded
/// ember mark in `nexvpn_mark.svg`).
class _RibbonGatePainter extends CustomPainter {
  const _RibbonGatePainter({
    required this.join,
    required this.pulse,
    required this.state,
    required this.isLocked,
    required this.isDark,
    required this.accent,
    required this.success,
    required this.warn,
    required this.danger,
    required this.muted,
  });

  final double join;
  final double pulse;
  final TunnelState state;
  final bool isLocked;
  final bool isDark;
  final Color accent;
  final Color success;
  final Color warn;
  final Color danger;
  final Color muted;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final badgeRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, w, h),
      const Radius.circular(13),
    );
    final isConnected = state == TunnelState.connected;
    final isError = state == TunnelState.error;
    final isBusy = state == TunnelState.connecting ||
        state == TunnelState.switching ||
        state == TunnelState.reconnecting;

    final badgeFill = isConnected
        ? const Color(0xFF231308).withValues(alpha: 0.16)
        : (isError
            ? danger.withValues(alpha: 0.12)
            : (isDark ? const Color(0xFF0E1013) : const Color(0xFFECEFF3)));
    canvas.drawRRect(badgeRect, Paint()..color = badgeFill);

    // Subtle inset hairline.
    canvas.drawRRect(
      badgeRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = isConnected
            ? const Color(0xFF231308).withValues(alpha: 0.22)
            : (isBusy ? warn.withValues(alpha: 0.45) : (isError ? danger.withValues(alpha: 0.4) : muted.withValues(alpha: 0.24))),
    );

    // Gap shrinks as the two ribbon strands weave together (1 -> locked).
    final gap = (1.0 - join) * (w * 0.11);
    final errorShift = isError ? h * 0.045 : 0.0;

    // Left descending ribbon strand.
    final leftPath = Path()
      ..moveTo(w * 0.17 - gap * 0.65, h * 0.24 - errorShift)
      ..lineTo(w * 0.36 - gap * 0.45, h * 0.24 - errorShift)
      ..lineTo(w * 0.56 - gap * 0.25, h * 0.76 - errorShift)
      ..lineTo(w * 0.37 - gap * 0.45, h * 0.76 - errorShift)
      ..close();

    // Right ascending ribbon strand.
    final rightPath = Path()
      ..moveTo(w * 0.64 + gap * 0.45, h * 0.24 + errorShift)
      ..lineTo(w * 0.83 + gap * 0.65, h * 0.24 + errorShift)
      ..lineTo(w * 0.63 + gap * 0.45, h * 0.76 + errorShift)
      ..lineTo(w * 0.44 + gap * 0.25, h * 0.76 + errorShift)
      ..close();

    // Connecting diagonal bridge bevel visible once woven >= 20%.
    final bridgeOpacity = ((join - 0.15) / 0.85).clamp(0.0, 1.0);
    if (bridgeOpacity > 0.02) {
      final bridgePath = Path()
        ..moveTo(w * 0.36, h * 0.24)
        ..lineTo(w * 0.50, h * 0.44)
        ..lineTo(w * 0.64, h * 0.24)
        ..lineTo(w * 0.73, h * 0.24)
        ..lineTo(w * 0.50, h * 0.60)
        ..lineTo(w * 0.27, h * 0.24)
        ..close();
      canvas.drawPath(
        bridgePath,
        Paint()
          ..color = (isConnected ? const Color(0xFF231308) : accent)
              .withValues(alpha: bridgeOpacity * (isConnected ? 0.28 : 0.45)),
      );
    }

    final Paint leftPaint;
    final Paint rightPaint;
    if (isConnected) {
      leftPaint = Paint()..color = const Color(0xFF231308);
      rightPaint = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF3A1E0A), Color(0xFF6B1A14)],
        ).createShader(Rect.fromLTWH(0, 0, w, h));
    } else if (isError) {
      leftPaint = Paint()..color = danger.withValues(alpha: 0.9);
      rightPaint = Paint()..color = danger.withValues(alpha: 0.55);
    } else if (isBusy) {
      final wave = 0.5 + 0.5 * math.sin(pulse * 2 * math.pi);
      leftPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(warn, const Color(0xFFFDC525), wave)!,
            accent,
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h));
      rightPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomRight,
          end: Alignment.topLeft,
          colors: [
            const Color(0xFFCA1520),
            Color.lerp(accent, warn, 1.0 - wave)!,
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h));
    } else if (isLocked) {
      leftPaint = Paint()..color = muted.withValues(alpha: 0.6);
      rightPaint = Paint()..color = muted.withValues(alpha: 0.4);
    } else {
      leftPaint = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFDC525), Color(0xFFF69021), Color(0xFFCA1520)],
        ).createShader(Rect.fromLTWH(0, 0, w, h));
      rightPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: isDark
              ? const [Color(0xFF6A7381), Color(0xFF3F4652)]
              : const [Color(0xFF8C96A6), Color(0xFF5D6675)],
        ).createShader(Rect.fromLTWH(0, 0, w, h));
    }

    canvas.drawPath(leftPath, leftPaint);
    canvas.drawPath(rightPath, rightPaint);

    // Subtle specular crest dot when connected.
    if (isConnected) {
      canvas.drawCircle(
        Offset(w * 0.5, h * 0.84),
        2.1,
        Paint()..color = success,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RibbonGatePainter old) =>
      old.join != join ||
      old.pulse != pulse ||
      old.state != state ||
      old.isLocked != isLocked ||
      old.isDark != isDark;
}
