import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../app/server_address.dart';
import 'sahi_engine.dart';
import 'sahi_frame_log.dart';
import 'sahi_market_controller.dart';

enum SahiFeedStatus { idle, connecting, live, failed }

/// One measurement window of the live feed.
class SahiLiveSample {
  const SahiLiveSample({
    required this.engine,
    required this.microsPerTick,
    required this.ticksPerSecond,
    required this.bytesPerSecond,
    required this.busyPercent,
    required this.decodeP50,
    required this.ageP50Micros,
  });

  final SahiEngineKind engine;

  /// Worker time per tick (ingest plus taking and sending deltas), µs.
  final double microsPerTick;
  final double ticksPerSecond;
  final double bytesPerSecond;

  /// Share of wall time the worker isolate spent on ticks.
  final double busyPercent;

  /// Median decode time per tick, µs.
  final int decodeP50;

  /// Median over deltas of the oldest tick's age when the UI applied its
  /// delta, µs. Mostly frame pacing: one delta is pulled per frame.
  final int ageP50Micros;
}

/// The live feed behind the Live and Market screens: which engine reads
/// it, whether it is connected, and one [SahiLiveSample] per 400 ms window
/// for the last minute.
///
/// The race borrows [controller]; call [suspend] before and [resume] after.
class SahiLiveFeed extends ChangeNotifier {
  SahiLiveFeed(this.controller);

  final SahiMarketController controller;

  static const Duration window = Duration(milliseconds: 400);

  /// Subscription load of the live feed: normal (default) or heavy, set with
  /// `--dart-define=FEED_LOAD=heavy`. Benchmark runs choose their own load.
  static final SahiLoad load = SahiLoad.values.byName(
    const String.fromEnvironment('FEED_LOAD', defaultValue: 'normal'),
  );

  /// Samples kept: one minute of windows.
  static const int historyLength = 150;

  SahiEngineKind _engine = SahiEngineKind.dart;
  SahiFeedStatus _status = SahiFeedStatus.idle;
  ServerAddress? _server;
  bool _suspended = false;
  int _attempt = 0;

  // Current window.
  int _ticks = 0;
  int _busyMicros = 0;
  int _bytes = 0;
  final List<int> _decode = [];
  final List<int> _ages = [];
  final Stopwatch _windowWatch = Stopwatch();
  Timer? _windowTimer;

  final List<SahiLiveSample> _history = [];
  int _decodeErrors = 0;
  int _streamErrors = 0;
  int _totalTicks = 0;
  int _totalBytes = 0;
  bool _inspecting = false;

  /// Frames sampled for the Feed Inspector while [inspecting].
  final SahiFrameLog frames = SahiFrameLog();

  final ValueNotifier<int> _windows = ValueNotifier(0);

  /// Notifies once per [window]: [history], [latest] and the totals moved.
  /// Listeners of the feed itself hear only state changes (status, engine,
  /// server, inspecting).
  Listenable get windows => _windows;

  SahiEngineKind get engine => _engine;
  SahiFeedStatus get status => _status;
  ServerAddress? get server => _server;

  /// Oldest first; each sample remembers which engine produced it.
  List<SahiLiveSample> get history => _history;

  /// The latest window, if it was measured with the current engine.
  SahiLiveSample? get latest {
    final last = _history.isEmpty ? null : _history.last;
    return last != null && last.engine == _engine ? last : null;
  }

  /// Malformed frames since the current connection opened.
  int get decodeErrors => _decodeErrors;

  /// Error messages from the server since the current connection opened.
  int get streamErrors => _streamErrors;

  /// Ticks and payload bytes since the current connection opened.
  int get totalTicks => _totalTicks;
  int get totalBytes => _totalBytes;

  /// Whether the worker copies sampled raw frames into [frames].
  bool get inspecting => _inspecting;

  void setInspecting(bool on) {
    if (on == _inspecting) return;
    _inspecting = on;
    // While suspended a race owns the controller; don't sample its frames.
    // [_connect] sends the current state when the feed comes back.
    if (!_suspended) controller.setInspect(on);
    notifyListeners();
  }

  /// Connects to [server], or reconnects if it changed.
  Future<void> start(ServerAddress server) {
    if (_server?.toString() == server.toString() &&
        _status != SahiFeedStatus.failed &&
        _status != SahiFeedStatus.idle) {
      return Future.value();
    }
    _server = server;
    return _connect();
  }

  Future<void> retry() => _connect();

  Future<void> select(SahiEngineKind engine) {
    if (engine == _engine) return Future.value();
    _engine = engine;
    notifyListeners();
    return _connect();
  }

  Future<void> suspend() async {
    _suspended = true;
    _attempt++;
    _stopWindow();
    await controller.disconnect();
    _setStatus(SahiFeedStatus.idle);
  }

  Future<void> resume() {
    _suspended = false;
    return _connect();
  }

  Future<void> _connect() async {
    final server = _server;
    if (server == null || _suspended) return;
    final attempt = ++_attempt;
    _stopWindow();
    _decodeErrors = 0;
    _streamErrors = 0;
    _totalTicks = 0;
    _totalBytes = 0;
    frames.clear();
    _setStatus(SahiFeedStatus.connecting);
    controller.notifyUi = true;
    try {
      await controller.connect(
        server: server,
        engine: _engine,
        load: load,
        onMetrics: _onMetrics,
        onErrors: (decode, stream) {
          _decodeErrors += decode;
          _streamErrors += stream;
        },
        onFrame: frames.add,
        inspect: _inspecting,
      );
      if (attempt != _attempt) return;
      // A toggle while connecting reached no worker; send the current state.
      controller.setInspect(_inspecting);
      _startWindow();
      _setStatus(SahiFeedStatus.live);
    } catch (error) {
      if (attempt != _attempt) return;
      print('[SahiLiveFeed] $error');
      _setStatus(SahiFeedStatus.failed);
    }
  }

  void _onMetrics(SahiDeltaMetrics m) {
    _ticks += m.ticks;
    _busyMicros += m.workerBusyMicros;
    _bytes += m.payloadBytes;
    _totalTicks += m.ticks;
    _totalBytes += m.payloadBytes;
    _decode.addAll(m.decodeSamples);
    _ages.add(m.stalenessMicros);
  }

  void _resetWindow() {
    _ticks = 0;
    _busyMicros = 0;
    _bytes = 0;
    _decode.clear();
    _ages.clear();
  }

  static int _median(List<int> values) {
    if (values.isEmpty) return 0;
    values.sort();
    return values[values.length ~/ 2];
  }

  void _startWindow() {
    _resetWindow();
    _windowWatch
      ..reset()
      ..start();
    _windowTimer = Timer.periodic(window, (_) => _closeWindow());
  }

  void _closeWindow() {
    final seconds = _windowWatch.elapsedMicroseconds / 1e6;
    _windowWatch
      ..reset()
      ..start();
    if (!controller.connected) {
      _setStatus(SahiFeedStatus.failed);
      _stopWindow();
      return;
    }
    if (_ticks > 0 && seconds > 0) {
      _history.add(
        SahiLiveSample(
          engine: _engine,
          microsPerTick: _busyMicros / _ticks,
          ticksPerSecond: _ticks / seconds,
          bytesPerSecond: _bytes / seconds,
          busyPercent: _busyMicros / (seconds * 1e4),
          decodeP50: _median(_decode),
          ageP50Micros: _median(_ages),
        ),
      );
      if (_history.length > historyLength) _history.removeAt(0);
    }
    _resetWindow();
    _windows.value++;
  }

  void _stopWindow() {
    _windowTimer?.cancel();
    _windowTimer = null;
    _windowWatch.stop();
  }

  void _setStatus(SahiFeedStatus status) {
    if (_status == status) return;
    _status = status;
    notifyListeners();
  }

  @override
  void dispose() {
    _attempt++;
    _stopWindow();
    frames.dispose();
    _windows.dispose();
    super.dispose();
  }
}
