import 'dart:async';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// How often a part of the screen needs to change to be useful.
enum PaceClass {
  /// Numbers to read. People read about 3 to 5 changes a second, so these
  /// update at a fixed [Pacing.textHz] on every device.
  text,

  /// Motion to follow: charts and depth bars. Smoother is better, up to
  /// what the device can draw, so this rate adapts to frame cost.
  graphic,
}

/// How [Pacing] sets the graphic rate.
enum PacingMode {
  /// No pacing: parts update on every change, as without a [Pacing].
  off,

  /// Graphics at [Pacing.fixedGraphicHz]: the same UI load on every device
  /// and engine, for comparable frame rates.
  fixed,

  /// Graphics step between [Pacing.graphicLevels] by measured frame cost.
  adaptive;

  static PacingMode parse(String name) =>
      values.firstWhere((m) => m.name == name, orElse: () => adaptive);
}

/// Caps how often feed-driven parts below it rebuild, by [PaceClass].
///
/// Plug-in layer: wrap a screen in [Pacing] and parts that ask for a pace
/// (see [Pacing.ticksOf]) rebuild on its ticks, only if their data changed
/// since the last one. Without a [Pacing] above them, or with
/// [PacingMode.off], they rebuild on every change. Removing the wrapper
/// restores that behaviour exactly.
///
/// Ticks run only while the subtree is on screen ([TickerMode]).
class Pacing extends StatefulWidget {
  const Pacing({super.key, required this.mode, required this.child});

  final PacingMode mode;
  final Widget child;

  static const int textHz = 5;
  static const int fixedGraphicHz = 30;

  /// Graphic rates, fastest first.
  static const List<int> graphicLevels = [60, 30, 15, 5];

  /// The ticks for [pace] from the nearest [Pacing], or null to update on
  /// every change. Does not make the caller depend on the [Pacing].
  static Listenable? ticksOf(BuildContext context, PaceClass pace) {
    final scope = context.getInheritedWidgetOfExactType<_PacingScope>();
    return scope?.state._ticksOf(pace);
  }

  @override
  State<Pacing> createState() => _PacingState();
}

class _PacingState extends State<Pacing> {
  final _Ticks _text = _Ticks(Pacing.textHz);
  late final _Ticks _graphic = _Ticks(_startHz);

  bool _visible = false;

  // Adaptive control.
  static const Duration _window = Duration(seconds: 1);
  static const double _dropDown = 0.10;
  static const double _dropUp = 0.02;
  static const int _cleanWindowsToStepUp = 3;

  final List<FrameTiming> _timings = [];
  DateTime _windowStart = DateTime.now();
  int _cleanWindows = 0;
  bool _timingsAttached = false;

  int get _startHz => switch (widget.mode) {
    PacingMode.fixed => Pacing.fixedGraphicHz,
    _ => Pacing.graphicLevels.first,
  };

  Listenable? _ticksOf(PaceClass pace) {
    if (widget.mode == PacingMode.off) return null;
    return pace == PaceClass.text ? _text : _graphic;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible == _visible) return;
    _visible = visible;
    final run = visible && widget.mode != PacingMode.off;
    _text.running = run;
    _graphic.running = run;
    _watchFrames(run && widget.mode == PacingMode.adaptive);
  }

  @override
  void dispose() {
    _watchFrames(false);
    _text.dispose();
    _graphic.dispose();
    super.dispose();
  }

  void _watchFrames(bool on) {
    if (on == _timingsAttached) return;
    _timingsAttached = on;
    if (on) {
      _timings.clear();
      _windowStart = DateTime.now();
      _cleanWindows = 0;
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } else {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    }
  }

  /// Steps the graphic rate down when more than [_dropDown] of frames miss
  /// their vsync slot, and up after [_cleanWindowsToStepUp] windows with
  /// under [_dropUp] missed.
  void _onTimings(List<FrameTiming> timings) {
    _timings.addAll(timings);
    if (DateTime.now().difference(_windowStart) < _window) return;
    final missed = _missedShare(_timings);
    _timings.clear();
    _windowStart = DateTime.now();
    if (missed == null) return;

    final levels = Pacing.graphicLevels;
    final level = levels.indexOf(_graphic.hz);
    if (missed > _dropDown) {
      _cleanWindows = 0;
      if (level < levels.length - 1) _graphic.hz = levels[level + 1];
    } else if (missed < _dropUp) {
      if (++_cleanWindows >= _cleanWindowsToStepUp && level > 0) {
        _cleanWindows = 0;
        _graphic.hz = levels[level - 1];
      }
    } else {
      _cleanWindows = 0;
    }
    if (_graphic.hz != levels[level]) {
      debugPrint(
        'PACING graphic ${_graphic.hz} Hz (missed ${(missed * 100).round()}%)',
      );
    }
  }

  /// Share of frames whose build or raster took longer than the display's
  /// frame period, or null with too few frames to judge. The period is the
  /// shortest gap between vsyncs seen, as the reported display rate is not
  /// reliable on every Android device.
  static double? _missedShare(List<FrameTiming> timings) {
    if (timings.length < 10) return null;
    var period = 1 << 62;
    for (var i = 1; i < timings.length; i++) {
      final gap =
          timings[i].timestampInMicroseconds(FramePhase.vsyncStart) -
          timings[i - 1].timestampInMicroseconds(FramePhase.vsyncStart);
      if (gap > 0 && gap < period) period = gap;
    }
    if (period == 1 << 62) return null;
    var missed = 0;
    for (final t in timings) {
      final cost = t.buildDuration > t.rasterDuration
          ? t.buildDuration
          : t.rasterDuration;
      if (cost.inMicroseconds > period) missed++;
    }
    return missed / timings.length;
  }

  @override
  Widget build(BuildContext context) =>
      _PacingScope(state: this, child: widget.child);
}

class _PacingScope extends InheritedWidget {
  const _PacingScope({required this.state, required super.child});

  final _PacingState state;

  @override
  bool updateShouldNotify(_PacingScope old) => false;
}

/// Notifies [hz] times a second while [running] and listened to.
class _Ticks extends ChangeNotifier {
  _Ticks(this._hz);

  int _hz;
  bool _running = false;
  Timer? _timer;

  int get hz => _hz;
  set hz(int value) {
    if (value == _hz) return;
    _hz = value;
    _restart();
  }

  set running(bool value) {
    if (value == _running) return;
    _running = value;
    _restart();
  }

  void _restart() {
    _timer?.cancel();
    _timer = _running
        ? Timer.periodic(
            Duration(microseconds: 1000000 ~/ _hz),
            (_) => notifyListeners(),
          )
        : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
