import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/windows_tunnel_engine.dart';
import '../../state/providers.dart';
import '../../widgets/ui.dart';

typedef Rate = ({double down, double up});

String _formatRateBytes(double value) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return '${value.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}

class TrafficChart extends ConsumerStatefulWidget {
  const TrafficChart({super.key});
  @override
  ConsumerState<TrafficChart> createState() => _TrafficChartState();
}

class _TrafficChartState extends ConsumerState<TrafficChart> {
  final history = <Rate>[];
  final clock = Stopwatch()..start();
  int? down, up;
  Timer? timer;
  late final StreamSubscription<dynamic> subscription;

  @override
  void initState() {
    super.initState();
    final engine = ref.read(tunnelEngineProvider);
    subscription = engine.events.listen((event) {
      if (!mounted || event.kind != 'traffic') return;
      final seconds = clock.elapsedMicroseconds / 1e6;
      if (down != null && seconds < .35) return;
      clock.reset();
      setState(() {
        if (down != null && event.down >= down! && event.up >= up!) {
          history.add((
            down: (event.down - down!) / seconds,
            up: (event.up - up!) / seconds,
          ));
          if (history.length > 45) history.removeAt(0);
        } else {
          history.clear();
        }
        down = event.down;
        up = event.up;
      });
    });
    if (engine is WindowsTunnelEngine) {
      engine.sampleTraffic();
      timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => engine.sampleTraffic(),
      );
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    subscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rate = history.lastOrNull;
    final rx = colors.primary;
    final tx = colors.brightness == Brightness.dark
        ? Colors.orange.shade300
        : Colors.deepOrange.shade800;
    return AppCard(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final pair in [('↓', rate?.down, rx), ('↑', rate?.up, tx)])
                Flexible(
                  child: FittedBox(
                    child: Text(
                      '${pair.$1} ${pair.$2 == null ? "—" : "${_formatRateBytes(pair.$2!)}/s"}',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: pair.$3,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              Flexible(
                child: FittedBox(
                  child: Text(
                    down == null
                        ? 'Session —'
                        : 'Σ ${_formatRateBytes((down! + up!).toDouble())}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          RepaintBoundary(
            child: SizedBox(
              height: 44,
              width: double.infinity,
              child: TweenAnimationBuilder<double>(
                key: ValueKey(history.lastOrNull),
                tween: Tween(begin: 0.0, end: 1.0),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 450),
                builder: (_, progress, _) => CustomPaint(
                  painter: _Graph(List.of(history), rx, tx, progress),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Graph extends CustomPainter {
  _Graph(this.data, this.rx, this.tx, this.progress);
  final List<Rate> data;
  final Color rx, tx;
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    final peak = data.fold<double>(
      1024,
      (m, r) => math.max(m, math.max(r.down, r.up)),
    );
    canvas.clipRect(Offset.zero & size);
    for (final download in [true, false]) {
      final path = Path();
      final step = size.width / 44;
      var last = Offset.zero;
      for (var i = 0; i < data.length; i++) {
        final sample = data[i];
        final x = size.width - (data.length - 2 - i + progress) * step;
        final y =
            size.height -
            2 -
            (size.height - 5) * (download ? sample.down : sample.up) / peak;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.cubicTo(last.dx + step / 2, last.dy, x - step / 2, y, x, y);
        }
        last = Offset(x, y);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = (download ? rx : tx)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_Graph oldDelegate) => true;
}
