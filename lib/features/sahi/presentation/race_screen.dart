import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../app/bench_theme.dart';
import '../../../app/bench_widgets.dart';
import '../data/sahi_engine.dart';
import '../data/sahi_market_controller.dart' show SahiLoad;
import '../data/sahi_race.dart';

/// The experiment: choose a protocol, run both engines on the same feed in
/// alternating order, then check every number behind the verdict.
class RaceScreen extends StatefulWidget {
  const RaceScreen({
    super.key,
    required this.race,
    required this.onStart,
    required this.onStop,
  });

  final SahiRace race;
  final void Function(int seconds, int rounds, SahiLoad load) onStart;
  final VoidCallback onStop;

  @override
  State<RaceScreen> createState() => _RaceScreenState();
}

class _RaceScreenState extends State<RaceScreen> {
  static const List<int> _durations = [10, 30, 60];
  // Even counts, so each engine goes first equally often.
  static const List<int> _roundChoices = [2, 4, 6];

  int _seconds = 10;
  int _rounds = 4;
  SahiLoad _load = SahiLoad.heavy;

  // Decode-time histogram, rebuilt only when a run finishes.
  int _histogramRuns = -1;
  _Histogram? _histogram;

  _Histogram? _histogramFor(SahiRace race) {
    if (_histogramRuns != race.runs.length) {
      _histogramRuns = race.runs.length;
      _histogram = race.runs.isEmpty ? null : _Histogram.of(race);
    }
    return _histogram;
  }

  @override
  Widget build(BuildContext context) {
    final race = widget.race;
    // The race notifies on every trace step. Only the phase, the timeline,
    // the trace and the error follow it; the controls change when a race
    // starts or ends, and the results when a run finishes.
    Widget onRace(WidgetBuilder builder) => ListenableBuilder(
      listenable: race,
      builder: (context, _) => builder(context),
    );
    Widget onRuns(WidgetBuilder builder) => ListenableSelector(
      listenable: race,
      select: () => (race.runs.length, race.runs.lastOrNull),
      builder: builder,
    );

    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: Text('Benchmark', style: Bench.heading(22))),
            onRace(
              (context) => Text(
                _phaseText(race),
                style: Bench.label(12.5, color: _phaseColor(race), weight: 600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Both engines read the same Protobuf feed, one after the '
          'other. Each round swaps who goes first.',
          style: Bench.heading(13, color: Bench.dim, weight: 400, height: 1.4),
        ),
        const SizedBox(height: 18),
        ListenableSelector(
          listenable: race,
          select: () => (race.running, race.seconds, race.schedule.length),
          builder: (context) {
            final running = race.running;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Field(
                  'Load',
                  Segmented<SahiLoad>(
                    values: SahiLoad.values,
                    selected: _load,
                    enabled: !running,
                    label: (l) => l == SahiLoad.heavy ? 'Heavy' : 'Normal',
                    onSelect: (l) => setState(() => _load = l),
                  ),
                ),
                _Field(
                  'Run length',
                  Segmented<int>(
                    values: _durations,
                    selected: running ? race.seconds : _seconds,
                    enabled: !running,
                    label: (s) => '${s}s',
                    onSelect: (s) => setState(() => _seconds = s),
                  ),
                ),
                _Field(
                  'Rounds',
                  Segmented<int>(
                    values: _roundChoices,
                    selected: running ? race.schedule.length ~/ 2 : _rounds,
                    enabled: !running,
                    label: (r) => '$r',
                    onSelect: (r) => setState(() => _rounds = r),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        onRace(
          (context) => _Timeline(
            race: race,
            plannedSeconds: _seconds,
            plannedRounds: _rounds,
          ),
        ),
        const SizedBox(height: 16),
        ListenableSelector(
          listenable: race,
          select: () => (race.running, race.runs.isEmpty, race.error),
          builder: (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              race.running
                  ? BenchButton(
                      label: 'Stop benchmark',
                      color: Bench.down,
                      onTap: widget.onStop,
                    )
                  : BenchButton(
                      label: race.runs.isEmpty ? 'Run benchmark' : 'Run again',
                      primary: true,
                      onTap: () => widget.onStart(_seconds, _rounds, _load),
                    ),
              if (race.error != null) ...[
                const SizedBox(height: 10),
                Text(race.error!, style: Bench.mono(10.5, color: Bench.down)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 32),
        SectionHeader(
          'Trace',
          trailing: Text(
            'Worker µs per tick, 250 ms windows',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 170,
          child: onRace(
            (context) => CustomPaint(
              size: Size.infinite,
              painter: _TracePainter(
                race,
                race.running || race.runs.isNotEmpty ? race.seconds : _seconds,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        const _Legend(note: 'Earlier runs faded'),
        const SizedBox(height: 32),
        onRuns((context) => _Results(race: race)),
        const SizedBox(height: 32),
        SectionHeader(
          'Decode distribution',
          trailing: Text(
            'Share of ticks, all runs',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 150,
          child: onRuns(
            (context) => CustomPaint(
              size: Size.infinite,
              painter: _HistogramPainter(_histogramFor(race)),
            ),
          ),
        ),
        const SizedBox(height: 6),
        const _Legend(note: '1 bar = 1 µs'),
        const SizedBox(height: 32),
        onRuns((context) => _RunLog(race: race)),
        const SizedBox(height: 32),
        onRuns((context) => _Checks(race: race)),
      ],
    );
  }

  String _phaseText(SahiRace race) => switch (race.phase) {
    SahiRacePhase.idle => race.runs.isEmpty ? 'Ready' : 'Stopped',
    SahiRacePhase.warming || SahiRacePhase.measuring => 'Running',
    SahiRacePhase.done => 'Done',
    SahiRacePhase.failed => 'Failed',
    SahiRacePhase.interrupted => 'Interrupted',
  };

  Color _phaseColor(SahiRace race) => switch (race.phase) {
    SahiRacePhase.warming || SahiRacePhase.measuring => Bench.rust,
    SahiRacePhase.done => Bench.up,
    SahiRacePhase.failed || SahiRacePhase.interrupted => Bench.down,
    _ => Bench.dim,
  };
}

/// A labelled control row.
class _Field extends StatelessWidget {
  const _Field(this.label, this.control);

  final String label;
  final Widget control;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Expanded(child: Text(label, style: Bench.label(13.5))),
        SizedBox(width: 196, child: control),
      ],
    ),
  );
}

/// Every planned run as a segment; fills as runs complete, with a status
/// line and a countdown above and the clock below.
class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.race,
    required this.plannedSeconds,
    required this.plannedRounds,
  });

  final SahiRace race;
  final int plannedSeconds;
  final int plannedRounds;

  @override
  Widget build(BuildContext context) {
    final running = race.running;
    final ran =
        !running &&
        race.runs.isNotEmpty &&
        race.seconds == plannedSeconds &&
        race.schedule.length == plannedRounds * 2;
    final schedule = running || ran
        ? race.schedule
        : [
            for (var r = 1; r <= plannedRounds; r++)
              ...(r.isOdd
                  ? SahiEngineKind.values
                  : SahiEngineKind.values.reversed),
          ];
    final seconds = running ? race.seconds : plannedSeconds;
    const setup = SahiRace.setupEstimate;
    final perRun = Duration(seconds: seconds) + setup;
    final measuring = race.phase == SahiRacePhase.measuring;
    final current = race.current;

    final String status;
    final String countdown;
    final Duration remaining;
    if (running && current != null) {
      status =
          'Run ${race.slot + 1} of ${schedule.length} · '
          '${current.label} · '
          '${measuring ? 'measuring' : 'connecting'}';
      countdown = measuring ? '${race.runRemaining.inSeconds + 1}s left' : '';
      remaining =
          race.runRemaining +
          (measuring ? Duration.zero : setup) +
          perRun * (schedule.length - race.slot - 1);
    } else {
      status =
          '${schedule.length} runs · ${schedule.length ~/ 2} '
          'round${schedule.length == 2 ? '' : 's'} × 2 engines';
      countdown = '';
      remaining = perRun * schedule.length;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                status,
                style: Bench.label(
                  12.5,
                  color: running ? Bench.text : Bench.dim,
                  weight: running ? 600 : 500,
                ),
              ),
            ),
            Text(
              countdown,
              style: Bench.mono(
                11,
                color: Bench.of(current ?? SahiEngineKind.dart),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            for (var i = 0; i < schedule.length; i++) ...[
              if (i > 0) SizedBox(width: i.isEven ? 10 : 3),
              Expanded(child: _segment(i, schedule[i], running, ran)),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                running
                    ? 'Elapsed ${Fmt.clock(race.elapsed)}'
                    : 'Each run ${seconds}s + ~1.5s connect',
                style: Bench.mono(10, color: Bench.dim),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(
              running
                  ? '~${Fmt.clock(remaining)} left'
                  : '~${Fmt.clock(remaining)} total',
              style: Bench.mono(10, color: Bench.dim),
            ),
          ],
        ),
      ],
    );
  }

  Widget _segment(int i, SahiEngineKind engine, bool running, bool ran) {
    final color = Bench.of(engine);
    final current = running && i == race.slot;
    final done = running ? i < race.slot : ran && i < race.runs.length;
    final fill = done
        ? 1.0
        : current && race.phase == SahiRacePhase.measuring
        ? race.progress
        : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          height: 8,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Bench.raised,
            borderRadius: BorderRadius.circular(4),
            border: current ? Border.all(color: color) : null,
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: fill,
            child: ColoredBox(color: color),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          engine == SahiEngineKind.dart ? 'D' : 'R',
          style: Bench.mono(9, color: done || current ? color : Bench.faint),
        ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.note});

  final String note;

  @override
  Widget build(BuildContext context) {
    Widget key(Color c, String t) => Row(
      children: [
        Container(width: 12, height: 2, color: c),
        const SizedBox(width: 6),
        Text(t, style: Bench.label(12)),
      ],
    );
    return Row(
      children: [
        key(Bench.dart, 'Dart'),
        const SizedBox(width: 16),
        key(Bench.rust, 'Rust'),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            note,
            style: Bench.label(12, color: Bench.faint),
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Worker µs per tick over each run's measured window; all runs share the
/// time axis so rounds overlay.
class _TracePainter extends CustomPainter {
  _TracePainter(this.race, this.seconds);

  final SahiRace race;
  final int seconds;

  static const double _axis = 40;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(0, 0, size.width - _axis, size.height - 16);
    paintGrid(canvas, plot, columns: 6, rows: 4);

    final traces = <(SahiEngineKind, List<double>, bool)>[
      for (final run in race.runs)
        (run.engine, run.trace, identical(run, race.latest(run.engine))),
      if (race.running && race.current != null)
        (race.current!, race.liveTrace, true),
    ];
    final label = Bench.mono(8.5, color: Bench.faint);
    paintText(canvas, '0s', Offset(plot.left, plot.bottom + 4), label);
    paintText(
      canvas,
      '${seconds}s',
      Offset(plot.right, plot.bottom + 4),
      label,
      align: Alignment.topRight,
    );
    if (traces.every((t) => t.$2.isEmpty)) {
      paintText(
        canvas,
        'No runs yet',
        plot.center,
        Bench.label(12.5, color: Bench.faint),
        align: Alignment.center,
      );
      return;
    }

    var top = .5;
    for (final t in traces) {
      for (final v in t.$2) {
        top = math.max(top, v);
      }
    }
    final ticks = niceTicks(0, top * 1.1, count: 4);
    final yMax = math.max(top * 1.1, ticks.last);
    double y(double v) => plot.bottom - v / yMax * plot.height;
    for (final t in ticks) {
      paintText(
        canvas,
        Fmt.micros(t),
        Offset(plot.right + 6, y(t)),
        label,
        align: Alignment.centerLeft,
      );
    }

    final steps = seconds * 1000 / SahiRace.traceStep.inMilliseconds;
    final dx = plot.width / steps;
    canvas.save();
    canvas.clipRect(plot.inflate(2));
    for (final (engine, values, latest) in traces) {
      if (values.isEmpty) continue;
      final path = Path();
      for (var i = 0; i < values.length; i++) {
        final p = Offset(plot.left + (i + 1) * dx, y(values[i]));
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Bench.of(engine).withValues(alpha: latest ? 1 : .3)
          ..style = PaintingStyle.stroke
          ..strokeWidth = latest ? 1.5 : 1,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TracePainter old) => true;
}

/// A summary row: name with unit, value per run, its format, and whether
/// lower is better (null when neither direction is better).
typedef _Measure = (
  String name,
  double Function(SahiRaceRun run) value,
  String Function(double v) format,
  bool? lowerIsBetter,
);

/// Median of every measure per engine, with Rust's change against Dart.
class _Results extends StatelessWidget {
  const _Results({required this.race});

  final SahiRace race;

  static String _int(double v) => v.round().toString();
  static String _one(double v) => v.toStringAsFixed(1);
  static String _two(double v) => v.toStringAsFixed(2);

  static double _decodeAvg(SahiRaceRun r) => r.decodeSamples.isEmpty
      ? 0
      : r.decodeSamples.reduce((a, b) => a + b) / r.decodeSamples.length;

  static final List<_Measure> _measures = [
    ('Worker / tick, µs', (r) => r.microsPerTick, Fmt.micros, true),
    ('Decode avg, µs', _decodeAvg, Fmt.micros, true),
    ('Decode p50, µs', (r) => r.decodePercentile(50).toDouble(), _int, true),
    ('Decode p95, µs', (r) => r.decodePercentile(95).toDouble(), _int, true),
    ('Decode p99, µs', (r) => r.decodePercentile(99).toDouble(), _int, true),
    (
      'Worker busy, %',
      (r) => r.workerBusyMicros / (r.seconds * 1e4),
      _two,
      true,
    ),
    ('Ticks/s', (r) => r.ticksPerSecond, Fmt.count, null),
    ('Bytes / tick', (r) => r.bytesPerTick, _one, null),
    ('Delta age p50, ms', (r) => r.stalenessPercentile(50) / 1000, _one, true),
    ('Delta age p95, ms', (r) => r.stalenessPercentile(95) / 1000, _one, true),
    (
      'UI apply, µs',
      (r) => r.deltas == 0 ? 0 : r.applyMicros / r.deltas,
      _one,
      true,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final rounds = race.runsOf(SahiEngineKind.rust).length;
    final head = Bench.label(12, color: Bench.faint);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          'Summary',
          trailing: Text(
            rounds == 0
                ? ''
                : 'Median of $rounds round${rounds == 1 ? '' : 's'}',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        _verdict(race.verdict),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(child: Text('Metric', style: head)),
            _cell(
              Text(
                'Dart',
                style: head.copyWith(color: Bench.dart),
                textAlign: TextAlign.right,
              ),
              64,
            ),
            _cell(
              Text(
                'Rust',
                style: head.copyWith(color: Bench.rust),
                textAlign: TextAlign.right,
              ),
              64,
            ),
            _cell(Text('Δ', style: head, textAlign: TextAlign.right), 54),
          ],
        ),
        const SizedBox(height: 4),
        for (final (name, value, format, lower) in _measures)
          _row(
            name,
            race.median(SahiEngineKind.dart, value),
            race.median(SahiEngineKind.rust, value),
            format,
            lower,
          ),
        const SizedBox(height: 8),
        Text(
          'Δ is Rust against Dart. Green is better, red is worse; '
          'grey is within 2 %.',
          style: Bench.label(12, color: Bench.faint),
        ),
      ],
    );
  }

  static Widget _cell(Widget child, double width) =>
      SizedBox(width: width, child: child);

  Widget _verdict(({SahiEngineKind winner, double factor})? v) {
    if (v == null) {
      return Text(
        'No result yet',
        style: Bench.heading(22, color: Bench.faint),
      );
    }
    if (v.factor < 1.05) {
      return Text('No clear winner: within 5 %', style: Bench.heading(22));
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          '${v.factor.toStringAsFixed(2)}×',
          style: Bench.heading(30, color: Bench.of(v.winner)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'less worker time per tick with ${v.winner.label}',
            style: Bench.label(13.5),
          ),
        ),
      ],
    );
  }

  Widget _row(
    String name,
    double? dart,
    double? rust,
    String Function(double) format,
    bool? lowerIsBetter,
  ) {
    final change = dart == null || rust == null || dart == 0
        ? null
        : (rust - dart) / dart;
    final String delta;
    final Color tone;
    if (change == null || !change.isFinite) {
      delta = '–';
      tone = Bench.faint;
    } else {
      final pct = (change * 100).round();
      delta = pct == 0 ? '0%' : '${pct < 0 ? '−' : '+'}${pct.abs()}%';
      tone = lowerIsBetter == null || change.abs() < .02
          ? Bench.faint
          : (change < 0) == lowerIsBetter
          ? Bench.up
          : Bench.down;
    }
    return Container(
      height: 34,
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Bench.grid)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name,
              style: Bench.label(13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _cell(
            Text(
              dart == null ? '–' : format(dart),
              style: Bench.mono(11, color: Bench.dart),
              textAlign: TextAlign.right,
            ),
            64,
          ),
          _cell(
            Text(
              rust == null ? '–' : format(rust),
              style: Bench.mono(11, color: Bench.rust),
              textAlign: TextAlign.right,
            ),
            64,
          ),
          _cell(
            Text(
              delta,
              style: Bench.mono(11, color: tone),
              textAlign: TextAlign.right,
            ),
            54,
          ),
        ],
      ),
    );
  }
}

/// Share of ticks per 1 µs decode bucket, per engine.
class _Histogram {
  _Histogram(this.dart, this.rust);

  /// Share per bucket; the last bucket holds everything at or above it.
  final List<double> dart;
  final List<double> rust;

  factory _Histogram.of(SahiRace race) {
    var p99 = 3;
    for (final run in race.runs) {
      p99 = math.max(p99, run.decodePercentile(99));
    }
    final buckets = math.min(p99, 30) + 1;
    List<double> shares(SahiEngineKind engine) {
      final counts = List<int>.filled(buckets, 0);
      var total = 0;
      for (final run in race.runsOf(engine)) {
        for (final v in run.decodeSamples) {
          counts[math.min(v, buckets - 1)]++;
        }
        total += run.decodeSamples.length;
      }
      return [for (final c in counts) total == 0 ? 0 : c / total];
    }

    return _Histogram(shares(SahiEngineKind.dart), shares(SahiEngineKind.rust));
  }
}

class _HistogramPainter extends CustomPainter {
  _HistogramPainter(this.histogram);

  final _Histogram? histogram;

  static const double _axis = 40;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(0, 0, size.width - _axis, size.height - 16);
    paintGrid(canvas, plot, columns: 6, rows: 4);
    final h = histogram;
    if (h == null) {
      paintText(
        canvas,
        'No runs yet',
        plot.center,
        Bench.label(12.5, color: Bench.faint),
        align: Alignment.center,
      );
      return;
    }
    final label = Bench.mono(8.5, color: Bench.faint);
    var top = .05;
    for (final v in [...h.dart, ...h.rust]) {
      top = math.max(top, v);
    }
    final ticks = niceTicks(0, top * 110, count: 3);
    final yMax = math.max(top * 1.1, ticks.last / 100);
    double y(double share) => plot.bottom - share / yMax * plot.height;
    for (final t in ticks) {
      paintText(
        canvas,
        '${t.round()}%',
        Offset(plot.right + 6, y(t / 100)),
        label,
        align: Alignment.centerLeft,
      );
    }

    final n = h.dart.length;
    final slot = plot.width / n;
    final bar = math.max(1.0, (slot - 2) / 2);
    final every = math.max(1, (n / 6).ceil());
    final paint = Paint();
    for (var i = 0; i < n; i++) {
      final x = plot.left + i * slot + 1;
      paint.color = Bench.dart;
      canvas.drawRect(
        Rect.fromLTRB(x, y(h.dart[i]), x + bar, plot.bottom),
        paint,
      );
      paint.color = Bench.rust;
      canvas.drawRect(
        Rect.fromLTRB(x + bar, y(h.rust[i]), x + 2 * bar, plot.bottom),
        paint,
      );
      if (i % every == 0 || i == n - 1) {
        paintText(
          canvas,
          i == n - 1 ? '≥$i' : '$i',
          Offset(x + bar, plot.bottom + 4),
          label,
          align: Alignment.topCenter,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HistogramPainter old) => old.histogram != histogram;
}

/// Every finished run, in the order it ran.
class _RunLog extends StatelessWidget {
  const _RunLog({required this.race});

  final SahiRace race;

  @override
  Widget build(BuildContext context) {
    final head = Bench.label(12, color: Bench.faint);
    Widget cells(Widget a, Widget b, Widget c, Widget d, Widget e, Widget f) =>
        Container(
          height: 32,
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Bench.grid)),
          ),
          child: Row(
            children: [
              SizedBox(width: 26, child: a),
              SizedBox(width: 46, child: b),
              SizedBox(width: 50, child: c),
              Expanded(child: d),
              SizedBox(width: 72, child: e),
              SizedBox(width: 40, child: f),
            ],
          ),
        );
    final num = Bench.mono(10.5, color: Bench.dim);
    return Column(
      children: [
        SectionHeader(
          'Runs',
          trailing: Text(
            '${race.runs.length} recorded',
            style: Bench.label(12, color: Bench.faint),
          ),
        ),
        cells(
          Text('#', style: head),
          Text('Round', style: head),
          Text('Engine', style: head),
          Text('µs / tick', style: head, textAlign: TextAlign.right),
          Text('Ticks/s', style: head, textAlign: TextAlign.right),
          Text('Err', style: head, textAlign: TextAlign.right),
        ),
        for (final (i, run) in race.runs.indexed)
          cells(
            Text('${i + 1}', style: num),
            Text('${run.round}', style: num),
            Text(
              run.engine.label,
              style: Bench.label(13, color: Bench.of(run.engine), weight: 600),
            ),
            Text(
              Fmt.micros(run.microsPerTick),
              style: Bench.mono(10.5, color: Bench.of(run.engine)),
              textAlign: TextAlign.right,
            ),
            Text(
              Fmt.count(run.ticksPerSecond),
              style: num,
              textAlign: TextAlign.right,
            ),
            Text(
              '${run.decodeErrors}',
              style: run.decodeErrors == 0
                  ? num
                  : num.copyWith(color: Bench.down),
              textAlign: TextAlign.right,
            ),
          ),
      ],
    );
  }
}

/// Conditions the verdict depends on, each checked against the data.
class _Checks extends StatelessWidget {
  const _Checks({required this.race});

  final SahiRace race;

  @override
  Widget build(BuildContext context) {
    final dart = race.runsOf(SahiEngineKind.dart).toList();
    final rust = race.runsOf(SahiEngineKind.rust).toList();
    final checks = <(bool, String)>[];
    if (dart.isNotEmpty && rust.isNotEmpty) {
      final errors = race.runs.fold<int>(0, (s, r) => s + r.decodeErrors);
      checks.add((errors == 0, '$errors decode errors across all runs.'));

      final dRate = race.median(SahiEngineKind.dart, (r) => r.ticksPerSecond)!;
      final rRate = race.median(SahiEngineKind.rust, (r) => r.ticksPerSecond)!;
      final rateGap = (dRate - rRate).abs() / math.max(dRate, rRate);
      checks.add((
        rateGap < .1,
        'Both saw the same feed rate: ${Fmt.count(dRate)} and '
            '${Fmt.count(rRate)} ticks/s, '
            '${(rateGap * 100).toStringAsFixed(1)} % apart.',
      ));

      final dBytes = race.median(SahiEngineKind.dart, (r) => r.bytesPerTick)!;
      final rBytes = race.median(SahiEngineKind.rust, (r) => r.bytesPerTick)!;
      final bytesGap = (dBytes - rBytes).abs() / math.max(dBytes, rBytes);
      checks.add((
        bytesGap < .02,
        'Same payload: ${dBytes.toStringAsFixed(1)} and '
            '${rBytes.toStringAsFixed(1)} bytes per tick.',
      ));

      for (final runs in [dart, rust]) {
        if (runs.length < 2) continue;
        final v = runs.map((r) => r.microsPerTick).toList()..sort();
        final spread = v.last / v.first;
        checks.add((
          spread < 1.5,
          '${runs.first.engine.label} rounds agree: '
              '${Fmt.micros(v.first)} to ${Fmt.micros(v.last)} µs, '
              '${spread.toStringAsFixed(2)}× spread.',
        ));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('Checks'),
        if (checks.isEmpty)
          Text(
            'Run the benchmark to check the data.',
            style: Bench.heading(13, color: Bench.faint, weight: 400),
          ),
        for (final (ok, text) in checks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 44,
                  child: Text(
                    ok ? 'Pass' : 'Warn',
                    style: Bench.label(
                      12.5,
                      color: ok ? Bench.up : Bench.down,
                      weight: 700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    text,
                    style: Bench.heading(13, weight: 400, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
