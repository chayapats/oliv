//! ONNX Runtime's usage telemetry, switched off before the library starts.
//!
//! Microsoft's ONNX Runtime 1.32.0 builds for macOS and Linux keep a store
//! for Microsoft's event collector unless told not to: a device id and
//! queued usage events (computer model, operating system, processor, the
//! execution providers loaded) under `Microsoft/DeveloperTools/.onnxruntime/`
//! in the user's folders. The C API's `DisableTelemetryEvents`, which
//! `oliv-openspeech` calls, comes too late to stop that; [`SWITCH`] set to `1`
//! in the process environment when the library starts does (no file is
//! written). The library also keeps quiet by itself when it sees a CI
//! service's variables (`CI`, `GITHUB_ACTIONS`, ...), which is why tests that
//! check the switch clear those.
//!
//! The Windows builds keep no such store. They write events to Windows' event
//! tracing (ETW) instead, one of them while the library starts (version,
//! processor, memory size, marked as Windows diagnostic data), before
//! `DisableTelemetryEvents` can run; [`SWITCH`] does not reach them. The only
//! thing that keeps that event-tracing provider from registering at all is
//! [`QUIET`], which ONNX Runtime's own test harness sets (an internal signal:
//! in 1.32.0 it is read by the telemetry code alone). OLIV sets it as well,
//! and CI checks on every run that a dictation writes no event there.
//!
//! Nothing about a dictation is to leave the computer, so the client sets both
//! first thing in `main`, and [`crate::engine`] refuses to load the library
//! without them.

/// The variable ONNX Runtime's macOS and Linux builds read when they start.
pub const SWITCH: &str = "ORT_DISABLE_TELEMETRY";

/// The variable that keeps ONNX Runtime's Windows event-tracing provider from
/// registering.
pub const QUIET: &str = "ORT_RUNNING_UNIT_TESTS";

/// Set [`SWITCH`] and [`QUIET`] for this process (and any program it starts).
///
/// # Safety
///
/// Call it first thing in `main`, while no other thread exists: changing the
/// environment races with another thread reading it.
pub unsafe fn switch_off() {
    for name in [SWITCH, QUIET] {
        // SAFETY: the caller guarantees that this is the only thread.
        unsafe { std::env::set_var(name, "1") };
    }
}

/// Whether [`SWITCH`] and [`QUIET`] are set to `1`, so the library keeps and
/// writes nothing.
pub fn switched_off() -> bool {
    [SWITCH, QUIET]
        .iter()
        .all(|name| std::env::var_os(name).is_some_and(|value| value == "1"))
}
