import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../app/zen.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_live_feed.dart';
import '../data/sahi_race.dart';

/// The live feed as an orbit: ticks drift in as particles and the ring of
/// the engine reading them takes them in. Tap the ring to switch engines.
class StreamScreen extends StatelessWidget {
  const StreamScreen({super.key, required this.feed, required this.race});

  final SahiLiveFeed feed;
  final SahiRace race;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'A live market,\nread by '),
              TextSpan(
                text: 'Dart',
                style: Zen.serif(34, color: Zen.dart, italic: true),
              ),
              const TextSpan(text: ' or '),
              TextSpan(
                text: 'Rust',
                style: Zen.serif(34, color: Zen.rust, italic: true),
              ),
              const TextSpan(text: '.'),
            ],
          ),
          style: Zen.serif(34),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final size = math.min(
                box.maxWidth,
                MediaQuery.sizeOf(context).height * .46,
              );
              return Center(
                child: SizedBox.square(
                  dimension: math.min(size, box.maxHeight),
                  child: _Orbit(feed: feed, race: race),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Orbit extends StatefulWidget {
  const _Orbit({required this.feed, required this.race});

  final SahiLiveFeed feed;
  final SahiRace race;

  @override
  State<_Orbit> createState() => _OrbitState();
}

class _OrbitState extends State<_Orbit> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }
  final _OrbitModel _model = _OrbitModel();
  Duration _last = Duration.zero;

  @override
  void dispose() {
    _ticker.dispose();
    _model.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final dt = _last == Duration.zero
        ? 1 / 60
        : (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final feed = widget.feed;
    _model.step(
      seconds: elapsed.inMicroseconds / 1e6,
      dt: dt.clamp(0, .05),
      speed: _speedFor(feed.microsPerTick),
      flowing: feed.status == SahiFeedStatus.live && !widget.race.running,
      color: Zen.of(feed.engine),
    );
  }

  /// Faster engine, faster drift: logarithmic in the cost per tick, so the
  /// two engines differ visibly without either leaving the screen.
  static double _speedFor(double? micros) {
    if (micros == null || micros <= 0) return 1.2;
    return (1.2 + .5 * (math.log(12 / micros) / math.ln2)).clamp(.6, 3);
  }

  void _toggle() {
    if (widget.race.running) return;
    HapticFeedback.lightImpact();
    _model.kick();
    widget.feed.select(
      widget.feed.engine == SahiEngineKind.dart
          ? SahiEngineKind.rust
          : SahiEngineKind.dart,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Switch engine',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggle,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(painter: _OrbitPainter(_model)),
            ),
            Center(
              child: ListenableBuilder(
                listenable: Listenable.merge([widget.feed, widget.race]),
                builder: (context, _) => _Readout(
                  feed: widget.feed,
                  racing: widget.race.running,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Readout extends StatelessWidget {
  const _Readout({required this.feed, required this.racing});

  final SahiLiveFeed feed;
  final bool racing;

  @override
  Widget build(BuildContext context) {
    final micros = feed.microsPerTick;
    final value = racing
        ? 'racing'
        : switch (feed.status) {
            SahiFeedStatus.failed => 'offline',
            SahiFeedStatus.live when micros != null =>
              '${micros.toStringAsFixed(1)} µs',
            _ => '·',
          };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 500),
          curve: Zen.ease,
          style: Zen.serif(
            22,
            color: Zen.of(feed.engine),
            italic: true,
            weight: 400,
          ),
          child: Text(feed.engine.label),
        ),
        const SizedBox(height: 4),
        Text(value, style: Zen.mono(12, color: Zen.dim)),
      ],
    );
  }
}

/// Particle and ring state, stepped once per frame.
class _OrbitModel extends ChangeNotifier {
  static const int _count = 90;
  final math.Random _random = math.Random();

  // Radius as a fraction of the orbit's width, angle, own speed.
  final Float64List _r = Float64List(_count);
  final Float64List _a = Float64List(_count);
  final Float64List _s = Float64List(_count);

  double seconds = 0;
  double ringKick = 0;
  double flow = 0; // eases in and out with the feed
  Color color = Zen.dart;

  static const double ring = .3; // ring radius / width
  static const double band = .32; // particle band beyond the ring

  _OrbitModel() {
    for (var i = 0; i < _count; i++) {
      _r[i] = ring + _random.nextDouble() * band;
      _a[i] = _random.nextDouble() * math.pi * 2;
      _s[i] = .6 + _random.nextDouble() * 1.4;
    }
  }

  void kick() => ringKick = 1;

  void step({
    required double seconds,
    required double dt,
    required double speed,
    required bool flowing,
    required Color color,
  }) {
    this.seconds = seconds;
    this.color = color;
    final frames = dt * 60;
    flow += ((flowing ? 1 : .15) - flow) * math.min(1, .05 * frames);
    ringKick *= math.pow(.92, frames);
    // Prototype units: px per frame on a 390-wide orbit.
    final inward = speed * flow * frames / 390;
    for (var i = 0; i < _count; i++) {
      _r[i] -= _s[i] * inward;
      _a[i] += .004 * frames;
      if (_r[i] < ring) {
        _r[i] = ring + band;
        _a[i] = _random.nextDouble() * math.pi * 2;
      }
    }
    notifyListeners();
  }
}

class _OrbitPainter extends CustomPainter {
  _OrbitPainter(this.model) : super(repaint: model);

  final _OrbitModel model;
  final Paint _dot = Paint();
  final Paint _ring = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeJoin = StrokeJoin.round;
  final Paint _glow = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final c = size.center(Offset.zero);
    final m = model;

    for (var i = 0; i < _OrbitModel._count; i++) {
      final f = 1 - (m._r[i] - _OrbitModel.ring) / _OrbitModel.band;
      _dot.color = Zen.ink.withValues(alpha: (.15 + f * .6) * (.4 + .6 * m.flow));
      final r = m._r[i] * w;
      canvas.drawRect(
        Rect.fromCenter(
          center: c + Offset(math.cos(m._a[i]) * r, math.sin(m._a[i]) * r),
          width: 1.6,
          height: 1.6,
        ),
        _dot,
      );
    }

    final t = m.seconds;
    final big = 2 + m.ringKick * 14;
    final radius = _OrbitModel.ring * w;
    final path = Path();
    for (var i = 0; i <= 120; i++) {
      final a = i / 120 * math.pi * 2;
      final rr = radius +
          math.sin(a * 6 + t * 3) * big * w / 390 +
          math.sin(a * 11 - t * 5) * 1.5 * w / 390;
      final p = c + Offset(math.cos(a) * rr, math.sin(a) * rr);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    path.close();
    _glow.color = m.color.withValues(alpha: .55);
    _ring.color = m.color;
    canvas
      ..drawPath(path, _glow)
      ..drawPath(path, _ring);
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.model != model;
}
