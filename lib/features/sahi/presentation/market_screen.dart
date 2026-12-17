import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/runtime_probe.dart';
import '../data/sahi_live_feed.dart';
import '../domain/sahi_store.dart';
import '../domain/sahi_universe.dart';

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
/// refreshed five times a second while on screen.
class MarketScreen extends StatefulWidget {
  const MarketScreen({super.key, required this.feed, required this.probe});

  final SahiLiveFeed feed;
  final RuntimeProbe probe;

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends State<MarketScreen> {
  static const Duration _refresh = Duration(milliseconds: 200);
  static const int _watchRows = 10;
  static const int _tradeRows = 8;

  late final SahiStore _store = widget.feed.controller.store;
  late final List<SahiInstrumentInfo> _indices = _store.universe.indices;
  late final List<SahiInstrumentInfo> _stocks = _store.universe.stocks;

  Timer? _timer;
  int _frame = 0;

  /// Candle length in seconds.
  int _interval = 1;

  /// Candle under the finger, counted back from the newest (0).
  int? _cursor;

  final List<_Trade> _trades = [];
  int? _lastTradeTime;
  int? _lastVolume;

  /// Watchlist LTPs at the previous refresh, for flashing changed cells.
  final Map<int, int> _previous = {};
  final Map<int, int> _moved = {};

  SahiInstrumentState get _chart => _store.byId[_store.chartInstrumentId]!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Refresh only while on screen.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && _timer == null) {
      _timer = Timer.periodic(_refresh, (_) => _tick());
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

  void _tick() {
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

    _moved.clear();
    for (final info in _stocks) {
      final ltp = _store.byId[info.id]!.ltp;
      if (ltp == null) continue;
      final before = _previous[info.id];
      if (before != null && before != ltp) _moved[info.id] = ltp - before;
      _previous[info.id] = ltp;
    }
    setState(() => _frame++);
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
    final s = _chart;
    final candles = _candles(s.candles);
    final change = s.changePaise;
    final index = candles.isEmpty
        ? -1
        : candles.length - 1 - (_cursor ?? 0).clamp(0, candles.length - 1);
    final run = widget.probe.latest;
    String ms(int micros) => (micros / 1000).toStringAsFixed(1);

    return ListView(
      padding: const EdgeInsets.only(top: 10, bottom: 24),
      children: [
        _Tape(store: _store, indices: _indices),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(s.info.symbol, style: Bench.heading(17)),
            const SizedBox(width: 6),
            Text('NFO', style: Bench.label(12, color: Bench.faint)),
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
        const SizedBox(height: 14),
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
                    frame: _frame,
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Text(
          'Drag across the chart to read a candle.',
          style: Bench.label(12, color: Bench.faint),
        ),
        const SizedBox(height: 24),
        _Book(state: s),
        const SizedBox(height: 24),
        const SectionHeader('Contract'),
        _Stats(state: s, candles: s.candles.length),
        const SizedBox(height: 24),
        SectionHeader(
          'Watchlist',
          trailing: Text(
            'flash: changed since last refresh',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        _Watchlist(
          store: _store,
          stocks: _stocks,
          moved: _moved,
          rows: _watchRows,
        ),
        const SizedBox(height: 24),
        SectionHeader(
          'Last trades',
          trailing: Text(
            'one per 200 ms refresh, volume since the last',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        _Trades(trades: _trades),
      ],
    );
  }
}

/// Indices in one strip, like a ticker tape.
class _Tape extends StatelessWidget {
  const _Tape({required this.store, required this.indices});

  final SahiStore store;
  final List<SahiInstrumentInfo> indices;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 32,
        color: Bench.surface,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (final info in indices) ...[
              _quote(store.byId[info.id]!),
              const SizedBox(width: 18),
            ],
          ],
        ),
      ),
    );
  }

  Widget _quote(SahiInstrumentState s) => Center(
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '${s.info.symbol} ',
            style: Bench.label(12, color: Bench.dim, weight: 600),
          ),
          TextSpan(
            text: s.ltp == null ? '–' : formatRupees(s.ltp!),
            style: Bench.label(12, color: Bench.text),
          ),
          TextSpan(
            text: ' ${_percent(s.changePercent)}',
            style: Bench.label(12, color: _tone(s.changePaise)),
          ),
        ],
      ),
    ),
  );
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
        for (var i = 0; i < rows; i++)
          SizedBox(
            height: 26,
            child: Row(
              children: [
                Expanded(
                  child: i < bids.count
                      ? _Side(
                          price: bids.prices[i],
                          qty: bids.quantities[i],
                          orders: bids.orders[i],
                          share: bids.quantities[i] / maxQty,
                          color: Bench.up,
                          bid: true,
                        )
                      : const SizedBox(),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: i < asks.count
                      ? _Side(
                          price: asks.prices[i],
                          qty: asks.quantities[i],
                          orders: asks.orders[i],
                          share: asks.quantities[i] / maxQty,
                          color: Bench.down,
                          bid: false,
                        )
                      : const SizedBox(),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One side of a book row; bids read outward from the middle like asks.
class _Side extends StatelessWidget {
  const _Side({
    required this.price,
    required this.qty,
    required this.orders,
    required this.share,
    required this.color,
    required this.bid,
  });

  final int price;
  final int qty;
  final int orders;
  final double share;
  final Color color;
  final bool bid;

  @override
  Widget build(BuildContext context) {
    final small = Bench.label(13, color: Bench.faint);
    final cells = <Widget>[
      SizedBox(
        width: 30,
        child: Text(
          '$orders',
          style: small,
          textAlign: bid ? TextAlign.left : TextAlign.right,
        ),
      ),
      Expanded(
        child: Text(
          Fmt.count(qty),
          style: small.copyWith(color: Bench.text),
          textAlign: bid ? TextAlign.left : TextAlign.right,
        ),
      ),
      Text(formatRupees(price), style: Bench.label(13, color: color)),
    ];
    return Stack(
      fit: StackFit.expand,
      children: [
        FractionallySizedBox(
          alignment: bid ? Alignment.centerRight : Alignment.centerLeft,
          widthFactor: share.clamp(0, 1),
          child: ColoredBox(color: color.withValues(alpha: .13)),
        ),
        Padding(
          padding: EdgeInsets.only(left: bid ? 0 : 4, right: bid ? 4 : 0),
          child: Row(children: bid ? cells : cells.reversed.toList()),
        ),
      ],
    );
  }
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
class _Watchlist extends StatelessWidget {
  const _Watchlist({
    required this.store,
    required this.stocks,
    required this.moved,
    required this.rows,
  });

  final SahiStore store;
  final List<SahiInstrumentInfo> stocks;
  final Map<int, int> moved;
  final int rows;

  @override
  Widget build(BuildContext context) {
    final live = [
      for (final info in stocks)
        if (store.byId[info.id]!.ltp != null) store.byId[info.id]!,
    ].take(rows).toList();
    final head = Bench.label(11.5, color: Bench.faint);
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
        for (final s in live)
          Container(
            height: 32,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Bench.rule)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.info.symbol,
                    style: Bench.label(13, color: Bench.text, weight: 600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  width: 96,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  color: switch (moved[s.info.id]) {
                    null => null,
                    final d => _tone(d).withValues(alpha: .14),
                  },
                  child: Text(
                    formatRupees(s.ltp!),
                    style: Bench.label(13, color: Bench.text),
                  ),
                ),
                SizedBox(
                  width: 80,
                  child: Text(
                    _percent(s.changePercent),
                    style: Bench.label(
                      13,
                      color: _tone(s.changePaise),
                      weight: 600,
                    ),
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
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
        for (final t in trades)
          Container(
            height: 28,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Bench.rule)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _clock(t.timeMillis * 1000),
                    style: Bench.label(13),
                  ),
                ),
                cell(
                  formatRupees(t.price),
                  Bench.label(13, color: _tickColor(t.up)),
                  96,
                ),
                cell(
                  t.volume == null ? '–' : Fmt.count(t.volume!),
                  Bench.label(13, color: Bench.text),
                  64,
                ),
                cell(
                  switch (t.up) {
                    true => 'Up',
                    false => 'Down',
                    null => '–',
                  },
                  Bench.label(13, color: _tickColor(t.up)),
                  48,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
