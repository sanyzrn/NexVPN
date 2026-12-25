import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/domain/vpn_provider.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';

/// User-operated slider puzzle matching the official extension contract:
/// a background image and a puzzle piece (Base64 PNGs) positioned at `top`.
/// The user drags the piece; the solution is the piece's X position in
/// source-image pixels and the trail is the pointer path (x/y pairs).
/// The app never solves or bypasses the challenge.
class CaptchaPanel extends StatefulWidget {
  const CaptchaPanel({
    super.key,
    required this.challenge,
    required this.busy,
    required this.onVerify,
    required this.onCancel,
  });

  final CaptchaChallenge challenge;
  final bool busy;
  final void Function(int solution, CaptchaTrail trail) onVerify;
  final VoidCallback onCancel;

  @override
  State<CaptchaPanel> createState() => _CaptchaPanelState();
}

class _CaptchaPanelState extends State<CaptchaPanel> {
  static const int _maxTrail = 50;

  Uint8List? _bgBytes;
  Uint8List? _pieceBytes;
  Size _bgSource = const Size(300, 120);
  Size _pieceSource = const Size(44, 44);

  double _position = 0;
  double? _dragGrabOffset;
  final List<int> _trailX = <int>[];
  final List<int> _trailY = <int>[];
  int? _solution;
  CaptchaTrail? _trail;

  @override
  void initState() {
    super.initState();
    unawaited(_loadImages());
  }

  Future<void> _loadImages() async {
    final challenge = widget.challenge;
    final bg = await _decode(challenge.background);
    final piece = await _decode(challenge.slider);
    if (!mounted) return;
    setState(() {
      _bgBytes = bg?.bytes;
      _pieceBytes = piece?.bytes;
      if (bg != null) _bgSource = Size(bg.width.toDouble(), bg.height.toDouble());
      if (piece != null) _pieceSource = Size(piece.width.toDouble(), piece.height.toDouble());
    });
  }

  Future<_DecodedImage?> _decode(String? raw) async {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final value = raw.trim();
      final data = value.startsWith('data:') ? value.substring(value.indexOf(',') + 1) : value;
      final bytes = base64Decode(data);
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final result = _DecodedImage(bytes, image.width, image.height);
      image.dispose();
      return result;
    } catch (_) {
      return null;
    }
  }

  void _onPanStart(Offset local, double displayWidth, double pieceWidth) {
    if (widget.busy) return;
    _trailX.clear();
    _trailY.clear();
    if (local.dx >= _position && local.dx <= _position + pieceWidth) {
      _dragGrabOffset = local.dx - _position;
    } else {
      _dragGrabOffset = pieceWidth / 2;
    }
    _onPanUpdate(local, displayWidth, pieceWidth);
  }

  void _onPanUpdate(Offset local, double displayWidth, double pieceWidth) {
    if (widget.busy) return;
    final maxX = (displayWidth - pieceWidth).clamp(0.0, displayWidth);
    final offset = _dragGrabOffset ?? (pieceWidth / 2);
    final next = (local.dx - offset).clamp(0.0, maxX).toDouble();
    setState(() {
      _position = next;
      _solution = null;
      _trail = null;
      final sampleX = next.round();
      final sampleY = local.dy.round();
      _trailX.add(sampleX);
      _trailY.add(sampleY);
      if (_trailX.length > _maxTrail) _trailX.removeAt(0);
      if (_trailY.length > _maxTrail) _trailY.removeAt(0);
    });
  }

  void _onPanEnd(double scale) {
    _dragGrabOffset = null;
    if (widget.busy || _trailX.isEmpty) return;
    final solution = scale <= 0 ? _position.round() : (_position / scale).round();
    setState(() {
      _solution = solution;
      _trail = CaptchaTrail(x: List<int>.from(_trailX), y: List<int>.from(_trailY));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final challenge = widget.challenge;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l.captchaTitle,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                ),
              ),
              StatusBadge(
                text: 'Windscribe',
                foreground: c.warn,
                background: c.warnDim,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(l.captchaHint, style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final displayWidth = constraints.maxWidth;
              final scale = _bgSource.width <= 0 ? 1.0 : displayWidth / _bgSource.width;
              final displayHeight = (_bgSource.height * scale).clamp(64.0, 260.0).toDouble();
              final pieceWidth = (_pieceSource.width * scale).clamp(24.0, displayWidth).toDouble();
              final pieceHeight = (_pieceSource.height * scale).clamp(20.0, displayHeight).toDouble();
              final top = ((challenge.top ?? 0) * scale)
                  .clamp(0.0, (displayHeight - pieceHeight).clamp(0.0, displayHeight))
                  .toDouble();
              final maxX = (displayWidth - pieceWidth).clamp(0.0, displayWidth);
              final clampedPosition = _position.clamp(0.0, maxX).toDouble();
              return GestureDetector(
                key: const Key('captchaTrack'),
                behavior: HitTestBehavior.opaque,
                onPanStart: (details) => _onPanStart(details.localPosition, displayWidth, pieceWidth),
                onPanUpdate: (details) => _onPanUpdate(details.localPosition, displayWidth, pieceWidth),
                onPanEnd: (_) => _onPanEnd(scale),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: displayWidth,
                    height: displayHeight,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: _bgBytes != null
                              ? Image.memory(_bgBytes!, fit: BoxFit.fill, gaplessPlayback: true)
                              : Container(
                                  color: c.surfaceInset,
                                  alignment: Alignment.center,
                                  child: Icon(Icons.image_outlined, size: 22, color: c.textMuted),
                                ),
                        ),
                        Positioned(
                          left: clampedPosition,
                          top: top,
                          width: pieceWidth,
                          height: pieceHeight,
                          child: _pieceBytes != null
                              ? Image.memory(_pieceBytes!, fit: BoxFit.fill, gaplessPlayback: true)
                              : Container(
                                  decoration: BoxDecoration(
                                    color: c.accent.withValues(alpha: 0.85),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: c.accentInk.withValues(alpha: 0.4)),
                                  ),
                                  child: Icon(Icons.drag_indicator, size: 16, color: c.accentInk),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SecondaryButton(
                  label: l.cancel,
                  onPressed: widget.busy ? null : widget.onCancel,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: AccentButton(
                  label: l.captchaVerify,
                  onPressed: widget.busy || _solution == null || _trail == null
                      ? null
                      : () => widget.onVerify(_solution!, _trail!),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DecodedImage {
  const _DecodedImage(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width;
  final int height;
}
