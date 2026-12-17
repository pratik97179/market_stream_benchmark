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

  /// Receives: the worker's command [SendPort], then `'connected'` or an
  /// error string, then one [Int64List] delta per pull, then `'closed'`.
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
Future<void> sahiFeedWorkerMain(SahiWorkerConfig config) async {
  final commands = ReceivePort();
  final replyTo = config.replyTo..send(commands.sendPort);

  final WebSocket socket;
  try {
    socket = await WebSocket.connect(config.uri)
        .timeout(const Duration(seconds: 12));
  } catch (error) {
    replyTo.send('error: $error');
    commands.close();
    return;
  }

  final engine = SahiFeedEngine(
    config.engine,
    chartInstrumentId: config.chartInstrumentId,
  );
  var uiWaiting = false;
  var inspect = config.inspect;
  var lastSampleMicros = 0;
  const sampleGapMicros = 1000000 ~/ sahiInspectMaxFramesPerSecond;

  void sendDeltaIfWaiting() {
    if (!uiWaiting || !engine.hasPending) return;
    uiWaiting = false;
    final watch = Stopwatch()..start();
    replyTo.send(engine.takeDelta());
    // Packing and sending the delta is worker time too. It is counted into
    // the next delta, so per-tick worker time covers it for both engines.
    engine.addBusy(watch.elapsedMicroseconds);
  }

  final frames = socket.listen(
    (message) {
      if (message is! List<int>) return; // the Protobuf feed is binary
      final receive = Timeline.now;
      final watch = Stopwatch()..start();
      final frame = message is Uint8List
          ? message
          : Uint8List.fromList(message);
      engine.ingest(frame, receiveMicros: receive);
      engine.addBusy(watch.elapsedMicroseconds);
      if (inspect && receive - lastSampleMicros >= sampleGapMicros) {
        lastSampleMicros = receive;
        replyTo.send(SahiFrameSample(receiveMicros: receive, bytes: frame));
      }
      sendDeltaIfWaiting();
    },
    onDone: () => replyTo.send('closed'),
    onError: (Object error) => replyTo.send('error: $error'),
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

  await for (final command in commands) {
    if (command == SahiWorkerCommand.pull) {
      uiWaiting = true;
      sendDeltaIfWaiting();
    } else if (command == SahiWorkerCommand.inspectOn) {
      inspect = true;
    } else if (command == SahiWorkerCommand.inspectOff) {
      inspect = false;
    } else if (command == SahiWorkerCommand.close) {
      break;
    }
  }
  // Stop frames before freeing the engine: a frame delivered after dispose
  // would hand Rust a freed pointer. No event is delivered once cancel()
  // is called, so the engine is freed right away, before waiting on the
  // socket: the UI kills this isolate 500 ms after 'close', and a kill
  // during a slow close handshake must not leak the native engine.
  final cancelled = frames.cancel();
  engine.dispose();
  commands.close();
  await cancelled;
  await socket.close();
}
