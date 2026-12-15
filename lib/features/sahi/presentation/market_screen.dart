import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../app/zen.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_live_feed.dart';
import '../data/sahi_race.dart';
import '../domain/sahi_store.dart';

/// One instrument, read calmly: price, a line, five levels of the book.
///
/// The feed updates many times a second; this screen samples it a few
/// times a second so the numbers can settle and stay readable.
class MarketScreen extends StatefulWidget {
  const MarketScreen({super.key, required this.feed, required this.race});

  final SahiLiveFeed feed;
  final SahiRace race;

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends State<MarketScreen> {
  static const Duration _sample = Duration(milliseconds: 450);

  Timer? _timer;
  _Snapshot _shot = const _Snapshot.empty();

  SahiInstrumentState get _state {
    final store = widget.feed.controller.store;
    return store.byId[store.chartInstrumentId]!;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Sample only while visible (the shell disables tickers when hidden).
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && _timer == null) {
      _read();
      _timer = Timer.periodic(_sample, (_) => _read());
    } else if (!visible) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _read() {
    final next = _Snapshot.of(_state);
    if (next != _shot) setState(() => _shot = next);
  }

  @override
  Widget build(BuildContext context) {
    final s = _shot;
    final change = s.change;
    final changeColor = (change ?? 0) < 0 ? Zen.down : Zen.up;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _state.info.symbol.toUpperCase(),
                style: Zen.sans(11, tracking: 2.4),
              ),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([widget.feed, widget.race]),
              builder: (context, _) => _EngineWords(
                engine: widget.feed.engine,
                enabled: !widget.race.running,
                onSelect: widget.feed.select,
              ),
            ),
            const SizedBox(width: 24), // room for the connection dot
          ],
        ),
        const Flexible(child: SizedBox(height: 48)),
        _RollingPrice(text: s.ltp == null ? '·' : formatRupees(s.ltp!)),
        const SizedBox(height: 12),
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 400),
          style: Zen.mono(13, color: changeColor),
          child: Text(
            change == null
                ? ' '
                : '${change < 0 ? '−' : '+'}${formatRupees(change.abs())}'
                      '   ${s.changePercent!.abs().toStringAsFixed(2)}%',
          ),
        ),
        const Flexible(child: SizedBox(height: 32)),
        // Up to 190 high; shrinks first on short screens.
        Flexible(
          flex: 4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 190),
            child: ListenableBuilder(
              listenable: widget.feed,
              builder: (context, _) => _LineChart(
                series: s.series,
                end: s.end,
                color: Zen.of(widget.feed.engine),
              ),
            ),
          ),
        ),
        const Spacer(),
        _Depth(shot: s),
      ],
    );
  }
}

/// Paise as rupees with Indian digit grouping: 1,23,456.78.
String formatRupees(int paise) {
  final rupees = paise ~/ 100;
  final fraction = (paise % 100).toString().padLeft(2, '0');
  final digits = rupees.toString();
  if (digits.length <= 3) return '$digits.$fraction';
  final head = digits.substring(0, digits.length - 3);
  final tail = digits.substring(digits.length - 3);
  final groups = <String>[];
  for (var end = head.length; end > 0; end -= 2) {
    groups.insert(0, head.substring(math.max(0, end - 2), end));
  }
  return '${groups.join(',')},$tail.$fraction';
}

/// What the screen shows, copied out of the store at one moment.
class _Snapshot {
  const _Snapshot.empty()
    : ltp = null,
      change = null,
      changePercent = null,
      series = const [],
      end = 0,
      bids = const [],
      asks = const [];

  _Snapshot.of(SahiInstrumentState s)
    : ltp = s.ltp,
      change = s.changePaise,
      changePercent = s.changePercent,
      series = [
        for (final c in s.candles.skip(math.max(0, s.candles.length - 90)))
          c.close,
      ],
      end = s.candles.isEmpty
          ? 0
          : s.candles.last.intervalStartMicros ~/ 1000000,
      bids = [
        for (var i = 0; i < math.min(5, s.bids.count); i++)
          (s.bids.prices[i], s.bids.quantities[i]),
      ],
      asks = [
        for (var i = 0; i < math.min(5, s.asks.count); i++)
          (s.asks.prices[i], s.asks.quantities[i]),
      ];

  final int? ltp;
  final int? change;
  final double? changePercent;

  /// Close of each one-second candle, oldest first.
  final List<int> series;

  /// Second of the last candle in [series].
  final int end;
  final List<(int, int)> bids;
  final List<(int, int)> asks;

  @override
  bool operator ==(Object other) =>
      other is _Snapshot &&
      other.ltp == ltp &&
      other.end == end &&
      other.series.length == series.length &&
      (series.isEmpty || other.series.last == series.last) &&
      _sameLevels(other.bids, bids) &&
      _sameLevels(other.asks, asks);

  static bool _sameLevels(List<(int, int)> a, List<(int, int)> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(ltp, series.length, bids.length);
}

/// "Dart  Rust", the active one coloured with a small dot under it.
class _EngineWords extends StatelessWidget {
  const _EngineWords({
    required this.engine,
    required this.enabled,
    required this.onSelect,
  });

  final SahiEngineKind engine;
  final bool enabled;
  final ValueChanged<SahiEngineKind> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      spacing: 18,
      children: [
        for (final e in SahiEngineKind.values)
          Semantics(
            button: true,
            selected: e == engine,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled && e != engine
                  ? () {
                      HapticFeedback.selectionClick();
                      onSelect(e);
                    }
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 450),
                      curve: Zen.ease,
                      style: Zen.sans(
                        13,
                        color: e == engine ? Zen.of(e) : Zen.dim,
                      ),
                      child: Text(e.label),
                    ),
                    const SizedBox(height: 4),
                    AnimatedScale(
                      scale: e == engine ? 1 : 0,
                      duration: const Duration(milliseconds: 500),
                      curve: Zen.spring,
                      child: SizedBox.square(
                        dimension: 3,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Zen.of(e),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Each digit rolls on its own column, springing to the new value.
class _RollingPrice extends StatelessWidget {
  const _RollingPrice({required this.text});

  final String text;
  static const double _size = 54;

  @override
  Widget build(BuildContext context) {
    final style = Zen.mono(_size);
    // Key digits from the right, so a new leading digit doesn't shift the
    // others' columns.
    final chars = text.split('');
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < chars.length; i++)
            _isDigit(chars[i])
                ? _Digit(
                    key: ValueKey(chars.length - i),
                    value: int.parse(chars[i]),
                    style: style,
                  )
                : Text(chars[i], style: style),
        ],
      ),
    );
  }

  static bool _isDigit(String c) => c.codeUnitAt(0) ^ 0x30 <= 9;
}

class _Digit extends StatelessWidget {
  const _Digit({super.key, required this.value, required this.style});

  final int value;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final h = style.fontSize!;
    // An invisible "0" sizes the column (mono digits share one width); the
    // 0-9 strip rolls inside it.
    return ClipRect(
      child: Stack(
        children: [
          SizedBox(
            height: h,
            child: Center(
              child: Text(
                '0',
                style: style.copyWith(color: const Color(0x00000000)),
              ),
            ),
          ),
          Positioned.fill(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: value.toDouble()),
              duration: const Duration(milliseconds: 600),
              curve: Zen.spring,
              builder: (context, v, child) =>
                  Transform.translate(offset: Offset(0, -v * h), child: child),
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: 0,
                maxHeight: h * 10,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var d = 0; d <= 9; d++)
                      SizedBox(
                        height: h,
                        child: Center(child: Text('$d', style: style)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A thin line that eases toward each new sample, with a breathing end dot.
class _LineChart extends StatefulWidget {
  const _LineChart({
    required this.series,
    required this.end,
    required this.color,
  });

  final List<int> series;
  final int end;
  final Color color;

  @override
  State<_LineChart> createState() => _LineChartState();
}

class _LineChartState extends State<_LineChart>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  final _ChartModel _model = _ChartModel();

  @override
  void dispose() {
    _ticker.dispose();
    _model.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    _model.step(widget.series, widget.end, widget.color, elapsed);
  }

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: RepaintBoundary(child: CustomPaint(painter: _ChartPainter(_model))),
  );
}

class _ChartModel extends ChangeNotifier {
  List<double> shown = [];
  int end = 0; // second of the last shown point
  double lo = 0, hi = 1;
  Color color = Zen.dart;
  double pulse = 0;

  void step(List<int> target, int targetEnd, Color color, Duration elapsed) {
    this.color = color;
    pulse = (elapsed.inMilliseconds % 1100) / 1100;
    if (target.isEmpty) {
      shown = [];
    } else {
      if (targetEnd != end || shown.length != target.length) {
        // Carry each point over by its second, so new candles slide the
        // line along instead of morphing it.
        final old = shown;
        shown = [
          for (var i = 0; i < target.length; i++)
            switch (old.length -
                1 -
                (end - (targetEnd - (target.length - 1 - i)))) {
              final j when j >= 0 && j < old.length => old[j],
              _ => target[i].toDouble(),
            },
        ];
        if (old.isEmpty) {
          lo = target.reduce(math.min) - 1.0;
          hi = target.reduce(math.max) + 1.0;
        }
        end = targetEnd;
      }
      for (var i = 0; i < target.length; i++) {
        shown[i] += (target[i] - shown[i]) * .18;
      }
      var min = shown.first, max = shown.first;
      for (final v in shown) {
        if (v < min) min = v;
        if (v > max) max = v;
      }
      final pad = math.max(1, (max - min) * .08);
      lo += (min - pad - lo) * .18;
      hi += (max + pad - hi) * .18;
      if (hi - lo < 1) hi = lo + 1;
    }
    notifyListeners();
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.model) : super(repaint: model);

  final _ChartModel model;

  @override
  void paint(Canvas canvas, Size size) {
    final m = model;
    final v = m.shown;
    if (v.length < 2) {
      final y = size.height / 2;
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()
          ..color = Zen.faint
          ..strokeWidth = 1,
      );
      return;
    }
    Offset at(int i) => Offset(
      i / (v.length - 1) * size.width,
      2 + (1 - (v[i] - m.lo) / (m.hi - m.lo)) * (size.height - 4),
    );
    final line = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < v.length; i++) {
      final p = at(i);
      line.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas
      ..drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              m.color.withValues(alpha: .13),
              m.color.withValues(alpha: 0),
            ],
          ).createShader(Offset.zero & size),
      )
      ..drawPath(
        line,
        Paint()
          ..color = m.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..strokeJoin = StrokeJoin.round,
      );
    final end = at(v.length - 1);
    canvas
      ..drawCircle(
        end,
        2 + m.pulse * 10,
        Paint()
          ..color = m.color.withValues(alpha: .5 * (1 - m.pulse))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      )
      ..drawCircle(end, 2, Paint()..color = m.color);
  }

  @override
  bool shouldRepaint(_ChartPainter old) => old.model != model;
}

/// Five levels: bid size grows left from the middle, ask size right.
class _Depth extends StatelessWidget {
  const _Depth({required this.shot});

  final _Snapshot shot;

  @override
  Widget build(BuildContext context) {
    var maxQty = 1;
    for (final (_, q) in [...shot.bids, ...shot.asks]) {
      if (q > maxQty) maxQty = q;
    }
    final style = Zen.mono(10.5, color: Zen.dim);
    return Column(
      spacing: 9,
      children: [
        for (var i = 0; i < 5; i++)
          Row(
            children: [
              SizedBox(
                width: 64,
                child: Text(
                  i < shot.bids.length ? formatRupees(shot.bids[i].$1) : '',
                  style: style,
                ),
              ),
              Expanded(
                child: _Bar(
                  fraction: i < shot.bids.length ? shot.bids[i].$2 / maxQty : 0,
                  color: Zen.up,
                  alignment: Alignment.centerRight,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _Bar(
                  fraction: i < shot.asks.length ? shot.asks[i].$2 / maxQty : 0,
                  color: Zen.down,
                  alignment: Alignment.centerLeft,
                ),
              ),
              SizedBox(
                width: 64,
                child: Text(
                  i < shot.asks.length ? formatRupees(shot.asks[i].$1) : '',
                  style: style,
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.fraction,
    required this.color,
    required this.alignment,
  });

  final double fraction;
  final Color color;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: fraction.clamp(0, 1)),
      duration: const Duration(milliseconds: 600),
      curve: Zen.ease,
      builder: (context, f, _) => Align(
        alignment: alignment,
        child: FractionallySizedBox(
          widthFactor: f,
          child: SizedBox(height: 1, child: ColoredBox(color: color)),
        ),
      ),
    );
  }
}
