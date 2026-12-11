//! The on-device OpenSpeech engine: VISAI OpenSpeech (offline) in PyThaiNLP's
//! int8 ONNX export, decoded in this process on the CPU (`oliv-openspeech`).
//! The model files come from the app's model store (the Hugging Face cache
//! layout the inference helper downloads into), at pinned revisions only.
use std::ffi::{CString, c_char, c_int, c_void};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

pub const ENGINE: &str = "openspeech-int8";
/// The int8 graphs, spec and mel statistics.
pub const REPO: &str = "pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx";
pub const REVISION: &str = "8eec9daaaf1073b9f5a30e51387fd4735d56579e";
/// The tokenizer, which the int8 repository does not carry: VISAI's own.
pub const TOKENIZER_REPO: &str = "VISAI-AI/visai-openspeech-offline-flash-preview";
pub const TOKENIZER_REVISION: &str = "60b38667eb8ba881d532c18037aa3228a5f82e85";

static LOADED: Mutex<Option<oliv_openspeech::Engine>> = Mutex::new(None);

/// `HF_HUB_CACHE`, else `HF_HOME/hub`, else `~/.cache/huggingface/hub`: where
/// the helper's Hugging Face client keeps models.
fn hub_cache() -> Option<PathBuf> {
    let var = |k: &str| {
        std::env::var_os(k)
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
    };
    var("HF_HUB_CACHE")
        .or_else(|| var("HF_HOME").map(|h| h.join("hub")))
        .or_else(|| var("HOME").map(|h| h.join(".cache/huggingface/hub")))
}

fn snapshot(hub: &Path, repo: &str, revision: &str) -> PathBuf {
    hub.join(format!("models--{}", repo.replace('/', "--")))
        .join("snapshots")
        .join(revision)
}

/// The model directory and tokenizer file, when every file is there.
pub fn model_files() -> Option<(PathBuf, PathBuf)> {
    let hub = hub_cache()?;
    let dir = snapshot(&hub, REPO, REVISION);
    let tokenizer = snapshot(&hub, TOKENIZER_REPO, TOKENIZER_REVISION).join("tokenizer.model");
    let complete = oliv_openspeech::GRAPHS
        .iter()
        .chain(&["spec.json"])
        .all(|f| dir.join(f).is_file())
        && tokenizer.is_file();
    complete.then_some((dir, tokenizer))
}

/// ONNX Runtime ships next to this executable; evaluation may point
/// `OLIV_ONNXRUNTIME_DYLIB` at another copy.
fn dylib() -> Result<PathBuf, String> {
    if let Some(path) = std::env::var_os("OLIV_ONNXRUNTIME_DYLIB").filter(|v| !v.is_empty()) {
        return Ok(PathBuf::from(path));
    }
    let exe = std::env::current_exe().map_err(|_| "OpenSpeech runtime not found")?;
    Ok(exe.with_file_name("libonnxruntime.dylib"))
}

unsafe extern "C" {
    fn clock_gettime(clock: c_int, time: *mut Timespec) -> c_int;
    fn sysctlbyname(
        name: *const c_char,
        old: *mut c_void,
        len: *mut usize,
        new: *mut c_void,
        new_len: usize,
    ) -> c_int;
}

/// Threads per graph run: the performance cores (the efficiency cores would
/// hold every step back), or `OLIV_OPENSPEECH_THREADS` for evaluation.
fn threads() -> usize {
    if let Some(n) = std::env::var("OLIV_OPENSPEECH_THREADS")
        .ok()
        .and_then(|v| v.parse().ok())
    {
        return n;
    }
    let name = CString::new("hw.perflevel0.physicalcpu").unwrap();
    let mut value: c_int = 0;
    let mut len = std::mem::size_of::<c_int>();
    // SAFETY: a read of one integer into a buffer of its size.
    let ok = unsafe {
        sysctlbyname(
            name.as_ptr(),
            (&raw mut value).cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    } == 0;
    if ok && value > 0 {
        return value as usize;
    }
    std::thread::available_parallelism()
        .map_or(4, |n| n.get())
        .min(8)
}

/// Whether a dictation types the plain words (`hear`); `OLIV_OPENSPEECH_PLAIN=0`
/// gives the old path for evaluation.
fn plain() -> bool {
    std::env::var("OLIV_OPENSPEECH_PLAIN").as_deref() != Ok("0")
}

/// Threads for the second step graph: half of [`threads`], as both decodes
/// share the performance cores while they run together.
fn beside_threads() -> usize {
    (threads() / 2).max(1)
}

fn with_engine<T>(
    f: impl FnOnce(&mut oliv_openspeech::Engine) -> Result<T, String>,
) -> Result<T, String> {
    let mut loaded = LOADED.lock().map_err(|_| "OpenSpeech state unavailable")?;
    if loaded.is_none() {
        let (dir, tokenizer) = model_files().ok_or("OpenSpeech model not downloaded")?;
        oliv_openspeech::init(&dylib()?)?;
        let mut engine = oliv_openspeech::Engine::load(&dir, &tokenizer, threads())?;
        // A dictation decodes twice (`hear`): with a second step graph the
        // two run at once, the same words in about the time of one.
        if plain() {
            engine.load_beside(&dir, beside_threads())?;
        }
        *loaded = Some(engine);
    }
    f(loaded.as_mut().unwrap())
}

#[repr(C)]
struct Timespec {
    seconds: i64,
    nanoseconds: i64,
}

/// CPU time this process has used, all threads (ONNX Runtime's pool too).
pub fn cpu_seconds() -> f64 {
    const CLOCK_PROCESS_CPUTIME_ID: c_int = 12;
    let mut time = Timespec {
        seconds: 0,
        nanoseconds: 0,
    };
    // SAFETY: fills one timespec.
    if unsafe { clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &raw mut time) } != 0 {
        return 0.0;
    }
    time.seconds as f64 + time.nanoseconds as f64 / 1e9
}

/// A live preview's outcome.
pub enum Preview {
    /// The model is not loaded; a preview never loads it.
    NotLoaded,
    /// `stop` said so before the decode ended.
    Stopped,
    Text(String),
}

/// The newest audio to text for the live preview, with the model the final
/// pass uses (same windows and options), given up when `stop` says so.
pub fn preview(samples: &[f32], stop: &(dyn Fn() -> bool + Sync)) -> Result<Preview, String> {
    let mut loaded = LOADED.lock().map_err(|_| "OpenSpeech state unavailable")?;
    let Some(engine) = loaded.as_mut() else {
        return Ok(Preview::NotLoaded);
    };
    Ok(match hear(engine, samples, None, true, stop)? {
        Some(text) => Preview::Text(text),
        None => Preview::Stopped,
    })
}

/// One recording to text, as the app types it: the decoder's plain words
/// with the punctuated decode's pauses, or the punctuated decode for English
/// alone (`oliv_openspeech::Transcript::dictation`). A live preview decodes
/// once, for the plain words.
///
/// Evaluation: `OLIV_OPENSPEECH_PLAIN=0` types the decode with punctuation
/// and capitals, as before, preview included.
fn hear(
    engine: &mut oliv_openspeech::Engine,
    samples: &[f32],
    language: Option<&str>,
    preview: bool,
    stop: &(dyn Fn() -> bool + Sync),
) -> Result<Option<String>, String> {
    let plain = plain();
    let options = oliv_openspeech::Options {
        language: language.map(str::to_string),
        pnc: !(plain && preview),
        plain: plain && !preview,
        ..Default::default()
    };
    Ok(engine
        .transcribe_until(samples, &options, stop)?
        .map(|heard| heard.dictation()))
}

/// Load the model now (the app's warm-up), so the first dictation does not.
pub fn load() -> Result<(), String> {
    with_engine(|_| Ok(()))
}

/// Mono 16 kHz samples to text. `language` None lets the model choose.
pub fn transcribe(samples: &[f32], language: Option<&str>) -> Result<String, String> {
    with_engine(|engine| {
        hear(engine, samples, language, false, &|| false)?
            .ok_or_else(|| "OpenSpeech: stopped".to_string())
    })
}

/// Before the process exits: drop the model, then ONNX Runtime.
pub fn shutdown() {
    if let Ok(mut loaded) = LOADED.lock() {
        loaded.take();
    }
    oliv_openspeech::shutdown();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshots_use_the_hub_cache_layout() {
        assert_eq!(
            snapshot(Path::new("/m/hub"), REPO, REVISION),
            Path::new("/m/hub/models--pythainlp--pythaiasr-visai-openspeech-offline-flash-preview-onnx/snapshots")
                .join(REVISION)
        );
    }

    #[test]
    fn there_is_always_at_least_one_thread() {
        assert!(threads() >= 1);
    }
}
