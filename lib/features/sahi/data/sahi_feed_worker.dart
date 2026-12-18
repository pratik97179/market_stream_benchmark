import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';

import '../../../generated/sahi_marketdata.pb.dart';
import '../domain/sahi_universe.dart';
import 'sahi_engine.dart';

/// Messages from the UI isolate to the worker.
abstract final class SahiWorkerCommand {
  /// Send the next delta as soon as there is something in it.
  static const String pull = 'pull';
  static const String close = 'close';

  /// Start or stop sending [SahiFrameSample]s for the Feed Inspector.
  static const String inspectOn = 'inspect-on';
  static const String inspectOff = 'inspect-off';
}

/// A copy of one raw frame, as the worker received it, for inspection.
/// Taken after the engine is done with the frame, outside its timed work.
class SahiFrameSample {
  const SahiFrameSample({required this.receiveMicros, required this.bytes});

  /// [Timeline.now] when the frame reached the worker.
  final int receiveMicros;
  final Uint8List bytes;
}

/// Startup parameters for [sahiFeedWorkerMain].
class SahiWorkerConfig {
  const SahiWorkerConfig({
    required this.uri,
    required this.engine,
    required this.load,
    required this.chartInstrumentId,
    required this.replyTo,
    this.inspect = false,
  });

  final String uri;
  final SahiEngineKind engine;
  final String load;
  final int chartInstrumentId;

  /// Receives: the worker's command [SendPort], then `'connected'`, then
  /// one [Int64List] delta per pull, and last a reason string (`'closed'`,
  /// `'closed by server'` or `'error: …'`) once the worker has cleaned up.
  /// While inspecting, [SahiFrameSample]s arrive in between.
  final SendPort replyTo;

  /// Start with inspection on.
  final bool inspect;
}

/// Most frames per second sent for inspection; the rest are not copied.
const int sahiInspectMaxFramesPerSecond = 20;

/// Background isolate entry point: owns the WebSocket, decodes every
/// Protobuf tick with the chosen engine, coalesces per instrument, and hands
/// the UI one delta per pull.
///
/// Every way out (a 'close' command, the socket closing, a socket error)
/// completes one stop signal, and one cleanup path runs after it: stop
/// frames, free the engine, close the command port and the socket, then
/// tell the UI why. The isolate exits once nothing is left open, and the
/// UI waits for that exit.
Future<void> sahiFeedWorkerMain(SahiWorkerConfig config) async {
  final replyTo = config.replyTo;
  final stop = Completer<String>();
  void requestStop(String reason) {
    if (!stop.isCompleted) stop.complete(reason);
  }

  SahiFeedEngine? engine;
  var uiWaiting = false;
  var inspect = config.inspect;
  var lastSampleMicros = 0;
  const sampleGapMicros = 1000000 ~/ sahiInspectMaxFramesPerSecond;

  void sendDeltaIfWaiting() {
    final e = engine;
    if (e == null || stop.isCompleted || !uiWaiting || !e.hasPending) return;
    uiWaiting = false;
    // Taking the delta (pack, and for Rust the copy out of native memory)
    // and sending it (the copy to the UI isolate) is worker time too. The
    // delta's header already holds when its frames were ingested; this time
    // is only known once the send returns, so it follows the delta as an
    // int and the UI adds it to that same delta. Nothing is carried into
    // the next delta, so the last delta of a run is fully counted.
    final watch = Stopwatch()..start();
    replyTo.send(e.takeDelta());
    replyTo.send(watch.elapsedMicroseconds);
  }

  // Listen before connecting, so a 'close' sent during the connect is seen.
  final commands = ReceivePort();
  commands.listen((command) {
    if (command == SahiWorkerCommand.pull) {
      uiWaiting = true;
      sendDeltaIfWaiting();
    } else if (command == SahiWorkerCommand.inspectOn) {
      inspect = true;
    } else if (command == SahiWorkerCommand.inspectOff) {
      inspect = false;
    } else if (command == SahiWorkerCommand.close) {
      requestStop('closed');
    }
  });
  replyTo.send(commands.sendPort);

  final connecting = WebSocket.connect(
    config.uri,
  ).timeout(const Duration(seconds: 12));
  final WebSocket socket;
  try {
    await Future.any([connecting, stop.future]);
  } catch (error) {
    commands.close();
    replyTo.send('error: $error');
    return;
  }
  if (stop.isCompleted) {
    // Closed while connecting: drop the socket if it still opens.
    connecting.then((s) => s.close(), onError: (Object _) {}).ignore();
    commands.close();
    replyTo.send(await stop.future);
    return;
  }
  socket = await connecting;

  final e = engine = SahiFeedEngine(
    config.engine,
    chartInstrumentId: config.chartInstrumentId,
  );

  final frames = socket.listen(
    (message) {
      if (message is! List<int>) return; // the Protobuf feed is binary
      final receive = Timeline.now;
      final watch = Stopwatch()..start();
      final frame = message is Uint8List
          ? message
          : Uint8List.fromList(message);
      e.ingest(frame, receiveMicros: receive);
      e.addBusy(watch.elapsedMicroseconds);
      if (inspect && receive - lastSampleMicros >= sampleGapMicros) {
        lastSampleMicros = receive;
        replyTo.send(SahiFrameSample(receiveMicros: receive, bytes: frame));
      }
      sendDeltaIfWaiting();
    },
    onDone: () => requestStop('closed by server'),
    onError: (Object error) => requestStop('error: $error'),
    cancelOnError: true,
  );

  // Subscribe like a broker app: one request per mode.
  final scenario = SahiScenario.forLoad(config.load);
  for (final (mode, ids) in [
    (Mode.MODE_DEPTH, scenario.depth),
    (Mode.MODE_QUOTE, scenario.quote),
    (Mode.MODE_LTP, scenario.ltp),
  ]) {
    socket.add(
      ClientMessage(
        subscribe: Subscribe(mode: mode, instrumentIds: ids.map(Int64.new)),
      ).writeToBuffer(),
    );
  }
  replyTo.send('connected');

  final reason = await stop.future;
  // Stop frames before freeing the engine: a frame delivered after dispose
  // would hand Rust a freed pointer. No event is delivered once cancel()
  // is called, so the engine is freed right away, before waiting on the
  // socket: the UI kills this isolate if it does not exit in time, and a
  // kill during a slow close handshake must not leak the native engine.
  final cancelled = frames.cancel();
  e.dispose();
  engine = null;
  commands.close();
  await cancelled;
  try {
    await socket.close().timeout(const Duration(seconds: 1));
  } catch (_) {
    // The socket is gone either way once the isolate exits.
  }
  replyTo.send(reason);
}
