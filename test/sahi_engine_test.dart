import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_delta.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_engine.dart';
import 'package:market_stream_benchmark/features/sahi/data/sahi_engine_ffi.dart';
import 'package:market_stream_benchmark/features/sahi/domain/sahi_store.dart';
import 'package:market_stream_benchmark/features/sahi/domain/sahi_universe.dart';
import 'package:market_stream_benchmark/generated/sahi_marketdata.pb.dart';

import '../tool/src/sahi_feed.dart';

/// The delta minus what legitimately differs between engines: worker busy
/// time and the decode time values (their count must still match).
List<int> _comparable(Int64List d) => [
  for (var i = 0; i < SahiDelta.headerLength; i++)
    if (i != SahiDelta.hWorkerBusyMicros) d[i],
  ...d.skip(SahiDelta.headerLength + d[SahiDelta.hDecodeSamples]),
];

void main() {
  test('Rust engine is bundled at the ABI the bindings expect', () {
    expect(sahiEngineAbiVersion(), sahiEngineExpectedAbi);
  });

  test('Rust and Dart engines emit identical deltas for the same feed', () {
    final generator = SahiTickGenerator(
      SahiScenario.heavy().modes,
      ticksPerSecond: 4000,
    );
    final chartId = SahiStore().chartInstrumentId;
    final dart = SahiFeedEngine(
      SahiEngineKind.dart,
      chartInstrumentId: chartId,
    );
    final rust = SahiFeedEngine(
      SahiEngineKind.rust,
      chartInstrumentId: chartId,
    );
    addTearDown(rust.dispose);

    var deltas = 0;
    var ticks = 0;
    for (var i = 0; i < 20000; i++) {
      final frame = generator.next().writeToBuffer();
      dart.ingest(frame, receiveMicros: i);
      rust.ingest(frame, receiveMicros: i);
      if (i % 97 == 0 || i % 61 == 0) {
        final a = dart.takeDelta();
        final b = rust.takeDelta();
        expect(_comparable(b), _comparable(a), reason: 'delta $deltas');
        ticks += a[SahiDelta.hTicks];
        deltas++;
      }
    }
    expect(_comparable(rust.takeDelta()), _comparable(dart.takeDelta()));
    expect(deltas, greaterThan(100));
    expect(ticks, greaterThan(19000));
  });

  test('both engines count stream errors and reject garbage the same', () {
    for (final kind in SahiEngineKind.values) {
      final engine = SahiFeedEngine(kind, chartInstrumentId: 1);
      engine
        ..ingest(
          ServerMessage(
            error: StreamError(code: 'x', message: 'y'),
          ).writeToBuffer(),
          receiveMicros: 0,
        )
        ..ingest(Uint8List.fromList([0xff, 0xff, 0xff]), receiveMicros: 0);
      final d = engine.takeDelta();
      expect(d[SahiDelta.hDecodeErrors], 1, reason: kind.name);
      expect(d[SahiDelta.hStreamErrors], 1, reason: kind.name);
      expect(d[SahiDelta.hTicks], 0, reason: kind.name);
      engine.dispose();
    }
  });
}
