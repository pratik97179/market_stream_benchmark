import 'dart:ffi';

// Bindings to the Rust engine in rust/src/lib.rs. The library is built and
// bundled by hook/build.dart under this file's asset id, so @Native resolves
// without an explicit assetId.

/// FFI version of the bundled Rust engine.
@Native<Uint32 Function()>(symbol: 'sahi_engine_abi_version', isLeaf: true)
external int sahiEngineAbiVersion();
