import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_stream_benchmark/features/sahi/data/runtime_probe.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_engine.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_feed_worker.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_frame_log.dart';
import 'package:market_stream_benchmark/features/sahi/domain/sahi_universe.dart';
import 'package:market_stream_benchmark/generated/sahi_marketdata.pb.dart';

import '../tool/src/server.dart';

void main() {
  test('hex dump shows offset, hex and ASCII', () {
    final dump = formatHexDump(Uint8List.fromList([...'ABC'.codeUnits, 0]));
    expect(dump, startsWith('0000  41 42 43 00 '));
    expect(dump, endsWith(' ABC.'));
    expect(formatHexDump(Uint8List(17)).split('\n'), hasLength(2));
  });

  test('frame log decodes samples, counts types and keeps the newest', () {
    final log = SahiFrameLog();
    final tick = ServerMessage(
      ltpTick: LtpTick(
        instrumentId: Int64(35001),
        lastTradePrice: Int64(2435000),
        lastTradeTime: Int64(1700000000000),
      ),
    ).writeToBuffer();
    log.add(SahiFrameSample(receiveMicros: 1, bytes: tick));
    log.add(
      SahiFrameSample(receiveMicros: 2, bytes: Uint8List.fromList([0xff])),
    );

    expect(log.entries.first.typeName, 'ltp');
    expect(log.entries.first.instrumentId, 35001);
    expect(log.entries.first.lastTradeTimeMillis, 1700000000000);
    expect(
      (log.entries.first.decoded! as Map)['ltpTick']['lastTradePrice'],
      '2435000',
    );
    expect(log.entries.last.typeName, 'invalid');
    expect(log.typeCounts, {'ltp': 1, 'invalid': 1});

    for (var i = 0; i < SahiFrameLog.capacity; i++) {
      log.add(SahiFrameSample(receiveMicros: 3, bytes: tick));
    }
    expect(log.entries, hasLength(SahiFrameLog.capacity));
    expect(log.entries.last.seq, SahiFrameLog.capacity + 1);
    log.dispose();
  });

  test('process CPU time is readable and grows with work', () {
    final before = processCpuMicros();
    expect(before, isNotNull);
    final watch = Stopwatch()..start();
    var x = 0;
    while (watch.elapsedMilliseconds < 50) {
      x = (x * 31 + 7) & 0xffff;
    }
    expect(x, isNonNegative);
    expect(processCpuMicros()! - before!, greaterThan(20000));
  });

  test(
    'worker samples raw frames only while inspecting, rate-capped',
    () async {
      serverLog = (_) {};
      final server = await startFeedServer(port: 0, onResults: (_) {});
      addTearDown(() => server.close(force: true));

      final replies = ReceivePort();
      final samples = <SahiFrameSample>[];
      final commands = Completer<SendPort>();
      final connected = Completer<void>();
      replies.listen((m) {
        if (m is SendPort) commands.complete(m);
        if (m == 'connected') connected.complete();
        if (m is SahiFrameSample) samples.add(m);
      });
      addTearDown(replies.close);

      await Isolate.spawn(
        sahiFeedWorkerMain,
        SahiWorkerConfig(
          uri: 'ws://127.0.0.1:${server.port}/sahi/protobuf',
          engine: SahiEngineKind.dart,
          load: 'normal',
          chartInstrumentId: SahiUniverse().niftyFuture.id,
          replyTo: replies.sendPort,
          inspect: true,
        ),
      );
      final worker = await commands.future;
      await connected.future;
      await Future<void>.delayed(const Duration(milliseconds: 1000));

      final inOneSecond = samples.length;
      expect(inOneSecond, greaterThan(5));
      expect(inOneSecond, lessThanOrEqualTo(sahiInspectMaxFramesPerSecond + 1));
      for (final s in samples) {
        expect(() => ServerMessage.fromBuffer(s.bytes), returnsNormally);
      }

      worker.send(SahiWorkerCommand.inspectOff);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final afterOff = samples.length;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(samples.length, afterOff);

      worker.send(SahiWorkerCommand.close);
    },
  );
}
