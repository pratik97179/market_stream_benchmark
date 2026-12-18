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

  /// Complete worker time for this delta: ingesting its frames (copy in,
  /// decode, coalesce) plus taking it (pack, Rust's copy out) and sending
  /// it to the UI isolate. Idle time between messages is not counted.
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

  /// The worker that owns the feed now; null while disconnected.
  _WorkerSession? _session;

  /// Workers being stopped. A new connection starts only after all of them
  /// have exited.
  final Set<Future<void>> _stopping = {};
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
    // Start only once no worker is left: a concurrent connect may have
    // started one while this one waited.
    do {
      await disconnect();
    } while (_session != null || _stopping.isNotEmpty);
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

    final session = _WorkerSession(ReceivePort());
    _session = session;
    session.replies.listen((message) => _onWorkerMessage(session, message));

    final spawning = Isolate.spawn(
      sahiFeedWorkerMain,
      SahiWorkerConfig(
        uri: uri.toString(),
        engine: engine,
        load: load.name,
        chartInstrumentId: store.chartInstrumentId,
        replyTo: session.replies.sendPort,
        inspect: inspect,
      ),
      onError: session.replies.sendPort,
      onExit: session.replies.sendPort,
      debugName: 'sahi-feed-worker',
    );
    session.spawning = spawning.then<Isolate?>(
      (isolate) => isolate,
      onError: (Object _) => null,
    );
    try {
      await spawning;
    } catch (error) {
      await _stop(session, 'spawn failed: $error');
      rethrow;
    }
    // A newer connect or a disconnect ran while this worker was spawning;
    // that call stops it.
    if (generation != _generation) throw StateError('Connection superseded');

    try {
      await session.connected.future.timeout(const Duration(seconds: 15));
    } catch (error) {
      // Stop this worker only. An overtaken connect must not close the
      // connection that replaced it.
      await _stop(session, '$error');
      rethrow;
    }
    print(
      '[SahiWorker] Subscribed: ${SahiScenario.forLoad(load.name).description}',
    );
  }

  /// Handles one message from [session]'s worker or from the runtime.
  void _onWorkerMessage(_WorkerSession session, Object? message) {
    if (message == null) {
      // onExit: the isolate is gone. Unless it was asked to stop, it died
      // on its own; clear it so no stale state stays behind.
      if (!session.exited.isCompleted) session.exited.complete();
      if (session.stopped == null) _stop(session, 'worker exited');
      return;
    }
    if (message is SendPort) {
      session.commands = message;
      if (session.closeRequested) message.send(SahiWorkerCommand.close);
      return;
    }
    final current = identical(_session, session) && !_disposed;
    if (message is Int64List) {
      // Held until the worker's send time for it arrives, right after.
      session.pendingDelta = message;
    } else if (message is int) {
      final delta = session.pendingDelta;
      session.pendingDelta = null;
      if (current && delta != null) _onDelta(session, delta, message);
    } else if (message is SahiFrameSample) {
      if (current) _onFrame?.call(message);
    } else if (message == 'connected') {
      if (!current) return;
      _setConnected(true);
      if (!session.connected.isCompleted) session.connected.complete();
      _pull(session);
    } else if (message is String || message is List) {
      // A String is the worker's last message: why it stopped, sent after
      // it cleaned up. A List is an uncaught error ([error, stack]) sent by
      // the runtime through onError.
      final reason = message is List
          ? 'worker error: ${message.first}'
          : '$message';
      if (current) print('[SahiWorker] $reason');
      _stop(session, reason);
    }
  }

  /// Stops [session]'s worker and waits until its isolate has exited:
  /// asks it to close (it frees its engine, socket and ports), and kills it
  /// if it has not exited within a few seconds. Safe to call more than
  /// once; every call returns the same future.
  Future<void> _stop(_WorkerSession session, String reason) {
    final stopped = session.stopped ??= () async {
      if (identical(_session, session)) {
        _session = null;
        _pullTimer?.cancel();
        _pullTimer = null;
        _setConnected(false);
      }
      if (!session.connected.isCompleted) {
        session.connected.completeError(StateError(reason));
      }
      final isolate = await session.spawning;
      if (isolate != null) {
        session.closeRequested = true;
        session.commands?.send(SahiWorkerCommand.close);
        try {
          await session.exited.future.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          print('[SahiWorker] not exiting, killing it');
          isolate.kill(priority: Isolate.immediate);
          try {
            await session.exited.future.timeout(const Duration(seconds: 1));
          } on TimeoutException {
            // Killed all the same; its exit message is no longer needed.
          }
        }
      }
      session.replies.close();
    }();
    _stopping.add(stopped);
    stopped.whenComplete(() => _stopping.remove(stopped));
    return stopped;
  }

  /// Turns raw-frame sampling on or off for the open connection.
  void setInspect(bool on) => _session?.commands?.send(
    on ? SahiWorkerCommand.inspectOn : SahiWorkerCommand.inspectOff,
  );

  /// Asks [session]'s worker for the next delta, if it still owns the feed.
  void _pull(_WorkerSession session) {
    if (_disposed || !identical(_session, session)) return;
    session.commands?.send(SahiWorkerCommand.pull);
  }

  /// [sendMicros] is the worker's time to take and send [delta].
  void _onDelta(_WorkerSession session, Int64List delta, int sendMicros) {
    final applyWatch = Stopwatch()..start();
    try {
      store.applyDelta(delta);
    } on FormatException catch (error) {
      // A malformed delta means the worker is broken: stop it and report
      // the feed as down instead of stalling while 'connected'.
      print('[SahiWorker] bad delta: ${error.message}');
      _stop(session, 'bad delta: ${error.message}');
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
          workerBusyMicros: delta[SahiDelta.hWorkerBusyMicros] + sendMicros,
          stalenessMicros: Timeline.now - delta[SahiDelta.hOldestReceiveMicros],
          applyMicros: applyWatch.elapsedMicroseconds,
        ),
      );
    }

    if (notifyUi) {
      // Render this delta, then ask for the next one: at most one delta
      // per displayed frame, however fast ticks arrive.
      _scheduleFlush();
      SchedulerBinding.instance.addPostFrameCallback((_) => _pull(session));
    } else {
      // UI frozen (decode-only runs): keep collecting stats without frames.
      _pullTimer = Timer(
        const Duration(milliseconds: 100),
        () => _pull(session),
      );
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

  /// Stops the worker and returns once every worker of this controller
  /// has exited.
  Future<void> disconnect() async {
    _generation++;
    final session = _session;
    if (session != null) _stop(session, 'Disconnected');
    _setConnected(false);
    await Future.wait(List.of(_stopping));
  }

  Future<void> dispose() async {
    await disconnect();
    _disposed = true;
    await _connectionUpdates.close();
  }
}

/// One worker isolate and the ports that talk to it.
class _WorkerSession {
  _WorkerSession(this.replies) {
    // connect awaits this; an error with nobody listening must not surface
    // as an unhandled error.
    connected.future.ignore();
  }

  final ReceivePort replies;

  /// The spawned isolate; null if spawning failed.
  late final Future<Isolate?> spawning;
  SendPort? commands;

  /// The last delta received, waiting for its send time.
  Int64List? pendingDelta;

  /// Set when a close was requested before the worker's command port
  /// arrived; it is sent as soon as the port does.
  bool closeRequested = false;
  final Completer<void> connected = Completer<void>();
  final Completer<void> exited = Completer<void>();

  /// Set by the first stop; later stops return it.
  Future<void>? stopped;
}
