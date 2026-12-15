import 'dart:ffi';

// Bindings to the Rust engine in rust/src/lib.rs. The library is built and
// bundled by hook/build.dart under this file's asset id, so @Native resolves
// without an explicit assetId. Every call is a short, callback-free leaf.

/// FFI version of the bundled Rust engine.
@Native<Uint32 Function()>(symbol: 'sahi_engine_abi_version', isLeaf: true)
external int sahiEngineAbiVersion();

/// The ABI this binding file was written against.
const int sahiEngineExpectedAbi = 2;

/// Opaque Rust `Engine`.
final class RustEngine extends Opaque {}

@Native<Pointer<RustEngine> Function(Int64)>(
  symbol: 'sahi_engine_new',
  isLeaf: true,
)
external Pointer<RustEngine> rustEngineNew(int chartInstrumentId);

@Native<Void Function(Pointer<RustEngine>)>(
  symbol: 'sahi_engine_free',
  isLeaf: true,
)
external void rustEngineFree(Pointer<RustEngine> engine);

@Native<Pointer<Uint8> Function(Pointer<RustEngine>, Size)>(
  symbol: 'sahi_engine_input',
  isLeaf: true,
)
external Pointer<Uint8> rustEngineInput(Pointer<RustEngine> engine, int len);

@Native<Uint8 Function(Pointer<RustEngine>, Size)>(
  symbol: 'sahi_engine_decode',
  isLeaf: true,
)
external int rustEngineDecode(Pointer<RustEngine> engine, int len);

@Native<Void Function(Pointer<RustEngine>, Int64, Int64, Int64)>(
  symbol: 'sahi_engine_apply',
  isLeaf: true,
)
external void rustEngineApply(
  Pointer<RustEngine> engine,
  int payloadBytes,
  int decodeMicros,
  int receiveMicros,
);

@Native<Void Function(Pointer<RustEngine>)>(
  symbol: 'sahi_engine_record_error',
  isLeaf: true,
)
external void rustEngineRecordError(Pointer<RustEngine> engine);

@Native<Void Function(Pointer<RustEngine>, Int64)>(
  symbol: 'sahi_engine_add_busy',
  isLeaf: true,
)
external void rustEngineAddBusy(Pointer<RustEngine> engine, int micros);

@Native<Uint8 Function(Pointer<RustEngine>)>(
  symbol: 'sahi_engine_has_pending',
  isLeaf: true,
)
external int rustEngineHasPending(Pointer<RustEngine> engine);

@Native<Size Function(Pointer<RustEngine>)>(
  symbol: 'sahi_engine_take_delta',
  isLeaf: true,
)
external int rustEngineTakeDelta(Pointer<RustEngine> engine);

@Native<Pointer<Int64> Function(Pointer<RustEngine>)>(
  symbol: 'sahi_engine_delta',
  isLeaf: true,
)
external Pointer<Int64> rustEngineDelta(Pointer<RustEngine> engine);
