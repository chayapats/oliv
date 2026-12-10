//! On-device dictation for the desktop client: VISAI OpenSpeech (PyThaiNLP's
//! int8 export) decoded on the CPU by `oliv-openspeech`, then OLIV's text
//! pipeline (`oliv-text`), the same two crates the Mac app runs.
//!
//! Nothing here touches a microphone, a window or the clipboard, so this
//! crate builds and is tested on any host. The `oliv` binary adds those.
//!
//! - [`models`]: which model files, where they are kept, fetching and checking them
//! - [`runtime`]: where the ONNX Runtime library is and whether it is the pinned one
//! - [`telemetry`]: ONNX Runtime's usage telemetry, switched off before it starts
//! - [`engine`]: the loaded model
//! - [`dictate`]: audio to finished text
//! - [`cleanup`]: an optional language model for the cleanup step, on this computer
//! - [`wav`]: reading a WAV file for `oliv transcribe`
//! - [`threads`], [`memory`]: how many threads a run gets, how much memory it took

pub mod cleanup;
pub mod dictate;
pub mod engine;
pub mod memory;
pub mod models;
pub mod runtime;
pub mod telemetry;
pub mod threads;
pub mod wav;

/// The audio the engine takes: mono, this many samples a second.
pub const SAMPLE_RATE: u32 = 16_000;
