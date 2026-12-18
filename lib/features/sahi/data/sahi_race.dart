import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../../app/server_address.dart';
import 'sahi_engine.dart';
import 'sahi_feed_worker.dart' show SahiFrameSample;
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
    this.frames,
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

  /// UI frames rendered inside the run's window.
  final SahiFrameStats? frames;

  /// Worker time per tick: ingest (copy in, decode, coalesce) plus taking
  /// and sending the deltas, the number the race shows.
  double get microsPerTick => ticks == 0 ? 0 : workerBusyMicros / ticks;
  double get ticksPerSecond => seconds == 0 ? 0 : ticks / seconds;
  double get bytesPerTick => ticks == 0 ? 0 : payloadBytes / ticks;
  int decodePercentile(int p) => _percentile(decodeSamples, p);

  /// Mean of [decodeSamples], worked out once: the run never changes.
  late final double decodeAverage = _average(decodeSamples);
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
    'decodeAvgUs': _round(decodeAverage, 3),
    'decodeP50Us': _percentile(decodeSamples, 50),
    'decodeP95Us': _percentile(decodeSamples, 95),
    'decodeP99Us': _percentile(decodeSamples, 99),
    'stalenessP50Us': _percentile(stalenessSamples, 50),
    'stalenessP95Us': _percentile(stalenessSamples, 95),
    'applyAvgUs': _round(deltas == 0 ? 0 : applyMicros / deltas, 1),
    ...?frames?.toJson(seconds),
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

/// UI frames rendered during one run, from the engine's [FrameTiming]s, as
/// Post 1 measured them: fps is frames over the run's seconds, and a frame
/// is slow when it misses the display's frame budget.
class SahiFrameStats {
  SahiFrameStats(this.budgetMicros);

  final int budgetMicros;
  final List<int> _build = [];
  final List<int> _raster = [];
  int _slow = 0;

  int get count => _build.length;

  void record(FrameTiming timing) {
    final build = timing.buildDuration.inMicroseconds;
    final raster = timing.rasterDuration.inMicroseconds;
    final overhead = timing.vsyncOverhead.inMicroseconds;
    _build.add(build);
    _raster.add(raster);
    // A frame misses its deadline when the UI thread starts late (busy) or
    // builds slowly, or when rasterizing overruns.
    if (overhead + build > budgetMicros || raster > budgetMicros) _slow++;
  }

  Map<String, Object> toJson(double seconds) {
    final build = List.of(_build)..sort();
    final raster = List.of(_raster)..sort();
    return {
      'frames': count,
      'fps': SahiRaceRun._round(seconds == 0 ? 0 : count / seconds, 1),
      'frameBudgetUs': budgetMicros,
      'slowFrames': _slow,
      'slowFramePercent': SahiRaceRun._round(
        count == 0 ? 0 : _slow / count * 100,
        2,
      ),
      'buildAvgUs': SahiRaceRun._round(SahiRaceRun._average(build), 1),
      'buildP95Us': SahiRaceRun._percentile(build, 95),
      'rasterAvgUs': SahiRaceRun._round(SahiRaceRun._average(raster), 1),
      'rasterP95Us': SahiRaceRun._percentile(raster, 95),
    };
  }
}

/// [interrupted]: stopped because the app went to the background; the
/// race is not valid and is not resumed.
enum SahiRacePhase { idle, warming, measuring, done, failed, interrupted }

/// Thrown inside a race when it is cancelled, to unwind from any wait.
class _RaceStopped implements Exception {
  const _RaceStopped();
}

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
  bool _interrupted = false;

  /// True from the start of [run] until it has released its worker.
  bool _busy = false;

  /// Completed by [cancel]; every wait in a race listens to it.
  Completer<void> _stop = Completer<void>();
  String? _error;
  int _liveTicks = 0;
  int _liveBusy = 0;
  final List<double> _liveTrace = [];
  final ValueNotifier<int> _progress = ValueNotifier(0);

  /// Notifies once per [traceStep] while measuring: [liveTrace], [elapsed]
  /// and [runRemaining] moved. Listeners of the race itself hear only state
  /// changes (phase, engine, finished runs, start and end).
  Listenable get live => _progress;

  SahiRacePhase get phase => _phase;

  /// Whether a race holds the feed: from [run]'s start until its worker
  /// has exited, so no new race can start while one is still shutting down.
  bool get running => _busy;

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

  /// Stops the race at whatever it is doing (connecting, settling or
  /// measuring) and releases its worker. With [interrupted], the race is
  /// marked [SahiRacePhase.interrupted] and its results are not valid.
  void cancel({bool interrupted = false}) {
    if (!_busy || _cancelled) return;
    _cancelled = true;
    _interrupted = interrupted;
    if (!_stop.isCompleted) _stop.complete();
    notifyListeners();
  }

  /// [future], or [_RaceStopped] as soon as the race is cancelled.
  Future<T> _unlessStopped<T>(Future<T> future) {
    if (_cancelled) return Future.error(const _RaceStopped());
    return Future.any([
      future,
      _stop.future.then<T>((_) => throw const _RaceStopped()),
    ]);
  }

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
    _progress.dispose();
    super.dispose();
  }

  /// Runs [rounds] rounds; each measures both engines for [seconds] seconds.
  /// Rounds alternate which engine goes first. With an even [rounds] each
  /// engine leads equally often, so warm-up and thermal drift hit both
  /// equally. [onRun] sees every finished run. [prepare] runs first, once
  /// the race holds the feed (the live feed suspends there). [onFrame],
  /// when set, gets sampled raw frames as the Feed screen does. Throws
  /// [StateError] if a race is already running or still shutting down.
  Future<List<SahiRaceRun>> run({
    required ServerAddress server,
    required int seconds,
    int rounds = 1,
    SahiLoad load = SahiLoad.heavy,
    void Function(SahiRaceRun run)? onRun,
    Future<void> Function()? prepare,
    void Function(SahiFrameSample sample)? onFrame,
  }) async {
    if (_busy) throw StateError('A race is already running');
    _busy = true;
    _cancelled = false;
    _interrupted = false;
    _stop = Completer<void>();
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
    notifyListeners();
    try {
      await prepare?.call();
      for (_slot = 0; _slot < _schedule.length && !_cancelled; _slot++) {
        final result = await _measure(
          server: server,
          engine: _schedule[_slot],
          round: _slot ~/ 2 + 1,
          seconds: seconds,
          load: load,
          onFrame: onFrame,
        );
        runs.add(result);
        _runs.add(result);
        onRun?.call(result);
        notifyListeners();
      }
      if (_cancelled) throw const _RaceStopped();
      _phase = SahiRacePhase.done;
    } on _RaceStopped {
      _phase = _interrupted ? SahiRacePhase.interrupted : SahiRacePhase.idle;
      if (_interrupted) {
        _error =
            'Interrupted: the app went to the background. '
            'These results are not valid.';
      }
    } catch (error) {
      if (_cancelled) {
        _phase = _interrupted ? SahiRacePhase.interrupted : SahiRacePhase.idle;
      } else {
        _error = '$error';
        _phase = SahiRacePhase.failed;
      }
    } finally {
      _current = null;
      _slot = -1;
      _total.stop();
      _clock
        ..stop()
        ..reset();
      // Release the race's worker before another race or the live feed
      // can take the controller.
      await controller.disconnect();
      _busy = false;
      notifyListeners();
    }
    return runs;
  }

  Future<SahiRaceRun> _measure({
    required ServerAddress server,
    required SahiEngineKind engine,
    required int round,
    required int seconds,
    required SahiLoad load,
    void Function(SahiFrameSample sample)? onFrame,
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

    final refreshRate =
        PlatformDispatcher.instance.views.firstOrNull?.display.refreshRate ??
        60;
    final frames = SahiFrameStats((1e6 / refreshRate).round());
    void onTimings(List<FrameTiming> timings) {
      // Only frames rendered inside the measurement window count.
      if (measuring && windowOpen.isCompleted) timings.forEach(frames.record);
    }

    SchedulerBinding.instance.addTimingsCallback(onTimings);
    try {
      await _unlessStopped(
        controller.connect(
          server: server,
          engine: engine,
          load: load,
          inspect: onFrame != null,
          onFrame: onFrame,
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
        ),
      );
      await _unlessStopped(
        firstDelta.future.timeout(const Duration(seconds: 10)),
      );
      // Let the subscription snapshot burst pass before measuring.
      await _unlessStopped(
        Future<void>.delayed(const Duration(milliseconds: 600)),
      );

      measuring = true;
      _phase = SahiRacePhase.measuring;
      notifyListeners();
      await _unlessStopped(
        windowOpen.future.timeout(const Duration(seconds: 10)),
      );
      var nextTrace = traceStep;
      var traceTicks = 0, traceBusy = 0;
      while (_clock.elapsed < _length) {
        if (!controller.connected) throw StateError('Feed disconnected');
        await _unlessStopped(
          Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        if (_clock.elapsed >= nextTrace) {
          nextTrace += traceStep;
          final dt = ticks - traceTicks, db = busy - traceBusy;
          traceTicks = ticks;
          traceBusy = busy;
          if (dt > 0) _liveTrace.add(db / dt);
          if (!_disposed) _progress.value++;
        }
      }
      measuring = false;
      final elapsed = _clock.elapsedMicroseconds / 1e6;
      _clock.stop();
      await controller.disconnect();
      if (ticks == 0) {
        throw StateError('No ticks received from ${engine.label}');
      }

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
        frames: frames,
      );
    } finally {
      SchedulerBinding.instance.removeTimingsCallback(onTimings);
    }
  }
}
