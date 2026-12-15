//! Rust market-data engine, loaded by the app through Dart FFI.

/// Version of the FFI surface. Bump it whenever an exported function changes,
/// so the Dart side can tell which engine build it loaded.
#[unsafe(no_mangle)]
pub extern "C" fn sahi_engine_abi_version() -> u32 {
    1
}
