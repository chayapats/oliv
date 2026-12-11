//! The loaded speech model: VISAI OpenSpeech int8 decoded on the CPU, with
//! the settings the Mac app uses (greedy, the model picks the language,
//! punctuation and capitals on, numbers as spoken).

use std::path::PathBuf;
use std::time::Instant;

use crate::models::Store;
use crate::{runtime, telemetry};

/// Why the engine did not start, so the client can say what to do about it.
#[derive(Clone, Debug, PartialEq)]
pub enum LoadError {
    /// Model files are not all downloaded (bytes still to fetch).
    ModelMissing(u64),
    /// No ONNX Runtime library where it is looked for.
    RuntimeMissing(PathBuf),
    /// The library is there and did not load.
    Runtime(String),
    /// The model files did not load.
    Model(String),
    /// ONNX Runtime's usage telemetry was not switched off before the library
    /// would start ([`telemetry::switch_off`] was not called).
    Telemetry,
}

impl std::fmt::Display for LoadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            LoadError::ModelMissing(bytes) => write!(
                f,
                "the speech model is not downloaded ({} MB to fetch): run `oliv models download`",
                bytes.div_ceil(1_000_000)
            ),
            LoadError::RuntimeMissing(path) => write!(
                f,
                "ONNX Runtime {} is not installed: {} is missing (the installer puts it beside oliv)",
                runtime::VERSION,
                path.display()
            ),
            LoadError::Runtime(why) => {
                write!(f, "{why}. {}, then start oliv again", runtime::load_hint())
            }
            LoadError::Model(why) => write!(f, "{why}. Check the files with `oliv models verify`"),
            LoadError::Telemetry => write!(
                f,
                "ONNX Runtime is not loaded: its usage telemetry would not be switched off ({}=1 and {}=1 were not set when the program started)",
                telemetry::SWITCH,
                telemetry::QUIET
            ),
        }
    }
}

pub struct Engine {
    inner: oliv_openspeech::Engine,
    pub threads: usize,
    pub load_seconds: f64,
}

/// Load ONNX Runtime itself, without a model: once per process, and a
/// failure stays failed until the process is started again. `oliv models`
/// and the installer use it to find out before the first dictation that the
/// library does not load (on Windows: no Visual C++ runtime). Refused, with
/// the library untouched, unless [`telemetry::switch_off`] ran first.
pub fn load_runtime() -> Result<PathBuf, LoadError> {
    if !telemetry::switched_off() {
        return Err(LoadError::Telemetry);
    }
    let library = runtime::library_path().map_err(LoadError::Runtime)?;
    if !library.is_file() {
        return Err(LoadError::RuntimeMissing(library));
    }
    oliv_openspeech::init(&library).map_err(LoadError::Runtime)?;
    Ok(library)
}

impl Engine {
    /// Load the model from `store`. `threads` 0 lets [`crate::threads`] choose.
    /// The first load in a process also loads ONNX Runtime ([`load_runtime`]).
    pub fn load(store: &Store, threads: usize) -> Result<Engine, LoadError> {
        let start = Instant::now();
        if !store.ready() {
            return Err(LoadError::ModelMissing(store.bytes_to_fetch()));
        }
        load_runtime()?;
        let threads = crate::threads::choose(threads);
        let inner = oliv_openspeech::Engine::load(&store.model_dir(), &store.tokenizer(), threads)
            .map_err(LoadError::Model)?;
        Ok(Engine {
            inner,
            threads,
            load_seconds: start.elapsed().as_secs_f64(),
        })
    }

    /// Mono 16 kHz samples to the words a dictation types, as the Mac app
    /// does (`hear()` in oliv-sidecar): each window is decoded a second time
    /// from the same encoder run without punctuation and capitals, and those
    /// plain words are typed ([`oliv_openspeech::Transcript::dictation`]).
    pub fn transcribe(&mut self, samples: &[f32]) -> Result<String, String> {
        let options = oliv_openspeech::Options {
            plain: true,
            ..Default::default()
        };
        Ok(self.inner.transcribe(samples, &options)?.dictation())
    }
}

/// Before the process exits, after every [`Engine`] is dropped: release ONNX
/// Runtime, whose own exit-time clean-up can otherwise abort the process.
pub fn shutdown() {
    oliv_openspeech::shutdown();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::OPENSPEECH_INT8;

    #[test]
    fn a_missing_model_is_named_before_anything_is_loaded() {
        let root = std::env::temp_dir().join(format!("oliv-engine-test-{}", std::process::id()));
        let store = Store::at(root, &OPENSPEECH_INT8);
        let Err(error) = Engine::load(&store, 0) else {
            panic!("loaded without a model");
        };
        assert_eq!(error, LoadError::ModelMissing(544_671_308));
        let text = error.to_string();
        assert!(
            text.contains("545 MB") && text.contains("oliv models download"),
            "{text}"
        );
    }

    #[test]
    fn each_failure_says_what_to_do() {
        let missing = LoadError::RuntimeMissing(PathBuf::from("/opt/oliv").join(runtime::LIBRARY));
        assert!(missing.to_string().contains("1.32.0"), "{missing}");
        let broken = LoadError::Runtime("ONNX Runtime: failed to load".into()).to_string();
        assert!(broken.contains("start oliv again"), "{broken}");
        let model = LoadError::Model("OpenSpeech: bad graph".into()).to_string();
        assert!(model.contains("oliv models verify"), "{model}");
        let telemetry = LoadError::Telemetry.to_string();
        assert!(telemetry.contains("ORT_DISABLE_TELEMETRY=1"), "{telemetry}");
    }

    #[test]
    fn the_library_is_not_loaded_while_its_telemetry_is_on() {
        // One test owns the variables: tests in this binary run in parallel.
        unsafe { std::env::remove_var(telemetry::SWITCH) };
        unsafe { std::env::remove_var(telemetry::QUIET) };
        assert_eq!(load_runtime(), Err(LoadError::Telemetry));
        unsafe { std::env::set_var(telemetry::SWITCH, "0") };
        assert_eq!(load_runtime(), Err(LoadError::Telemetry));
        // The macOS and Linux switch alone leaves Windows' event tracing on.
        unsafe { std::env::set_var(telemetry::SWITCH, "1") };
        assert_eq!(load_runtime(), Err(LoadError::Telemetry));
        unsafe { telemetry::switch_off() };
        assert!(telemetry::switched_off());
    }
}
