import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/runtime_probe.dart';
import '../data/sahi_live_feed.dart';
import '../domain/sahi_store.dart';
import '../domain/sahi_universe.dart';
import '../../../app/glyph_atlas.dart';

/// Paise as rupees with Indian digit grouping: 12345678901 → 12,34,56,789.01.
String formatRupees(int paise) {
  final rupees = (paise ~/ 100).toString();
  final fraction = (paise % 100).toString().padLeft(2, '0');
  if (rupees.length <= 3) return '$rupees.$fraction';
  final head = rupees.substring(0, rupees.length - 3);
  final tail = rupees.substring(rupees.length - 3);
  final groups = <String>[];
  for (var end = head.length; end > 0; end -= 2) {
    groups.insert(0, head.substring(math.max(0, end - 2), end));
  }
  return '${groups.join(',')},$tail.$fraction';
}

/// Exchange time (IST) of a feed timestamp in µs.
String _clock(int micros) {
  final t = DateTime.fromMicrosecondsSinceEpoch(
    micros,
    isUtc: true,
  ).add(const Duration(hours: 5, minutes: 30));
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String _signed(int paise) =>
    '${paise < 0 ? '−' : '+'}${formatRupees(paise.abs())}';

String _percent(double? p) =>
    p == null ? '' : '${p < 0 ? '−' : '+'}${p.abs().toStringAsFixed(2)}%';

Color _tone(num? change) => (change ?? 0) < 0 ? Bench.down : Bench.up;

/// One trade seen by a refresh: the chart instrument's last trade then.
class _Trade {
  const _Trade(this.timeMillis, this.price, this.volume, this.up);

  final int timeMillis;
  final int price;

  /// Volume traded since the previous refresh; null without one.
  final int? volume;

  /// Tick rule against the previous row; null for the first row.
  final bool? up;
}

/// A trading screen built from the feed: index tape, the chart
/// instrument's candles and book, a watchlist and recent trades,
/// each part redrawn in the frames its data moves, while on screen.
class MarketScreen extends StatefulWidget {
  const MarketScreen({super.key, required this.feed, required this.probe});

  final SahiLiveFeed feed;
  final RuntimeProbe probe;

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends State<MarketScreen> {
  static const int _watchRows = 10;
  static const int _tradeRows = 8;

  late final SahiStore _store = widget.feed.controller.store;
  late final List<SahiInstrumentInfo> _indices = _store.universe.indices;
  late final List<SahiInstrumentInfo> _stocks = _store.universe.stocks;

  // What each live part repaints on. The store notifies each signal at most
  // once per frame, so a part rebuilds only in frames where its data moved.
  late final Listenable _tapeSignals = Listenable.merge([
    for (final info in _indices) _store.byId[info.id]!.priceSignal,
  ]);
  // The feed notifies only on state changes (engine, status), not per tick;
  // a benchmark's engine switch shows on the next tick or probe update.
  late final Listenable _quoteSignals = Listenable.merge([
    _chart.priceSignal,
    widget.probe,
    widget.feed,
  ]);
  late final Listenable _chartSignals = Listenable.merge([
    _chart.candleSignal,
    _chart.priceSignal,
  ]);
  late final Listenable _statsSignals = Listenable.merge([
    _chart.priceSignal,
    _chart.depthSignal,
    _chart.candleSignal,
  ]);

  /// Bumped on every chart build, so the candle painter repaints.
  int _chartBuilds = 0;

  /// Candle length in seconds.
  int _interval = 1;

  /// Candle under the finger, counted back from the newest (0).
  int? _cursor;

  final List<_Trade> _trades = [];
  int? _lastTradeTime;
  int? _lastVolume;

  SahiInstrumentState get _chart => _store.byId[_store.chartInstrumentId]!;

  /// Adds the chart instrument's latest trade, if it is new.
  void _recordTrade() {
    final s = _chart;
    final time = s.lastTradeTime, price = s.ltp;
    if (time != null && price != null && time != _lastTradeTime) {
      final prior = _trades.isEmpty ? null : _trades.first;
      final volume = s.volume;
      final last = _lastVolume;
      _trades.insert(
        0,
        _Trade(
          time,
          price,
          last == null || volume <= last ? null : volume - last,
          prior == null
              ? null
              : price == prior.price
              ? prior.up
              : price > prior.price,
        ),
      );
      if (_trades.length > _tradeRows) _trades.removeLast();
      _lastTradeTime = time;
      _lastVolume = volume;
    } else if (time == null) {
      _trades.clear();
      _lastTradeTime = null;
      _lastVolume = null;
    }
  }

  void _pick(double x, double width) {
    final back = (width - _CandlePainter.axis - x) / _CandlePainter.slot;
    final cursor = math.max(0, back.floor());
    if (cursor != _cursor) setState(() => _cursor = cursor);
  }

  void _release() => setState(() => _cursor = null);

  /// The 1 s candles merged into [_interval]-second ones.
  List<Candle> _candles(List<Candle> source) {
    if (_interval == 1) return source;
    final span = _interval * 1000000;
    final out = <Candle>[];
    for (final c in source) {
      final start = c.intervalStartMicros ~/ span * span;
      final last = out.isEmpty ? null : out.last;
      if (last != null && last.intervalStartMicros == start) {
        last
          ..high = math.max(last.high, c.high)
          ..low = math.min(last.low, c.low)
          ..close = c.close
          ..volume = c.volume;
      } else {
        out.add(
          Candle(
            intervalStartMicros: start,
            open: c.open,
            high: c.high,
            low: c.low,
            close: c.close,
            volume: c.volume,
          ),
        );
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    // Built again only for the interval and the chart cursor. Each live
    // part listens to its own store signals, only while on screen, and
    // rebuilds on its own, so the static ones (headers, notes) are not
    // rebuilt with them.
    Widget live(Listenable signals, Widget Function() child) =>
        LiveBuilder(listenable: signals, builder: (_) => child());

    return ListView(
      padding: const EdgeInsets.only(top: 10, bottom: 24),
      children: [
        live(_tapeSignals, () => _Tape(store: _store, indices: _indices)),
        const SizedBox(height: 14),
        live(_quoteSignals, _quote),
        const SizedBox(height: 14),
        live(_chartSignals, _chartBlock),
        const SizedBox(height: 6),
        Text(
          'Drag across the chart to read a candle.',
          style: Bench.label(12, color: Bench.faint),
        ),
        const SizedBox(height: 24),
        live(_chart.depthSignal, () => _Book(state: _chart)),
        const SizedBox(height: 24),
        const SectionHeader('Contract'),
        live(
          _statsSignals,
          () => _Stats(state: _chart, candles: _chart.candles.length),
        ),
        const SizedBox(height: 24),
        SectionHeader(
          'Watchlist',
          trailing: Text(
            'flash: changed in the last 200 ms',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        _Watchlist(store: _store, stocks: _stocks, rows: _watchRows),
        const SizedBox(height: 24),
        SectionHeader(
          'Last trades',
          trailing: Text(
            'latest trade each frame, volume since the last',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        live(_chart.priceSignal, () {
          _recordTrade();
          return _Trades(trades: _trades);
        }),
      ],
    );
  }

  /// Symbol, frame timings, last price and change.
  Widget _quote() {
    final s = _chart;
    final change = s.changePaise;
    final run = widget.probe.latest;
    final engine = widget.feed.controller.engine ?? widget.feed.engine;
    String ms(int micros) => (micros / 1000).toStringAsFixed(1);
    // Stretch, so rows get the list's full width as before.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(s.info.symbol, style: Bench.heading(17)),
            const SizedBox(width: 6),
            Text('NFO', style: Bench.label(12, color: Bench.faint)),
            const SizedBox(width: 10),
            // Which engine feeds this screen, in its colour. The controller's
            // engine, not the feed's pick: a benchmark run switches engines
            // on the controller without changing the feed's selection.
            Text(
              engine.label,
              style: Bench.label(12, color: Bench.of(engine), weight: 700),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                run == null || run.frames == 0
                    ? ''
                    : 'frame ${ms(run.buildP50Micros)} / '
                          '${ms(run.rasterP50Micros)} ms · '
                          '${run.framesPerSecond.round()} fps',
                style: Bench.label(12, color: Bench.faint),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              s.ltp == null ? '–' : formatRupees(s.ltp!),
              style: Bench.heading(28),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                change == null
                    ? ''
                    : '${_signed(change)} (${_percent(s.changePercent)})',
                style: Bench.label(14, color: _tone(change), weight: 600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Interval picker, the candle under the cursor and the chart.
  Widget _chartBlock() {
    final s = _chart;
    final candles = _candles(s.candles);
    final index = candles.isEmpty
        ? -1
        : candles.length - 1 - (_cursor ?? 0).clamp(0, candles.length - 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox(
              width: 132,
              child: Segmented<int>(
                values: const [1, 5, 15],
                selected: _interval,
                label: (v) => '${v}s',
                onSelect: (v) => setState(() {
                  _interval = v;
                  _cursor = null;
                }),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _OhlcLine(
                candle: index < 0 ? null : candles[index],
                pinned: _cursor != null,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            return GestureDetector(
              onHorizontalDragStart: (d) => _pick(d.localPosition.dx, w),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, w),
              onHorizontalDragEnd: (_) => _release(),
              onLongPressStart: (d) => _pick(d.localPosition.dx, w),
              onLongPressMoveUpdate: (d) => _pick(d.localPosition.dx, w),
              onLongPressEnd: (_) => _release(),
              child: SizedBox(
                height: 240,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _CandlePainter(
                    candles: candles,
                    interval: _interval,
                    ltp: s.ltp,
                    cursor: _cursor,
                    frame: _chartBuilds++,
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Indices in one strip, like a ticker tape.
class _Tape extends StatelessWidget {
  const _Tape({required this.store, required this.indices});

  final SahiStore store;
  final List<SahiInstrumentInfo> indices;

  static const double _spacing = 18;

  @override
  Widget build(BuildContext context) {
    final values = GlyphAtlas.of(
      Bench.label(12, color: Bench.text),
      MediaQuery.devicePixelRatioOf(context),
    );
    final quotes = [
      for (final info in indices) _TapeQuote(store.byId[info.id]!, values),
    ];
    var width = 0.0;
    for (final q in quotes) {
      width += q.width + _spacing;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 32,
        color: Bench.surface,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            CustomPaint(
              size: Size(width, 0),
              painter: _TapePainter(quotes, values),
            ),
          ],
        ),
      ),
    );
  }
}

/// One index on the tape: symbol, then last price and change.
class _TapeQuote {
  _TapeQuote(SahiInstrumentState s, GlyphAtlas values)
    : symbol = TextCache.of(
        s.info.symbol,
        Bench.label(12, color: Bench.dim, weight: 600),
      ),
      price = ' ${s.ltp == null ? '–' : formatRupees(s.ltp!)}',
      change = ' ${_percent(s.changePercent)}',
      tone = _tone(s.changePaise) {
    width = symbol.width + values.measure(price) + values.measure(change);
  }

  final TextPainter symbol;
  final String price;
  final String change;
  final Color tone;
  late final double width;
}

/// Indices painted in one strip, numbers from a [GlyphAtlas].
class _TapePainter extends CustomPainter {
  _TapePainter(this.quotes, this.values);

  final List<_TapeQuote> quotes;
  final GlyphAtlas values;

  @override
  void paint(Canvas canvas, Size size) {
    final y = (size.height - values.height) / 2;
    var x = 0.0;
    for (final q in quotes) {
      q.symbol.paint(canvas, Offset(x, (size.height - q.symbol.height) / 2));
      x += q.symbol.width;
      values.add(q.price, x, y, Bench.text);
      x += values.measure(q.price);
      values.add(q.change, x, y, q.tone);
      x += values.measure(q.change) + _Tape._spacing;
    }
    values.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final nodes = <CustomPainterSemantics>[];
    var x = 0.0;
    for (final q in quotes) {
      nodes.add(
        CustomPainterSemantics(
          rect: Rect.fromLTWH(x, 0, q.width, size.height),
          properties: SemanticsProperties(
            label: '${q.symbol.plainText}${q.price}${q.change}',
            textDirection: TextDirection.ltr,
          ),
        ),
      );
      x += q.width + _Tape._spacing;
    }
    return nodes;
  };

  @override
  bool shouldRepaint(_TapePainter old) => true;
}

/// Open, high, low and close of one candle.
class _OhlcLine extends StatelessWidget {
  const _OhlcLine({required this.candle, required this.pinned});

  final Candle? candle;
  final bool pinned;

  @override
  Widget build(BuildContext context) {
    final c = candle;
    if (c == null) {
      return Text(
        'Waiting for ticks',
        style: Bench.label(13),
        textAlign: TextAlign.right,
      );
    }
    final faint = Bench.label(12, color: Bench.faint);
    final value = Bench.label(12, color: pinned ? Bench.text : Bench.dim);
    return FittedBox(
      alignment: Alignment.centerRight,
      fit: BoxFit.scaleDown,
      child: Text.rich(
        TextSpan(
          children: [
            if (pinned)
              TextSpan(
                text: '${_clock(c.intervalStartMicros)}  ',
                style: value,
              ),
            for (final (k, v) in [
              ('O', c.open),
              ('H', c.high),
              ('L', c.low),
              ('C', c.close),
            ]) ...[
              TextSpan(text: '$k ', style: faint),
              TextSpan(text: '${formatRupees(v)}  ', style: value),
            ],
          ],
        ),
      ),
    );
  }
}

/// Candles over a volume pane, price axis and last-price tag on the right.
class _CandlePainter extends CustomPainter {
  _CandlePainter({
    required this.candles,
    required this.interval,
    required this.ltp,
    required this.cursor,
    required this.frame,
  });

  final List<Candle> candles;
  final int interval;
  final int? ltp;
  final int? cursor;
  final int frame;

  static const double axis = 66;
  static const double slot = 7;
  static const double _volumeHeight = 40;
  static const double _timeHeight = 16;

  @override
  void paint(Canvas canvas, Size size) {
    final price = Rect.fromLTWH(
      0,
      0,
      size.width - axis,
      size.height - _volumeHeight - _timeHeight - 4,
    );
    final volume = Rect.fromLTWH(
      0,
      price.bottom + 4,
      price.width,
      _volumeHeight,
    );
    final label = Bench.label(11, color: Bench.faint);

    final n = math.min(candles.length, (price.width / slot).floor());
    if (n == 0) {
      paintText(
        canvas,
        'Waiting for ticks',
        price.center,
        Bench.label(13, color: Bench.faint),
        align: Alignment.center,
      );
      return;
    }
    final first = candles.length - n;

    var lo = candles[first].low, hi = candles[first].high;
    var maxVol = 1;
    for (var i = first; i < candles.length; i++) {
      lo = math.min(lo, candles[i].low);
      hi = math.max(hi, candles[i].high);
      if (i > 0) {
        maxVol = math.max(maxVol, candles[i].volume - candles[i - 1].volume);
      }
    }
    // At least ₹1 of range, so a quiet market isn't magnified into noise.
    final pad = math.max((hi - lo) * .08, 50.0);
    final yLo = lo - pad, yHi = hi + pad;
    double y(num paise) =>
        price.bottom - (paise - yLo) / (yHi - yLo) * price.height;

    final grid = Paint()..color = Bench.rule;
    for (final t in niceTicks(yLo / 100, yHi / 100, count: 3)) {
      final ty = y(t * 100).roundToDouble() + .5;
      canvas.drawLine(Offset(0, ty), Offset(price.right, ty), grid);
      paintText(
        canvas,
        formatRupees((t * 100).round()),
        Offset(size.width, ty),
        label,
        align: Alignment.centerRight,
      );
    }

    double x(int i) => price.right - (candles.length - i) * slot + slot / 2;
    final wick = Paint()..strokeWidth = 1;
    final body = Paint();
    for (var i = first; i < candles.length; i++) {
      final c = candles[i];
      final color = c.close >= c.open ? Bench.up : Bench.down;
      final cx = x(i).roundToDouble() + .5;
      wick.color = color;
      canvas.drawLine(Offset(cx, y(c.high)), Offset(cx, y(c.low)), wick);
      final top = y(math.max(c.open, c.close));
      final bottom = math.max(y(math.min(c.open, c.close)), top + 1);
      body.color = color;
      canvas.drawRect(Rect.fromLTRB(cx - 2.5, top, cx + 2.5, bottom), body);

      if (i > 0) {
        final v = c.volume - candles[i - 1].volume;
        final h = v / maxVol * (volume.height - 2);
        body.color = color.withValues(alpha: .35);
        canvas.drawRect(
          Rect.fromLTRB(cx - 2.5, volume.bottom - h, cx + 2.5, volume.bottom),
          body,
        );
      }
      final second = c.intervalStartMicros ~/ 1000000;
      if (second % (15 * interval) == 0 &&
          x(i) > 28 &&
          x(i) < price.right - 28) {
        paintText(
          canvas,
          _clock(c.intervalStartMicros),
          Offset(x(i), volume.bottom + 4),
          label,
          align: Alignment.topCenter,
        );
      }
    }

    // Last price: dashed line and a tag on the axis.
    final last = ltp;
    if (last != null && last >= yLo && last <= yHi) {
      final ly = y(last).roundToDouble() + .5;
      final tone = candles.last.close >= candles.last.open
          ? Bench.up
          : Bench.down;
      final dash = Paint()
        ..color = tone
        ..strokeWidth = 1;
      for (var dx = 0.0; dx < price.width; dx += 5) {
        canvas.drawLine(Offset(dx, ly), Offset(dx + 2, ly), dash);
      }
      final tag = RRect.fromRectAndRadius(
        Rect.fromLTWH(price.right + 4, ly - 9, axis - 4, 18),
        const Radius.circular(3),
      );
      canvas.drawRRect(tag, Paint()..color = tone);
      paintText(
        canvas,
        formatRupees(last),
        tag.center,
        Bench.label(11, color: Bench.bg, weight: 700),
        align: Alignment.center,
      );
    }

    final c = cursor;
    if (c != null && c < n) {
      final cx = x(candles.length - 1 - c).roundToDouble() + .5;
      canvas.drawLine(
        Offset(cx, price.top),
        Offset(cx, volume.bottom),
        Paint()
          ..color = Bench.text.withValues(alpha: .5)
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_CandlePainter old) =>
      old.frame != frame || old.cursor != cursor || old.interval != interval;
}

/// Bid and ask ladder with quantity bars and the buy/sell imbalance.
class _Book extends StatelessWidget {
  const _Book({required this.state});

  final SahiInstrumentState state;

  static const int _levels = 8;

  @override
  Widget build(BuildContext context) {
    final bids = state.bids, asks = state.asks;
    final rows = math.min(_levels, math.max(bids.count, asks.count));
    var maxQty = 1;
    for (var i = 0; i < rows; i++) {
      if (i < bids.count) maxQty = math.max(maxQty, bids.quantities[i]);
      if (i < asks.count) maxQty = math.max(maxQty, asks.quantities[i]);
    }
    final spread = bids.count > 0 && asks.count > 0
        ? asks.prices[0] - bids.prices[0]
        : null;
    final buy = state.totalBuyQty, sell = state.totalSellQty;
    final buyShare = buy + sell == 0 ? .5 : buy / (buy + sell);
    final head = Bench.label(11.5, color: Bench.faint);
    final pct = (buyShare * 100).toStringAsFixed(1);
    final sellPct = (100 - buyShare * 100).toStringAsFixed(1);

    return Column(
      children: [
        SectionHeader(
          'Order book',
          trailing: Text(
            spread == null ? '' : 'spread ${formatRupees(spread)}',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 6,
            child: Row(
              children: [
                Expanded(
                  flex: math.max(1, (buyShare * 1000).round()),
                  child: const ColoredBox(color: Bench.up),
                ),
                Expanded(
                  flex: math.max(1, ((1 - buyShare) * 1000).round()),
                  child: const ColoredBox(color: Bench.down),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            Expanded(
              child: Text(
                'Bids ${Fmt.count(buy)} · $pct%',
                style: Bench.label(12, color: Bench.up),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$sellPct% · ${Fmt.count(sell)} Asks',
                style: Bench.label(12, color: Bench.down),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            SizedBox(width: 30, child: Text('Ord', style: head)),
            Expanded(child: Text('Qty', style: head)),
            Text('Bid', style: head),
            const SizedBox(width: 12),
            Text('Ask', style: head),
            Expanded(
              child: Text('Qty', style: head, textAlign: TextAlign.right),
            ),
            SizedBox(
              width: 30,
              child: Text('Ord', style: head, textAlign: TextAlign.right),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (rows == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              'No depth yet',
              style: Bench.label(13, color: Bench.faint),
            ),
          ),
        if (rows > 0)
          SizedBox(
            width: double.infinity,
            height: rows * _BookPainter.rowHeight,
            child: CustomPaint(
              painter: _BookPainter(
                state,
                rows,
                maxQty,
                MediaQuery.devicePixelRatioOf(context),
              ),
            ),
          ),
      ],
    );
  }
}

/// Book rows painted in one pass: quantity bars, then every number from a
/// [GlyphAtlas], so a refresh costs no widget rebuilds or text layout per
/// level.
class _BookPainter extends CustomPainter {
  _BookPainter(this.state, this.rows, this.maxQty, this.dpr);

  final SahiInstrumentState state;
  final int rows;
  final int maxQty;
  final double dpr;

  static const double rowHeight = 26;
  static const double _middle = 6;
  static const double _ordersWidth = 30;
  static const double _pricePad = 4;

  static final Paint _bar = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final atlas = GlyphAtlas.of(Bench.label(13), dpr);
    final side = (size.width - _middle) / 2;
    final askLeft = side + _middle;
    final bids = state.bids, asks = state.asks;
    for (var i = 0; i < rows; i++) {
      final top = i * rowHeight;
      final y = top + (rowHeight - atlas.height) / 2;
      // Bids read outward from the middle like asks: price nearest it.
      if (i < bids.count) {
        final share = (bids.quantities[i] / maxQty).clamp(0, 1);
        _bar.color = Bench.up.withValues(alpha: .13);
        canvas.drawRect(
          Rect.fromLTWH(side - side * share, top, side * share, rowHeight),
          _bar,
        );
        atlas
          ..add('${bids.orders[i]}', 0, y, Bench.faint)
          ..add(Fmt.count(bids.quantities[i]), _ordersWidth, y, Bench.text)
          ..addRight(
            formatRupees(bids.prices[i]),
            side - _pricePad,
            y,
            Bench.up,
          );
      }
      if (i < asks.count) {
        final share = (asks.quantities[i] / maxQty).clamp(0, 1);
        _bar.color = Bench.down.withValues(alpha: .13);
        canvas.drawRect(
          Rect.fromLTWH(askLeft, top, side * share, rowHeight),
          _bar,
        );
        atlas
          ..add(
            formatRupees(asks.prices[i]),
            askLeft + _pricePad,
            y,
            Bench.down,
          )
          ..addRight(
            Fmt.count(asks.quantities[i]),
            size.width - _ordersWidth,
            y,
            Bench.text,
          )
          ..addRight('${asks.orders[i]}', size.width, y, Bench.faint);
      }
    }
    atlas.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final bids = state.bids, asks = state.asks;
    String level(SahiBookSide s, int i) => i < s.count
        ? '${s.orders[i]} ${Fmt.count(s.quantities[i])} '
              '${formatRupees(s.prices[i])}'
        : '';
    return [
      for (var i = 0; i < rows; i++)
        CustomPainterSemantics(
          rect: Rect.fromLTWH(0, i * rowHeight, size.width, rowHeight),
          properties: SemanticsProperties(
            label: 'Bid ${level(bids, i)}, ask ${level(asks, i)}',
            textDirection: TextDirection.ltr,
          ),
        ),
    ];
  };

  // The book is updated in place, so there is nothing to compare: this
  // painter is only made on a refresh.
  @override
  bool shouldRepaint(_BookPainter old) => true;
}

/// Watchlist rows painted in one pass, as in Post 1: symbols laid out once
/// and kept, numbers from a [GlyphAtlas].
class _WatchlistPainter extends CustomPainter {
  _WatchlistPainter(this.rows, this.moved, this.dpr);

  final List<SahiInstrumentState> rows;
  final Map<int, int> moved;
  final double dpr;

  static const double rowHeight = 32;
  static const double _ltpWidth = 96;
  static const double _changeWidth = 80;

  static final Paint _rule = Paint()..color = Bench.rule;
  static final Paint _flash = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final ltp = GlyphAtlas.of(Bench.label(13, color: Bench.text), dpr);
    final change = GlyphAtlas.of(Bench.label(13, weight: 600), dpr);
    final symbolStyle = Bench.label(13, color: Bench.text, weight: 600);
    final ltpLeft = size.width - _ltpWidth - _changeWidth;
    for (var i = 0; i < rows.length; i++) {
      final s = rows[i];
      final top = i * rowHeight;
      // Below the 1 px rule, centred in the rest of the row.
      double centre(double height) => top + 1 + (rowHeight - 1 - height) / 2;

      canvas.drawRect(Rect.fromLTWH(0, top, size.width, 1), _rule);
      final symbol = TextCache.of(
        s.info.symbol,
        symbolStyle,
        maxWidth: math.max(0, ltpLeft),
        ellipsis: true,
      );
      symbol.paint(canvas, Offset(0, centre(symbol.height)));
      if (moved[s.info.id] case final d?) {
        _flash.color = _tone(d).withValues(alpha: .14);
        canvas.drawRect(
          Rect.fromLTWH(ltpLeft, top + 1, _ltpWidth, rowHeight - 1),
          _flash,
        );
      }
      ltp.addRight(
        formatRupees(s.ltp!),
        size.width - _changeWidth - 4,
        centre(ltp.height),
        Bench.text,
      );
      change.addRight(
        _percent(s.changePercent),
        size.width,
        centre(change.height),
        _tone(s.changePaise),
      );
    }
    ltp.draw(canvas);
    change.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (var i = 0; i < rows.length; i++)
          CustomPainterSemantics(
            rect: Rect.fromLTWH(0, i * rowHeight, size.width, rowHeight),
            properties: SemanticsProperties(
              label:
                  '${rows[i].info.symbol} ${formatRupees(rows[i].ltp!)} '
                  '${_percent(rows[i].changePercent)}',
              textDirection: TextDirection.ltr,
            ),
          ),
      ];

  // Prices change in place; this painter is only made on a refresh.
  @override
  bool shouldRepaint(_WatchlistPainter old) => true;
}

/// Trade rows painted in one pass: numbers from a [GlyphAtlas], the tick
/// words laid out once and kept.
class _TradesPainter extends CustomPainter {
  _TradesPainter(this.trades, this.dpr);

  final List<_Trade> trades;
  final double dpr;

  static const double rowHeight = 28;
  static const double _tickWidth = 48;
  static const double _volumeWidth = 64;

  static final Paint _rule = Paint()..color = Bench.rule;

  @override
  void paint(Canvas canvas, Size size) {
    final atlas = GlyphAtlas.of(Bench.label(13), dpr);
    for (var i = 0; i < trades.length; i++) {
      final t = trades[i];
      final top = i * rowHeight;
      final y = top + 1 + (rowHeight - 1 - atlas.height) / 2;
      final color = _Trades._tickColor(t.up);

      canvas.drawRect(Rect.fromLTWH(0, top, size.width, 1), _rule);
      atlas
        ..add(_clock(t.timeMillis * 1000), 0, y, Bench.dim)
        ..addRight(
          formatRupees(t.price),
          size.width - _tickWidth - _volumeWidth,
          y,
          color,
        )
        ..addRight(
          t.volume == null ? '–' : Fmt.count(t.volume!),
          size.width - _tickWidth,
          y,
          Bench.text,
        );
      final tick = TextCache.of(
        _Trades._tickWord(t.up),
        Bench.label(13, color: color),
      );
      tick.paint(canvas, Offset(size.width - tick.width, y));
    }
    atlas.draw(canvas);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (var i = 0; i < trades.length; i++)
          CustomPainterSemantics(
            rect: Rect.fromLTWH(0, i * rowHeight, size.width, rowHeight),
            properties: SemanticsProperties(
              label:
                  '${_clock(trades[i].timeMillis * 1000)} '
                  '${formatRupees(trades[i].price)} '
                  '${trades[i].volume == null ? '' : Fmt.count(trades[i].volume!)} '
                  '${_Trades._tickWord(trades[i].up)}',
              textDirection: TextDirection.ltr,
            ),
          ),
      ];

  // The trade list changes in place; this painter is only made on a refresh.
  @override
  bool shouldRepaint(_TradesPainter old) => true;
}

/// Contract data in small tiles, three across.
class _Stats extends StatelessWidget {
  const _Stats({required this.state, required this.candles});

  final SahiInstrumentState state;
  final int candles;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final oiChange = s.openInterest == null || s.prevOpenInterest == null
        ? null
        : s.openInterest! - s.prevOpenInterest!;
    final cells = <(String, String, Color)>[
      ('Volume', Fmt.count(s.volume), Bench.text),
      (
        'Open interest',
        s.openInterest == null ? '–' : Fmt.count(s.openInterest!),
        Bench.text,
      ),
      (
        'OI change',
        oiChange == null ? '–' : Fmt.count(oiChange),
        oiChange == null ? Bench.text : _tone(oiChange),
      ),
      ('Prev close', formatRupees(s.info.prevClose), Bench.text),
      (
        'Band low',
        s.dprLower == null ? '–' : formatRupees(s.dprLower!),
        Bench.text,
      ),
      (
        'Band high',
        s.dprUpper == null ? '–' : formatRupees(s.dprUpper!),
        Bench.text,
      ),
      (
        'Last trade',
        s.lastTradeTime == null ? '–' : _clock(s.lastTradeTime! * 1000),
        Bench.text,
      ),
      (
        'Candles held',
        '$candles / ${SahiInstrumentState.maxCandles}',
        Bench.text,
      ),
      ('Depth levels', '${s.bids.count} / ${s.asks.count}', Bench.text),
    ];
    Widget cell((String, String, Color) c) => Container(
      color: Bench.surface,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(c.$1, style: Bench.label(11.5), maxLines: 1),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(c.$2, style: Bench.label(14, color: c.$3, weight: 600)),
          ),
        ],
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: ColoredBox(
        color: Bench.rule,
        child: Column(
          children: [
            for (var i = 0; i < cells.length; i += 3) ...[
              if (i > 0) const SizedBox(height: 1),
              Row(
                children: [
                  for (var k = i; k < i + 3; k++) ...[
                    if (k > i) const SizedBox(width: 1),
                    Expanded(child: cell(cells[k])),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Quoted stocks with LTP and change; a changed LTP flashes for a refresh.
/// The first [rows] stocks with a price, in universe order. A price that
/// changed in the last [flashMicros] is highlighted.
///
/// Listens, only while on screen, to the shown stocks and to the untraded
/// ones before the last of them: the only stocks that can enter the list.
class _Watchlist extends StatefulWidget {
  const _Watchlist({
    required this.store,
    required this.stocks,
    required this.rows,
  });

  /// How long a changed price stays highlighted.
  static const int flashMicros = 200000;

  final SahiStore store;
  final List<SahiInstrumentInfo> stocks;
  final int rows;

  @override
  State<_Watchlist> createState() => _WatchlistState();
}

class _WatchlistState extends State<_Watchlist> {
  bool _visible = false;

  /// Shown rows, and every stock whose price can change them.
  List<SahiInstrumentState> _shown = const [];
  List<SahiInstrumentState> _watched = const [];

  /// LTPs last seen, for flashing changed cells: [_moved] holds the last
  /// change of each cell and [_movedAt] when it happened.
  final Map<int, int> _previous = {};
  final Map<int, int> _moved = {};
  final Map<int, int> _movedAt = {};

  /// Fires when the oldest flash ends, so it goes out even if its row
  /// stops ticking.
  Timer? _flashEnd;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible == _visible) return;
    _visible = visible;
    if (!visible) {
      // A change seen on return happened while hidden, not just now.
      _listen(const []);
      _flashEnd?.cancel();
      _flashEnd = null;
      _previous.clear();
      _moved.clear();
      _movedAt.clear();
    }
    // Shown again: the build that follows catches up and listens.
  }

  @override
  void dispose() {
    _listen(const []);
    _flashEnd?.cancel();
    super.dispose();
  }

  void _changed() => setState(() {});

  void _listen(List<SahiInstrumentState> watched) {
    if (_sameStates(watched, _watched)) return;
    for (final s in _watched) {
      s.priceSignal.removeListener(_changed);
    }
    for (final s in watched) {
      s.priceSignal.addListener(_changed);
    }
    _watched = watched;
  }

  static bool _sameStates(
    List<SahiInstrumentState> a,
    List<SahiInstrumentState> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  /// Picks the shown rows, notes their price changes and listens to what
  /// can change them. Stocks past the last shown row are not visited.
  void _refresh() {
    final shown = <SahiInstrumentState>[];
    final watched = <SahiInstrumentState>[];
    for (final info in widget.stocks) {
      final s = widget.store.byId[info.id]!;
      watched.add(s);
      if (s.ltp == null) continue;
      shown.add(s);
      if (shown.length == widget.rows) break;
    }
    final now = Timeline.now;
    var flashEnds = 0;
    for (final s in shown) {
      final id = s.info.id, ltp = s.ltp!;
      final before = _previous[id];
      if (before != null && before != ltp) {
        _moved[id] = ltp - before;
        _movedAt[id] = now;
      } else if (_movedAt[id] case final at?
          when now - at >= _Watchlist.flashMicros) {
        _moved.remove(id);
        _movedAt.remove(id);
      }
      _previous[id] = ltp;
      if (_movedAt[id] case final at?) {
        final end = at + _Watchlist.flashMicros;
        if (flashEnds == 0 || end < flashEnds) flashEnds = end;
      }
    }
    if (!_sameStates(shown, _shown)) {
      // Rows that left the list keep no flash or last price.
      final ids = {for (final s in shown) s.info.id};
      _previous.removeWhere((id, _) => !ids.contains(id));
      _moved.removeWhere((id, _) => !ids.contains(id));
      _movedAt.removeWhere((id, _) => !ids.contains(id));
    }
    _shown = shown;
    _listen(watched);
    if (flashEnds != 0 && _flashEnd == null) {
      _flashEnd = Timer(Duration(microseconds: flashEnds - now), () {
        _flashEnd = null;
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_visible) _refresh();
    final head = Bench.label(11.5, color: Bench.faint);
    final live = _shown;
    if (live.isEmpty) {
      return Text(
        'Waiting for ticks',
        style: Bench.label(13, color: Bench.faint),
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Text('Symbol', style: head)),
            SizedBox(
              width: 96,
              child: Text('LTP', style: head, textAlign: TextAlign.right),
            ),
            SizedBox(
              width: 80,
              child: Text('Change', style: head, textAlign: TextAlign.right),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          height: live.length * _WatchlistPainter.rowHeight,
          child: CustomPaint(
            painter: _WatchlistPainter(
              live,
              _moved,
              MediaQuery.devicePixelRatioOf(context),
            ),
          ),
        ),
      ],
    );
  }
}

/// The chart instrument's last trade at each refresh, newest first.
class _Trades extends StatelessWidget {
  const _Trades({required this.trades});

  final List<_Trade> trades;

  static Color _tickColor(bool? up) => switch (up) {
    true => Bench.up,
    false => Bench.down,
    null => Bench.text,
  };

  static String _tickWord(bool? up) => switch (up) {
    true => 'Up',
    false => 'Down',
    null => '–',
  };

  @override
  Widget build(BuildContext context) {
    if (trades.isEmpty) {
      return Text(
        'Waiting for ticks',
        style: Bench.label(13, color: Bench.faint),
      );
    }
    final head = Bench.label(11.5, color: Bench.faint);
    Widget cell(String text, TextStyle style, double width) => SizedBox(
      width: width,
      child: Text(text, style: style, textAlign: TextAlign.right),
    );
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Text('Time', style: head)),
            cell('Price', head, 96),
            cell('Volume', head, 64),
            cell('Tick', head, 48),
          ],
        ),
        SizedBox(
          width: double.infinity,
          height: trades.length * _TradesPainter.rowHeight,
          child: CustomPaint(
            painter: _TradesPainter(
              trades,
              MediaQuery.devicePixelRatioOf(context),
            ),
          ),
        ),
      ],
    );
  }
}
