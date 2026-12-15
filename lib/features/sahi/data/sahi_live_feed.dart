import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../app/server_address.dart';
import 'sahi_engine.dart';
import 'sahi_market_controller.dart';

enum SahiFeedStatus { idle, connecting, live, failed }

/// The live feed behind the Stream and Market screens: which engine reads
/// it, whether it is connected, and a rolling cost per tick.
///
/// The race borrows [controller]; call [suspend] before and [resume] after.
class SahiLiveFeed extends ChangeNotifier {
  SahiLiveFeed(this.controller);

  final SahiMarketController controller;

  static const Duration _window = Duration(milliseconds: 400);

  SahiEngineKind _engine = SahiEngineKind.dart;
  SahiFeedStatus _status = SahiFeedStatus.idle;
  ServerAddress? _server;
  bool _suspended = false;
  int _attempt = 0;

  // Current window.
  int _ticks = 0;
  int _busyMicros = 0;
  final Stopwatch _windowWatch = Stopwatch();
  Timer? _windowTimer;

  double? _microsPerTick;
  double _ticksPerSecond = 0;

  SahiEngineKind get engine => _engine;
  SahiFeedStatus get status => _status;
  ServerAddress? get server => _server;

  /// Worker time per tick (decode plus coalesce), µs; null until measured.
  double? get microsPerTick => _microsPerTick;
  double get ticksPerSecond => _ticksPerSecond;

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
    _microsPerTick = null;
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
    _setStatus(SahiFeedStatus.connecting);
    controller.notifyUi = true;
    try {
      await controller.connect(
        server: server,
        engine: _engine,
        onMetrics: _onMetrics,
      );
      if (attempt != _attempt) return;
      _startWindow();
      _setStatus(SahiFeedStatus.live);
    } catch (error) {
      if (attempt != _attempt) return;
      debugPrint('[SahiLiveFeed] $error');
      _setStatus(SahiFeedStatus.failed);
    }
  }

  void _onMetrics(SahiDeltaMetrics m) {
    _ticks += m.ticks;
    _busyMicros += m.workerBusyMicros;
  }

  void _startWindow() {
    _ticks = 0;
    _busyMicros = 0;
    _windowWatch
      ..reset()
      ..start();
    _windowTimer = Timer.periodic(_window, (_) => _closeWindow());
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
    _ticksPerSecond = seconds > 0 ? _ticks / seconds : 0;
    if (_ticks > 0) {
      final sample = _busyMicros / _ticks;
      final previous = _microsPerTick;
      // Light smoothing so the number reads calmly.
      _microsPerTick = previous == null
          ? sample
          : previous * .6 + sample * .4;
    }
    _ticks = 0;
    _busyMicros = 0;
    notifyListeners();
  }

  void _stopWindow() {
    _windowTimer?.cancel();
    _windowTimer = null;
    _windowWatch.stop();
    _ticksPerSecond = 0;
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
    super.dispose();
  }
}
