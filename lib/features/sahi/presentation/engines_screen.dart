import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/runtime_probe.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_live_feed.dart';

/// Both engines quoted like instruments: worker time per tick, its last
/// minute, the app's runtime, and how busy the worker isolate is.
class EnginesScreen extends StatelessWidget {
  const EnginesScreen({
    super.key,
    required this.feed,
    required this.probe,
    required this.racing,
  });

  final SahiLiveFeed feed;
  final RuntimeProbe probe;
  final bool racing;

  /// Windows shown in sparklines and the activity strip: 24 s.
  static const int _recent = 60;

  @override
  Widget build(BuildContext context) {
    // Feed samples (400 ms) and app samples (1 s) each rebuild only the
    // readings drawn from them; titles and layout stay put.
    Widget onFeed(WidgetBuilder builder) => ListenableBuilder(
      listenable: feed,
      builder: (context, _) => builder(context),
    );
    SahiLiveSample? sample() => racing ? null : feed.latest;
    String dash(String Function(SahiLiveSample s) f) {
      final s = sample();
      return s == null ? '–' : f(s);
    }

    List<SahiLiveSample> recent() {
      final history = feed.history;
      return history.sublist(math.max(0, history.length - _recent));
    }

    List<RuntimeSample> probeRecent() =>
        probe.history.sublist(math.max(0, probe.history.length - _recent));

    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 24),
      children: [
        Row(
          children: [
            Text('Engines', style: Bench.heading(20)),
            const Spacer(),
            SizedBox(
              width: 132,
              child: onFeed(
                (context) => Segmented<SahiEngineKind>(
                  values: SahiEngineKind.values,
                  selected: feed.engine,
                  enabled: !racing,
                  colorOf: Bench.of,
                  label: (e) => e == SahiEngineKind.dart ? 'Dart' : 'Rust',
                  onSelect: feed.select,
                ),
              ),
            ),
          ],
        ),
        if (racing) ...[
          const SizedBox(height: 8),
          Text(
            'The live feed is paused while the benchmark runs.',
            style: Bench.label(13),
          ),
        ],
        const SizedBox(height: 18),
        const SectionHeader('Worker time per tick'),
        onFeed((context) => _Quotes(feed: feed, racing: racing)),
        const SizedBox(height: 22),
        SectionHeader(
          'Last minute',
          trailing: Text(
            'one point per 400 ms',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        SizedBox(
          height: 170,
          child: onFeed(
            (context) => CustomPaint(
              painter: _LatencyPainter(feed.history),
              size: Size.infinite,
            ),
          ),
        ),
        const SizedBox(height: 22),
        SectionHeader(
          'Runtime',
          trailing: Text(
            'feed: 400 ms · app: 1 s',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        _TileGrid(
          tiles: [
            _Tile('Throughput', 'ticks/s', feed, () {
              return (
                dash((s) => Fmt.count(s.ticksPerSecond)),
                [for (final r in recent()) r.ticksPerSecond],
              );
            }),
            _Tile('Bandwidth', '/s', feed, () {
              return (
                dash((s) => Fmt.bytes(s.bytesPerSecond)),
                [for (final r in recent()) r.bytesPerSecond],
              );
            }),
            _Tile('Decode, median', 'µs', feed, () {
              return (
                dash((s) => '${s.decodeP50}'),
                [for (final r in recent()) r.decodeP50.toDouble()],
              );
            }),
            _Tile('Delta age at UI, median', 'ms', feed, () {
              return (
                dash((s) => (s.ageP50Micros / 1000).toStringAsFixed(1)),
                [for (final r in recent()) r.ageP50Micros.toDouble()],
              );
            }),
            _Tile('Process CPU', '% of a core', probe, () {
              return (
                probe.latest?.cpuPercent?.toStringAsFixed(1) ?? '–',
                [for (final r in probeRecent()) r.cpuPercent ?? 0],
              );
            }),
            _Tile('Memory', 'MB resident', probe, () {
              final run = probe.latest;
              return (
                run == null ? '–' : (run.rssBytes / 1e6).toStringAsFixed(0),
                [for (final r in probeRecent()) r.rssBytes.toDouble()],
              );
            }),
          ],
        ),
        const SizedBox(height: 22),
        SectionHeader(
          'Worker activity',
          trailing: Text(
            'busy share, last 24 s',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        SizedBox(
          height: 22,
          child: onFeed(
            (context) => CustomPaint(
              painter: _ActivityPainter(recent(), _recent),
              size: Size.infinite,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text('−24 s', style: Bench.label(11.5, color: Bench.faint)),
            const Spacer(),
            Text('now', style: Bench.label(11.5, color: Bench.faint)),
          ],
        ),
        const SizedBox(height: 8),
        onFeed(
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ReadingRow(
                'Worker isolate busy',
                dash((s) => s.busyPercent.toStringAsFixed(2)),
                unit: '%',
              ),
              ReadingRow(
                'Decode errors',
                '${feed.decodeErrors}',
                color: feed.decodeErrors == 0 ? Bench.text : Bench.down,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One quote box per engine, plus the ratio of their last readings.
class _Quotes extends StatelessWidget {
  const _Quotes({required this.feed, required this.racing});

  final SahiLiveFeed feed;
  final bool racing;

  @override
  Widget build(BuildContext context) {
    final last = <SahiEngineKind, SahiLiveSample>{};
    final previous = <SahiEngineKind, SahiLiveSample>{};
    for (final s in feed.history) {
      final before = last[s.engine];
      if (before != null) previous[s.engine] = before;
      last[s.engine] = s;
    }
    final dart = last[SahiEngineKind.dart]?.microsPerTick;
    final rust = last[SahiEngineKind.rust]?.microsPerTick;

    Widget box(SahiEngineKind e) {
      final reading = last[e];
      final live = !racing && e == feed.engine && feed.latest != null;
      final before = previous[e];
      final color = Bench.of(e);
      final (String note, Color noteColor) = live
          ? ('live', Bench.up)
          : reading != null
          ? ('last reading', Bench.faint)
          : ('not run yet', Bench.faint);
      final Widget footer;
      if (live && before != null) {
        final d = reading!.microsPerTick - before.microsPerTick;
        footer = Text(
          '${d > 0 ? '▲' : '▼'} ${Fmt.micros(d.abs())} vs last window',
          style: Bench.label(12, color: d > 0 ? Bench.down : Bench.up),
        );
      } else {
        footer = Text(
          e == SahiEngineKind.dart ? 'package:protobuf' : 'prost over FFI',
          style: Bench.label(12, color: Bench.faint),
        );
      }
      return Container(
        color: Bench.surface,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  e == SahiEngineKind.dart ? 'Dart' : 'Rust',
                  style: Bench.label(13, color: Bench.text, weight: 600),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    note,
                    style: Bench.label(12, color: noteColor),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text.rich(
              TextSpan(
                text: Fmt.micros(reading?.microsPerTick),
                style: Bench.heading(28, color: live ? Bench.text : Bench.dim),
                children: [
                  TextSpan(
                    text: ' µs',
                    style: Bench.label(13, color: Bench.dim),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            footer,
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            color: Bench.rule,
            child: Row(
              children: [
                Expanded(child: box(SahiEngineKind.dart)),
                const SizedBox(width: 1),
                Expanded(child: box(SahiEngineKind.rust)),
              ],
            ),
          ),
        ),
        if (dart != null && rust != null && dart > 0 && rust > 0) ...[
          const SizedBox(height: 10),
          Text(
            rust <= dart
                ? 'Rust needs ${(dart / rust).toStringAsFixed(2)}× less '
                      'worker time per tick than Dart, comparing last readings.'
                : 'Dart needs ${(rust / dart).toStringAsFixed(2)}× less '
                      'worker time per tick than Rust, comparing last readings.',
            style: Bench.label(13),
          ),
        ],
      ],
    );
  }
}

/// A runtime tile: a fixed label, and a reading plus sparkline that are
/// read again only when [source] notifies.
class _Tile {
  const _Tile(this.label, this.unit, this.source, this.read);

  final String label;
  final String unit;
  final Listenable source;
  final (String value, List<double> spark) Function() read;
}

/// Tiles two across, split by hairlines, in one rounded block.
class _TileGrid extends StatelessWidget {
  const _TileGrid({required this.tiles});

  final List<_Tile> tiles;

  Widget _tile(_Tile t) => Container(
    color: Bench.surface,
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t.label,
          style: Bench.label(12),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 3),
        ListenableBuilder(
          listenable: t.source,
          builder: (context, _) {
            final (value, spark) = t.read();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    text: value,
                    style: Bench.heading(17, weight: 600),
                    children: [
                      TextSpan(
                        text: ' ${t.unit}',
                        style: Bench.label(12, color: Bench.faint),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 24,
                  child: CustomPaint(
                    painter: _SparkPainter(spark),
                    size: Size.infinite,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        color: Bench.rule,
        child: Column(
          children: [
            for (var i = 0; i < tiles.length; i += 2) ...[
              if (i > 0) const SizedBox(height: 1),
              Row(
                children: [
                  Expanded(child: _tile(tiles[i])),
                  const SizedBox(width: 1),
                  Expanded(
                    child: i + 1 < tiles.length
                        ? _tile(tiles[i + 1])
                        : const SizedBox(),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// µs per tick over the last minute, newest on the right: a filled line per
/// engine and a tag with the latest reading on the right axis.
class _LatencyPainter extends CustomPainter {
  _LatencyPainter(this.samples);

  final List<SahiLiveSample> samples;

  static const double _axis = 44;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(0, 6, size.width - _axis, size.height - 24);
    var top = 1.0;
    for (final s in samples) {
      top = math.max(top, s.microsPerTick);
    }
    final ticks = niceTicks(0, top * 1.15, count: 3);
    final yMax = math.max(top * 1.15, ticks.last);
    double y(double v) => plot.bottom - v / yMax * plot.height;

    final grid = Paint()..color = Bench.rule;
    final axis = Bench.label(11, color: Bench.faint);
    for (final t in ticks) {
      final ty = y(t).roundToDouble() + .5;
      canvas.drawLine(Offset(plot.left, ty), Offset(plot.right, ty), grid);
      paintText(
        canvas,
        '${Fmt.micros(t)} µs',
        Offset(size.width, ty),
        axis,
        align: Alignment.centerRight,
      );
    }
    paintText(
      canvas,
      '−60 s',
      Offset(plot.left, size.height),
      axis,
      align: Alignment.bottomLeft,
    );
    paintText(
      canvas,
      'now',
      Offset(plot.right, size.height),
      axis,
      align: Alignment.bottomRight,
    );

    final n = samples.length;
    if (n == 0) {
      paintText(
        canvas,
        'Waiting for the first window',
        plot.center,
        Bench.label(13, color: Bench.faint),
        align: Alignment.center,
      );
      return;
    }
    final dx = plot.width / (SahiLiveFeed.historyLength - 1);
    Offset at(int i) =>
        Offset(plot.right - (n - 1 - i) * dx, y(samples[i].microsPerTick));

    canvas.save();
    canvas.clipRect(plot.inflate(2));
    var start = 0;
    for (var i = 1; i <= n; i++) {
      if (i < n && samples[i].engine == samples[start].engine) continue;
      final color = Bench.of(samples[start].engine);
      final line = Path()..moveTo(at(start).dx, at(start).dy);
      for (var k = start + 1; k < i; k++) {
        line.lineTo(at(k).dx, at(k).dy);
      }
      final area = Path.from(line)
        ..lineTo(at(i - 1).dx, plot.bottom)
        ..lineTo(at(start).dx, plot.bottom)
        ..close();
      canvas.drawPath(area, Paint()..color = color.withValues(alpha: .14));
      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round,
      );
      start = i;
    }
    canvas.restore();

    final last = samples.last;
    final tagY = y(last.microsPerTick).clamp(plot.top + 9, plot.bottom - 9);
    final tag = RRect.fromRectAndRadius(
      Rect.fromLTWH(plot.right + 4, tagY - 9, _axis - 4, 18),
      const Radius.circular(3),
    );
    canvas.drawRRect(tag, Paint()..color = Bench.of(last.engine));
    paintText(
      canvas,
      Fmt.micros(last.microsPerTick),
      tag.center,
      Bench.label(11.5, color: Bench.text, weight: 700),
      align: Alignment.center,
    );
  }

  @override
  bool shouldRepaint(_LatencyPainter old) => true;
}

/// A bare trend line scaled to its own range.
class _SparkPainter extends CustomPainter {
  _SparkPainter(this.values);

  final List<double> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    var lo = values.reduce(math.min);
    var hi = values.reduce(math.max);
    if (hi - lo < 1e-9) {
      lo -= 1;
      hi += 1;
    }
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final p = Offset(
        i / (values.length - 1) * size.width,
        size.height - 2 - (values[i] - lo) / (hi - lo) * (size.height - 4),
      );
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Bench.dim
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => true;
}

/// One cell per window, coloured by engine, brighter when busier.
class _ActivityPainter extends CustomPainter {
  _ActivityPainter(this.samples, this.cells);

  final List<SahiLiveSample> samples;
  final int cells;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / cells;
    final empty = Paint()..color = Bench.surface;
    for (var i = 0; i < cells; i++) {
      canvas.drawRect(Rect.fromLTWH(i * w, 0, w - 1, size.height), empty);
    }
    if (samples.isEmpty) return;
    final peak = samples.map((s) => s.busyPercent).reduce(math.max);
    final offset = cells - samples.length;
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      final share = peak <= 0 ? 0.0 : s.busyPercent / peak;
      canvas.drawRect(
        Rect.fromLTWH((offset + i) * w, 0, w - 1, size.height),
        Paint()
          ..color = Bench.of(s.engine).withValues(alpha: .15 + .85 * share),
      );
    }
  }

  @override
  bool shouldRepaint(_ActivityPainter old) => true;
}
