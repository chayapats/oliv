//! ONNX Runtime's usage telemetry, switched off before the library starts.
//!
//! Microsoft's ONNX Runtime 1.32.0 builds for macOS and Linux keep a store
//! for Microsoft's event collector unless told not to: a device id and
//! queued usage events (computer model, operating system, processor, the
//! execution providers loaded) under `Microsoft/DeveloperTools/.onnxruntime/`
//! in the user's folders. The C API's `DisableTelemetryEvents`, which
//! `oliv-openspeech` calls, comes too late to stop that; the variable
//! [`SWITCH`] set to `1` in the process environment when the library starts
//! does (no file is written). The Windows builds contain no such store; they
//! report through Windows' own event tracing, which `DisableTelemetryEvents`
//! governs. Nothing about a dictation is to leave the computer, so the client
//! sets the switch first thing in `main`, and [`crate::engine`] refuses to
//! load the library without it.

/// The variable ONNX Runtime reads when it starts.
pub const SWITCH: &str = "ORT_DISABLE_TELEMETRY";

/// Set [`SWITCH`] for this process (and any program it starts).
///
/// # Safety
///
/// Call it first thing in `main`, while no other thread exists: changing the
/// environment races with another thread reading it.
pub unsafe fn switch_off() {
    // SAFETY: the caller guarantees that this is the only thread.
    unsafe { std::env::set_var(SWITCH, "1") };
}

/// Whether [`SWITCH`] is set to `1`, so the library keeps nothing.
pub fn switched_off() -> bool {
    std::env::var_os(SWITCH).is_some_and(|value| value == "1")
}
