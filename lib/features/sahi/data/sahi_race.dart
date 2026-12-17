import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../app/server_address.dart';
import 'sahi_engine.dart';
import 'sahi_market_controller.dart';

/// One engine's measured run.
class SahiRaceRun {
  SahiRaceRun({
    required this.engine,
    required this.round,
    required this.seconds,
    required this.ticks,
    required this.payloadBytes,
    required this.decodeErrors,
    this.streamErrors = 0,
    required this.workerBusyMicros,
    required this.applyMicros,
    required this.deltas,
    required List<int> decodeSamples,
    required List<int> stalenessSamples,
    this.trace = const [],
  }) : decodeSamples = (decodeSamples..sort()),
       stalenessSamples = (stalenessSamples..sort());

  final SahiEngineKind engine;
  final int round;
  final double seconds;
  final int ticks;
  final int payloadBytes;
  final int decodeErrors;

  /// Error messages the server sent during the run.
  final int streamErrors;
  final int workerBusyMicros;
  final int applyMicros;
  final int deltas;

  /// Sorted, µs.
  final List<int> decodeSamples;
  final List<int> stalenessSamples;

  /// Worker µs per tick in each [SahiRace.traceStep] of the run.
  final List<double> trace;

  /// Worker time per tick: decode, coalesce and delta packing, the number
  /// the race shows.
  double get microsPerTick => ticks == 0 ? 0 : workerBusyMicros / ticks;
  double get ticksPerSecond => seconds == 0 ? 0 : ticks / seconds;
  double get bytesPerTick => ticks == 0 ? 0 : payloadBytes / ticks;
  int decodePercentile(int p) => _percentile(decodeSamples, p);
  int stalenessPercentile(int p) => _percentile(stalenessSamples, p);

  Map<String, Object> toJson() => {
    'engine': engine.name,
    'round': round,
    'seconds': _round(seconds, 2),
    'ticks': ticks,
    'ticksPerSecond': _round(ticks / seconds, 1),
    'payloadBytes': payloadBytes,
    'decodeErrors': decodeErrors,
    'streamErrors': streamErrors,
    'workerUsPerTick': _round(microsPerTick, 3),
    'workerBusyPercent': _round(workerBusyMicros / (seconds * 1e4), 2),
    'decodeAvgUs': _round(_average(decodeSamples), 3),
    'decodeP50Us': _percentile(decodeSamples, 50),
    'decodeP95Us': _percentile(decodeSamples, 95),
    'decodeP99Us': _percentile(decodeSamples, 99),
    'stalenessP50Us': _percentile(stalenessSamples, 50),
    'stalenessP95Us': _percentile(stalenessSamples, 95),
    'applyAvgUs': _round(deltas == 0 ? 0 : applyMicros / deltas, 1),
  };

  static double _round(double v, int digits) =>
      double.parse(v.toStringAsFixed(digits));

  static double _average(List<int> v) =>
      v.isEmpty ? 0 : v.fold<int>(0, (a, b) => a + b) / v.length;

  /// Nearest-rank percentile of sorted [v].
  static int _percentile(List<int> v, int p) {
    if (v.isEmpty) return 0;
    final rank = (p / 100 * v.length).ceil().clamp(1, v.length);
    return v[rank - 1];
  }
}

enum SahiRacePhase { idle, warming, measuring, done, failed }

/// Races the Dart and Rust engines on the same feed, one after the other,
/// over [SahiMarketController]. Observable for the Race screen.
class SahiRace extends ChangeNotifier {
  SahiRace(this.controller);

  final SahiMarketController controller;

  /// Interval of the live µs-per-tick trace.
  static const Duration traceStep = Duration(milliseconds: 250);

  /// Connect, first delta and settle before each run, as an estimate for
  /// the schedule.
  static const Duration setupEstimate = Duration(milliseconds: 1500);

  SahiRacePhase _phase = SahiRacePhase.idle;
  SahiEngineKind? _current;
  final List<SahiRaceRun> _runs = [];
  List<SahiEngineKind> _schedule = const [];
  int _slot = -1;
  int _seconds = 0;
  final Stopwatch _clock = Stopwatch();
  final Stopwatch _total = Stopwatch();
  Duration _length = Duration.zero;
  bool _cancelled = false;
  String? _error;
  int _liveTicks = 0;
  int _liveBusy = 0;
  final List<double> _liveTrace = [];

  SahiRacePhase get phase => _phase;
  bool get running =>
      _phase == SahiRacePhase.warming || _phase == SahiRacePhase.measuring;

  /// The engine on the track now.
  SahiEngineKind? get current => _current;

  /// Finished runs of the current or last race, in order.
  List<SahiRaceRun> get runs => _runs;

  /// Engine of every planned run, in order: rounds alternate who goes first.
  List<SahiEngineKind> get schedule => _schedule;

  /// Index into [schedule] of the run on the track; -1 when idle.
  int get slot => _slot;

  /// Measured seconds per run of the current or last race.
  int get seconds => _seconds;

  /// Wall time since the race started.
  Duration get elapsed => _total.elapsed;

  /// Measured time left in the current run.
  Duration get runRemaining =>
      _phase == SahiRacePhase.measuring ? _length - _clock.elapsed : _length;

  /// Worker µs per tick of the run on the track, per [traceStep].
  List<double> get liveTrace => _liveTrace;

  /// Last finished run per engine.
  SahiRaceRun? latest(SahiEngineKind engine) {
    for (final run in _runs.reversed) {
      if (run.engine == engine) return run;
    }
    return null;
  }

  String? get error => _error;

  /// Runs of [engine] in the current or last race.
  Iterable<SahiRaceRun> runsOf(SahiEngineKind engine) =>
      _runs.where((r) => r.engine == engine);

  /// Median over [engine]'s runs of [value]; null without runs.
  double? median(SahiEngineKind engine, double Function(SahiRaceRun) value) {
    final v = runsOf(engine).map(value).toList()..sort();
    if (v.isEmpty) return null;
    final mid = v.length ~/ 2;
    return v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  }

  /// Expected wall time of a race with these settings.
  static Duration estimate({required int seconds, required int rounds}) =>
      (Duration(seconds: seconds) + setupEstimate) * (rounds * 2);

  /// Worker µs per tick of the engine on the track so far; null before the
  /// first measured tick.
  double? get liveMicrosPerTick =>
      _liveTicks == 0 ? null : _liveBusy / _liveTicks;

  /// 0..1 of the current engine's measuring window.
  double get progress => _length == Duration.zero
      ? 0
      : math.min(1, _clock.elapsedMicroseconds / _length.inMicroseconds);

  /// The faster engine by median worker time per tick over all rounds, and
  /// how many times less time it needs.
  ({SahiEngineKind winner, double factor})? get verdict {
    final d = median(SahiEngineKind.dart, (r) => r.microsPerTick);
    final r = median(SahiEngineKind.rust, (r) => r.microsPerTick);
    if (d == null || r == null || d == 0 || r == 0) return null;
    final dartFaster = d < r;
    return (
      winner: dartFaster ? SahiEngineKind.dart : SahiEngineKind.rust,
      factor: dartFaster ? r / d : d / r,
    );
  }

  void cancel() => _cancelled = true;

  bool _disposed = false;

  // A race still unwinding (awaiting disconnect) when the app shell is
  // disposed must not notify a disposed notifier.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Runs [rounds] rounds; each measures both engines for [seconds] seconds.
  /// Rounds alternate which engine goes first. With an even [rounds] each
  /// engine leads equally often, so warm-up and thermal drift hit both
  /// equally. [onRun] sees every finished run.
  Future<List<SahiRaceRun>> run({
    required ServerAddress server,
    required int seconds,
    int rounds = 1,
    SahiLoad load = SahiLoad.heavy,
    void Function(SahiRaceRun run)? onRun,
  }) async {
    _cancelled = false;
    _error = null;
    _runs.clear();
    _seconds = seconds;
    _schedule = [
      for (var round = 1; round <= rounds; round++)
        ...(round.isOdd
            ? SahiEngineKind.values
            : SahiEngineKind.values.reversed),
    ];
    _total
      ..reset()
      ..start();
    final runs = <SahiRaceRun>[];
    try {
      for (_slot = 0; _slot < _schedule.length && !_cancelled; _slot++) {
        final result = await _measure(
          server: server,
          engine: _schedule[_slot],
          round: _slot ~/ 2 + 1,
          seconds: seconds,
          load: load,
        );
        if (result == null) break;
        runs.add(result);
        _runs.add(result);
        onRun?.call(result);
        notifyListeners();
      }
      _phase = _cancelled ? SahiRacePhase.idle : SahiRacePhase.done;
    } catch (error) {
      _error = '$error';
      _phase = SahiRacePhase.failed;
    } finally {
      _current = null;
      _slot = -1;
      _total.stop();
      _clock
        ..stop()
        ..reset();
      await controller.disconnect();
      notifyListeners();
    }
    return runs;
  }

  Future<SahiRaceRun?> _measure({
    required ServerAddress server,
    required SahiEngineKind engine,
    required int round,
    required int seconds,
    required SahiLoad load,
  }) async {
    _current = engine;
    _liveTicks = 0;
    _liveBusy = 0;
    _liveTrace.clear();
    _phase = SahiRacePhase.warming;
    _length = Duration(seconds: seconds);
    _clock
      ..stop()
      ..reset();
    notifyListeners();

    var measuring = false;
    var ticks = 0, bytes = 0, errors = 0, streamErrors = 0;
    var busy = 0, apply = 0, deltas = 0;
    final decode = <int>[];
    final staleness = <int>[];
    final firstDelta = Completer<void>();
    // Completed by the first delta after measuring starts. That delta's
    // ticks arrived before the window, so it only starts the clock.
    final windowOpen = Completer<void>();

    controller.notifyUi = true;
    await controller.connect(
      server: server,
      engine: engine,
      load: load,
      onMetrics: (m) {
        if (!firstDelta.isCompleted) firstDelta.complete();
        if (!measuring) return;
        if (!windowOpen.isCompleted) {
          _clock.start();
          windowOpen.complete();
          return;
        }
        ticks += m.ticks;
        bytes += m.payloadBytes;
        busy += m.workerBusyMicros;
        _liveTicks = ticks;
        _liveBusy = busy;
        apply += m.applyMicros;
        deltas++;
        decode.addAll(m.decodeSamples);
        staleness.add(m.stalenessMicros);
      },
      onErrors: (decode, stream) {
        if (!windowOpen.isCompleted) return;
        errors += decode;
        streamErrors += stream;
      },
    );
    await firstDelta.future.timeout(const Duration(seconds: 10));
    // Let the subscription snapshot burst pass before measuring.
    await Future<void>.delayed(const Duration(milliseconds: 600));

    measuring = true;
    _phase = SahiRacePhase.measuring;
    notifyListeners();
    await windowOpen.future.timeout(const Duration(seconds: 10));
    var nextTrace = traceStep;
    var traceTicks = 0, traceBusy = 0;
    while (_clock.elapsed < _length && !_cancelled) {
      if (!controller.connected) throw StateError('Feed disconnected');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (_clock.elapsed >= nextTrace) {
        nextTrace += traceStep;
        final dt = ticks - traceTicks, db = busy - traceBusy;
        traceTicks = ticks;
        traceBusy = busy;
        if (dt > 0) _liveTrace.add(db / dt);
        notifyListeners();
      }
    }
    measuring = false;
    final elapsed = _clock.elapsedMicroseconds / 1e6;
    _clock.stop();
    await controller.disconnect();
    if (_cancelled) return null;
    if (ticks == 0) throw StateError('No ticks received from ${engine.label}');

    return SahiRaceRun(
      engine: engine,
      round: round,
      seconds: elapsed,
      ticks: ticks,
      payloadBytes: bytes,
      decodeErrors: errors,
      streamErrors: streamErrors,
      workerBusyMicros: busy,
      applyMicros: apply,
      deltas: deltas,
      decodeSamples: decode,
      stalenessSamples: staleness,
      trace: List.of(_liveTrace),
    );
  }
}
