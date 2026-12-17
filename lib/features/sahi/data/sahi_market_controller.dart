import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../../app/server_address.dart';
import '../domain/sahi_store.dart';
import '../domain/sahi_universe.dart';
import 'sahi_delta.dart';
import 'sahi_engine.dart';
import 'sahi_feed_worker.dart';

/// Subscriber load, as the feed server knows it.
enum SahiLoad { normal, heavy }

/// What one delta from the worker carried.
class SahiDeltaMetrics {
  const SahiDeltaMetrics({
    required this.ticks,
    required this.payloadBytes,
    required this.decodeSamples,
    required this.workerBusyMicros,
    required this.stalenessMicros,
    required this.applyMicros,
  });

  final int ticks;
  final int payloadBytes;

  /// Decode time per tick, in µs.
  final Int64List decodeSamples;

  /// Worker time for these ticks: decode, coalesce and bookkeeping.
  final int workerBusyMicros;

  /// Age of the oldest tick in the delta when the UI applied it.
  final int stalenessMicros;
  final int applyMicros;
}

/// Drives the Sahi-style feed: a background isolate owns the socket,
/// decodes and coalesces every Protobuf tick with the chosen engine, and
/// the UI applies one compact delta per frame to [store].
class SahiMarketController {
  SahiMarketController({SahiStore? store}) : store = store ?? SahiStore();

  final SahiStore store;

  Isolate? _worker;
  ReceivePort? _workerReplies;
  SendPort? _workerCommands;
  Timer? _pullTimer;

  /// Bumped by every [connect] and [disconnect], so a connect that was
  /// overtaken can tell it no longer owns the controller.
  int _generation = 0;

  final StreamController<bool> _connectionUpdates =
      StreamController<bool>.broadcast();
  bool _connected = false;
  bool _disposed = false;
  bool _flushScheduled = false;
  void Function(SahiDeltaMetrics metrics)? _onMetrics;
  void Function(int decodeErrors, int streamErrors)? _onErrors;
  void Function(SahiFrameSample sample)? _onFrame;

  Stream<bool> get connectionUpdates => _connectionUpdates.stream;
  bool get connected => _connected;

  /// The engine of the current or last connection.
  SahiEngineKind? engine;

  /// Feed URI and subscription load of the current or last connection.
  Uri? uri;
  SahiLoad? load;

  /// When the current connection subscribed; null while disconnected.
  DateTime? connectedAt;

  /// When false, deltas are still applied and measured but the UI is not
  /// notified and frames are not requested (decode-only will run).
  bool notifyUi = true;

  void flushUi() => store.flush();

  Future<void> connect({
    required ServerAddress server,
    required SahiEngineKind engine,
    SahiLoad load = SahiLoad.normal,
    void Function(SahiDeltaMetrics metrics)? onMetrics,
    void Function(int decodeErrors, int streamErrors)? onErrors,
    void Function(SahiFrameSample sample)? onFrame,
    bool inspect = false,
  }) async {
    await disconnect();
    final generation = ++_generation;
    store.reset();
    this.engine = engine;
    this.load = load;
    _onMetrics = onMetrics;
    _onErrors = onErrors;
    _onFrame = onFrame;

    final uri = server.websocketUri(
      '/sahi/protobuf',
      query: load == SahiLoad.normal ? null : {'load': load.name},
    );
    this.uri = uri;
    print('[SahiWorker] ${engine.label} engine, connecting to $uri');

    final replies = ReceivePort();
    _workerReplies = replies;
    final connected = Completer<void>();

    replies.listen((message) {
      if (_disposed || !identical(_workerReplies, replies)) return;
      if (message is Int64List) {
        _onDelta(message);
      } else if (message is SahiFrameSample) {
        _onFrame?.call(message);
      } else if (message is SendPort) {
        _workerCommands = message;
      } else if (message == 'connected') {
        _setConnected(true);
        if (!connected.isCompleted) connected.complete();
        _pull();
      } else if (message is String || message is List || message == null) {
        // A String is the worker's own error or 'closed'. A List is an
        // uncaught error ([error, stack]) and null is the isolate exiting,
        // both sent by the runtime through onError and onExit.
        final reason = message is List
            ? 'worker error: ${message.first}'
            : message ?? 'worker exited';
        print('[SahiWorker] $reason');
        _setConnected(false);
        if (!connected.isCompleted) {
          connected.completeError(StateError('$reason'));
        }
      }
    });

    final worker = await Isolate.spawn(
      sahiFeedWorkerMain,
      SahiWorkerConfig(
        uri: uri.toString(),
        engine: engine,
        load: load.name,
        chartInstrumentId: store.chartInstrumentId,
        replyTo: replies.sendPort,
        inspect: inspect,
      ),
      onError: replies.sendPort,
      onExit: replies.sendPort,
      debugName: 'sahi-feed-worker',
    );
    if (generation != _generation) {
      // A newer connect or a disconnect ran while this worker was spawning:
      // nothing else holds it, so stop it here.
      replies.close();
      worker.kill();
      throw StateError('Connection superseded');
    }
    _worker = worker;

    try {
      await connected.future.timeout(const Duration(seconds: 15));
    } catch (_) {
      // Tear down only if this connection is still the current one; an
      // overtaken connect must not close the connection that replaced it.
      if (generation == _generation) {
        await disconnect();
      } else {
        replies.close();
      }
      rethrow;
    }
    print(
      '[SahiWorker] Subscribed: ${SahiScenario.forLoad(load.name).description}',
    );
  }

  /// Turns raw-frame sampling on or off for the open connection.
  void setInspect(bool on) => _workerCommands?.send(
    on ? SahiWorkerCommand.inspectOn : SahiWorkerCommand.inspectOff,
  );

  void _pull() {
    if (_disposed) return;
    _workerCommands?.send(SahiWorkerCommand.pull);
  }

  void _onDelta(Int64List delta) {
    final applyWatch = Stopwatch()..start();
    try {
      store.applyDelta(delta);
    } on FormatException catch (error) {
      // A malformed delta means the worker is broken: stop pulling and
      // report the feed as down instead of stalling while 'connected'.
      print('[SahiWorker] bad delta: ${error.message}');
      _setConnected(false);
      return;
    }
    applyWatch.stop();

    final decodeErrors = delta[SahiDelta.hDecodeErrors];
    final streamErrors = delta[SahiDelta.hStreamErrors];
    if (decodeErrors > 0 || streamErrors > 0) {
      _onErrors?.call(decodeErrors, streamErrors);
    }
    final ticks = delta[SahiDelta.hTicks];
    if (ticks > 0) {
      _onMetrics?.call(
        SahiDeltaMetrics(
          ticks: ticks,
          payloadBytes: delta[SahiDelta.hPayloadBytes],
          decodeSamples: Int64List.sublistView(
            delta,
            SahiDelta.headerLength,
            SahiDelta.headerLength + delta[SahiDelta.hDecodeSamples],
          ),
          workerBusyMicros: delta[SahiDelta.hWorkerBusyMicros],
          stalenessMicros: Timeline.now - delta[SahiDelta.hOldestReceiveMicros],
          applyMicros: applyWatch.elapsedMicroseconds,
        ),
      );
    }

    if (notifyUi) {
      // Render this delta, then ask for the next one: at most one delta
      // per displayed frame, however fast ticks arrive.
      _scheduleFlush();
      SchedulerBinding.instance.addPostFrameCallback((_) => _pull());
    } else {
      // UI frozen (decode-only runs): keep collecting stats without frames.
      _pullTimer = Timer(const Duration(milliseconds: 100), _pull);
    }
  }

  /// Notify the UI once per display frame, at its start, with everything
  /// applied so far.
  void _scheduleFlush() {
    if (_flushScheduled) return;
    _flushScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _flushScheduled = false;
      if (notifyUi && !_disposed) store.flush();
    });
  }

  void _setConnected(bool connected) {
    if (_connected == connected || _disposed) return;
    _connected = connected;
    connectedAt = connected ? DateTime.now() : null;
    _connectionUpdates.add(connected);
  }

  Future<void> disconnect() async {
    _generation++;
    _pullTimer?.cancel();
    _pullTimer = null;
    _workerCommands?.send(SahiWorkerCommand.close);
    _workerCommands = null;
    _workerReplies?.close();
    _workerReplies = null;
    // The worker closes its socket on 'close'; kill it shortly after in
    // case the close handshake stalls.
    final worker = _worker;
    _worker = null;
    if (worker != null) {
      Timer(const Duration(milliseconds: 500), worker.kill);
    }
    _setConnected(false);
  }

  Future<void> dispose() async {
    await disconnect();
    _disposed = true;
    await _connectionUpdates.close();
  }
}
