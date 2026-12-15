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
    required this.workerBusyMicros,
    required this.applyMicros,
    required this.deltas,
    required List<int> decodeSamples,
    required List<int> stalenessSamples,
  }) : decodeSamples = (decodeSamples..sort()),
       stalenessSamples = (stalenessSamples..sort());

  final SahiEngineKind engine;
  final int round;
  final double seconds;
  final int ticks;
  final int payloadBytes;
  final int decodeErrors;
  final int workerBusyMicros;
  final int applyMicros;
  final int deltas;

  /// Sorted, µs.
  final List<int> decodeSamples;
  final List<int> stalenessSamples;

  /// Worker time per tick: decode plus coalesce, the number the race shows.
  double get microsPerTick => ticks == 0 ? 0 : workerBusyMicros / ticks;

  Map<String, Object> toJson() => {
    'engine': engine.name,
    'round': round,
    'seconds': _round(seconds, 2),
    'ticks': ticks,
    'ticksPerSecond': _round(ticks / seconds, 1),
    'payloadBytes': payloadBytes,
    'decodeErrors': decodeErrors,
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

  SahiRacePhase _phase = SahiRacePhase.idle;
  SahiEngineKind? _current;
  final Map<SahiEngineKind, SahiRaceRun> _latest = {};
  final Stopwatch _clock = Stopwatch();
  Duration _length = Duration.zero;
  bool _cancelled = false;
  String? _error;
  int _liveTicks = 0;
  int _liveBusy = 0;

  SahiRacePhase get phase => _phase;
  bool get running =>
      _phase == SahiRacePhase.warming || _phase == SahiRacePhase.measuring;

  /// The engine on the track now.
  SahiEngineKind? get current => _current;

  /// Last finished run per engine.
  SahiRaceRun? latest(SahiEngineKind engine) => _latest[engine];
  String? get error => _error;

  /// Worker µs per tick of the engine on the track so far; null before the
  /// first measured tick.
  double? get liveMicrosPerTick =>
      _liveTicks == 0 ? null : _liveBusy / _liveTicks;

  /// 0..1 of the current engine's measuring window.
  double get progress => _length == Duration.zero
      ? 0
      : math.min(1, _clock.elapsedMicroseconds / _length.inMicroseconds);

  /// The faster engine of the last finished race and how many times faster.
  ({SahiEngineKind winner, double factor})? get verdict {
    final d = _latest[SahiEngineKind.dart];
    final r = _latest[SahiEngineKind.rust];
    if (d == null || r == null || d.ticks == 0 || r.ticks == 0) return null;
    final dartFaster = d.microsPerTick < r.microsPerTick;
    return (
      winner: dartFaster ? SahiEngineKind.dart : SahiEngineKind.rust,
      factor: dartFaster
          ? r.microsPerTick / d.microsPerTick
          : d.microsPerTick / r.microsPerTick,
    );
  }

  void cancel() => _cancelled = true;

  /// Runs [rounds] rounds; each measures both engines for [seconds] seconds.
  /// Rounds alternate which engine goes first, so warm-up and thermal drift
  /// hit both equally. [onRun] sees every finished run.
  Future<List<SahiRaceRun>> run({
    required ServerAddress server,
    required int seconds,
    int rounds = 1,
    SahiLoad load = SahiLoad.heavy,
    void Function(SahiRaceRun run)? onRun,
  }) async {
    _cancelled = false;
    _error = null;
    _latest.clear();
    final runs = <SahiRaceRun>[];
    try {
      for (var round = 1; round <= rounds && !_cancelled; round++) {
        final order = round.isOdd
            ? SahiEngineKind.values
            : SahiEngineKind.values.reversed;
        for (final engine in order) {
          if (_cancelled) break;
          final result = await _measure(
            server: server,
            engine: engine,
            round: round,
            seconds: seconds,
            load: load,
          );
          if (result == null) break;
          runs.add(result);
          _latest[engine] = result;
          onRun?.call(result);
          notifyListeners();
        }
      }
      _phase = _cancelled ? SahiRacePhase.idle : SahiRacePhase.done;
    } catch (error) {
      _error = '$error';
      _phase = SahiRacePhase.failed;
    } finally {
      _current = null;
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
    _phase = SahiRacePhase.warming;
    _length = Duration(seconds: seconds);
    _clock
      ..stop()
      ..reset();
    notifyListeners();

    var measuring = false;
    var ticks = 0, bytes = 0, errors = 0, busy = 0, apply = 0, deltas = 0;
    final decode = <int>[];
    final staleness = <int>[];
    final firstDelta = Completer<void>();

    controller.notifyUi = true;
    await controller.connect(
      server: server,
      engine: engine,
      load: load,
      onMetrics: (m) {
        if (!firstDelta.isCompleted) firstDelta.complete();
        if (!measuring) return;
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
      onErrors: (n) {
        if (measuring) errors += n;
      },
    );
    await firstDelta.future.timeout(const Duration(seconds: 10));
    // Let the subscription snapshot burst pass before measuring.
    await Future<void>.delayed(const Duration(milliseconds: 600));

    measuring = true;
    _phase = SahiRacePhase.measuring;
    _clock.start();
    notifyListeners();
    while (_clock.elapsed < _length && !_cancelled) {
      if (!controller.connected) throw StateError('Feed disconnected');
      await Future<void>.delayed(const Duration(milliseconds: 100));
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
      workerBusyMicros: busy,
      applyMicros: apply,
      deltas: deltas,
      decodeSamples: decode,
      stalenessSamples: staleness,
    );
  }
}
