import 'dart:ffi';
import 'dart:typed_data';

import '../../../generated/sahi_marketdata.pb.dart';
import 'sahi_delta.dart';
import 'sahi_engine_ffi.dart';

/// Which engine decodes and coalesces the feed on the worker isolate.
/// Both read the same Protobuf frames and emit the same [SahiDelta] layout.
enum SahiEngineKind {
  /// Dart: `package:protobuf` decode plus [SahiCoalescer].
  dart('Dart'),

  /// Rust over FFI: prost decode plus the Rust coalescer in rust/src/lib.rs.
  rust('Rust');

  const SahiEngineKind(this.label);

  final String label;
}

/// Decode-and-coalesce step of the feed worker. One instance per worker.
abstract interface class SahiFeedEngine {
  factory SahiFeedEngine(
    SahiEngineKind kind, {
    required int chartInstrumentId,
  }) => switch (kind) {
    SahiEngineKind.dart => DartFeedEngine(chartInstrumentId),
    SahiEngineKind.rust => RustFeedEngine(chartInstrumentId),
  };

  /// Decodes one frame and folds it in. Decode time covers everything
  /// between the frame's bytes in Dart and a decoded message, including the
  /// copy into native memory for Rust.
  void ingest(Uint8List frame, {required int receiveMicros});

  /// Adds worker time spent ingesting one frame. Taking and sending the
  /// delta is timed by the worker and added by the UI to the same delta.
  void addBusy(int micros);

  bool get hasPending;

  /// Packs everything since the last call into a new list.
  Int64List takeDelta();

  void dispose();
}

final class DartFeedEngine implements SahiFeedEngine {
  DartFeedEngine(int chartInstrumentId)
    : _coalescer = SahiCoalescer(chartInstrumentId: chartInstrumentId);

  final SahiCoalescer _coalescer;
  final Stopwatch _watch = Stopwatch()..start();

  @override
  void ingest(Uint8List frame, {required int receiveMicros}) {
    final start = _watch.elapsedMicroseconds;
    final ServerMessage message;
    try {
      message = ServerMessage.fromBuffer(frame);
    } catch (_) {
      _coalescer.recordError();
      return;
    }
    _coalescer.add(
      message,
      payloadBytes: frame.length,
      decodeMicros: _watch.elapsedMicroseconds - start,
      receiveMicros: receiveMicros,
    );
  }

  @override
  void addBusy(int micros) => _coalescer.addBusy(micros);

  @override
  bool get hasPending => _coalescer.hasPending;

  @override
  Int64List takeDelta() => _coalescer.takeDelta();

  @override
  void dispose() {}
}

final class RustFeedEngine implements SahiFeedEngine {
  RustFeedEngine(int chartInstrumentId)
    : _engine = rustEngineNew(_checkedAbi(chartInstrumentId));

  /// Refuses a bundled library built for other bindings before any other
  /// call: a mismatched signature is undefined behaviour, not an error.
  static int _checkedAbi(int chartInstrumentId) {
    final abi = sahiEngineAbiVersion();
    if (abi != sahiEngineExpectedAbi) {
      throw StateError(
        'Rust engine ABI $abi, bindings expect $sahiEngineExpectedAbi',
      );
    }
    return chartInstrumentId;
  }

  Pointer<RustEngine> _engine;
  final Stopwatch _watch = Stopwatch()..start();

  @override
  void ingest(Uint8List frame, {required int receiveMicros}) {
    final start = _watch.elapsedMicroseconds;
    final len = frame.length;
    rustEngineInput(_engine, len).asTypedList(len).setAll(0, frame);
    if (rustEngineDecode(_engine, len) == 0) {
      rustEngineRecordError(_engine);
      return;
    }
    rustEngineApply(
      _engine,
      len,
      _watch.elapsedMicroseconds - start,
      receiveMicros,
    );
  }

  @override
  void addBusy(int micros) => rustEngineAddBusy(_engine, micros);

  @override
  bool get hasPending => rustEngineHasPending(_engine) != 0;

  @override
  Int64List takeDelta() {
    final len = rustEngineTakeDelta(_engine);
    // Copy out: the native buffer is reused by the next take.
    return Int64List.fromList(rustEngineDelta(_engine).asTypedList(len));
  }

  @override
  void dispose() {
    if (_engine == nullptr) return;
    rustEngineFree(_engine);
    _engine = nullptr;
  }
}
