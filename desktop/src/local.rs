//! Dictation on this computer (`[engine] mode = "local"`): the daemon's
//! worker, `oliv retry`, `oliv transcribe` and `oliv models` all come through
//! here to `oliv-local`, which holds the speech model and the text pipeline.

use std::io::{IsTerminal, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use oliv_local::cleanup::{LlamaServer, Llm};
use oliv_local::dictate::{Dictation, Settings};
use oliv_local::engine::{Engine, LoadError};
use oliv_local::models::{Problem, Progress, Store};
use oliv_local::runtime;
use serde_json::{Value, json};

use crate::api::{Failure, Reply};
use crate::config::{self, Config};

/// The engine's name in status output and `transcribe --json`.
pub const ENGINE: &str = "openspeech-int8";

/// The model's publishers and licence, said wherever it is downloaded.
const MODEL_NOTICE: &str = "\
Speech model: VISAI OpenSpeech (offline, research preview) by VISAI AI,
int8 export by PyThaiNLP. Licence: CC BY-SA 4.0. Downloaded from their
Hugging Face repositories at pinned revisions; OLIV does not change or
redistribute the files.
  https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview
  https://huggingface.co/pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx";

fn megabytes(bytes: u64) -> String {
    format!("{:.1} MB", bytes as f64 / 1e6)
}

pub fn settings(cfg: &Config) -> Settings {
    Settings {
        cleanup: cfg.cleanup,
        remove_fillers: cfg.remove_fillers,
        thai_format: cfg.thai_format,
        vocabulary: cfg.vocabulary.clone(),
        replacements: cfg.replacements.clone(),
    }
}

/// The language model of `[local] cleanup_url`, when one is set. Without
/// one, or while it does not answer, the text pipeline's rules do the work.
fn cleanup_model(cfg: &Config) -> Option<LlamaServer> {
    let model = cfg.local.cleanup.as_ref()?;
    // The address was checked when the config was read.
    LlamaServer::new(&model.url, model.timeout).ok()
}

fn reply(d: Dictation) -> Reply {
    Reply {
        ok: true,
        raw: d.raw,
        final_text: d.final_text,
        no_speech: d.no_speech,
        stt_redecoded: false,
        t_stt: d.t_stt,
        t_cleanup: d.t_cleanup,
        llm_ran: d.llm_ran,
        gate_reason: d.gate_reason,
        guardrail_flag: d.guardrail_flag,
        cleanup_error: d.cleanup_error,
        error: None,
    }
}

fn failure(message: String, notice: &'static str) -> Failure {
    let mut failure: Failure = message.into();
    failure.notice = notice;
    failure
}

fn load_failure(error: &LoadError) -> Failure {
    let notice = match error {
        LoadError::ModelMissing(_) => "ยังไม่มีโมเดลเสียง เก็บเสียงแล้ว รัน oliv models download",
        LoadError::RuntimeMissing(_) | LoadError::Runtime(_) | LoadError::Telemetry => {
            "เปิด ONNX Runtime ไม่ได้ เก็บเสียงแล้ว ดู oliv models"
        }
        LoadError::Model(_) => "โหลดโมเดลเสียงไม่ได้ เก็บเสียงแล้ว รัน oliv models verify",
    };
    failure(error.to_string(), notice)
}

/// Why a recording cannot start in local mode, checked when the key goes
/// down: recording a sentence that cannot be turned into text helps nobody.
#[derive(Debug, PartialEq)]
pub enum NotReady {
    /// Another oliv is fetching the model (percent so far).
    Downloading(u8),
    ModelMissing,
    RuntimeMissing,
}

impl NotReady {
    /// The overlay's words.
    pub fn notice(&self) -> String {
        match self {
            NotReady::Downloading(percent) => {
                format!("กำลังดาวน์โหลดโมเดลเสียง {percent}% รอสักครู่")
            }
            NotReady::ModelMissing => "ยังไม่มีโมเดลเสียง รัน oliv models download".into(),
            NotReady::RuntimeMissing => "ไม่พบ ONNX Runtime ติดตั้ง OLIV ใหม่".into(),
        }
    }

    /// The `oliv start` reply's words.
    pub fn error(&self) -> &'static str {
        match self {
            NotReady::Downloading(_) => "the speech model is still downloading",
            NotReady::ModelMissing => {
                "the speech model is not downloaded: run oliv models download"
            }
            NotReady::RuntimeMissing => "ONNX Runtime is not installed beside oliv",
        }
    }
}

/// None when the model files and the runtime library are in place.
pub fn not_ready() -> Option<NotReady> {
    let store = Store::open().ok()?;
    if !store.ready() {
        return Some(match store.downloading() {
            Some(percent) => NotReady::Downloading(percent),
            None => NotReady::ModelMissing,
        });
    }
    match runtime::library_path() {
        Ok(path) if path.is_file() => None,
        _ => Some(NotReady::RuntimeMissing),
    }
}

/// `ready`, `downloading` or `missing`, for `oliv status`.
pub fn model_state() -> &'static str {
    match not_ready() {
        None => "ready",
        Some(NotReady::Downloading(_)) => "downloading",
        Some(_) => "missing",
    }
}

/// Clears the overlay's "loading" words however a load ends.
struct LoadingLabel;
impl LoadingLabel {
    fn show() -> LoadingLabel {
        crate::draw::set_loading(true);
        LoadingLabel
    }
}
impl Drop for LoadingLabel {
    fn drop(&mut self) {
        crate::draw::set_loading(false);
    }
}

/// Whether this process holds the model in memory, for `oliv status`.
static LOADED: AtomicBool = AtomicBool::new(false);

pub fn loaded() -> bool {
    LOADED.load(Ordering::Relaxed)
}

/// The on-device engine of one process: loaded when first needed, kept
/// until `unload`.
pub struct Local {
    engine: Option<Engine>,
    /// `[local] threads` the engine was loaded with.
    asked: usize,
}

impl Local {
    pub const fn new() -> Local {
        Local {
            engine: None,
            asked: 0,
        }
    }

    pub fn loaded(&self) -> bool {
        self.engine.is_some()
    }

    pub fn unload(&mut self) {
        self.engine = None;
        LOADED.store(false, Ordering::Relaxed);
    }

    /// The engine, loading it first when it is not in memory (or was loaded
    /// for another `[local] threads`).
    pub fn load(&mut self, cfg: &Config) -> Result<&mut Engine, LoadError> {
        if self.engine.is_some() && self.asked != cfg.local.threads {
            self.unload();
        }
        let engine = match self.engine.take() {
            Some(engine) => engine,
            None => {
                let _label = LoadingLabel::show();
                let store = Store::open().map_err(LoadError::Model)?;
                let engine = Engine::load(&store, cfg.local.threads)?;
                eprintln!(
                    "speech model loaded in {:.2}s ({} threads)",
                    engine.load_seconds, engine.threads
                );
                engine
            }
        };
        self.asked = cfg.local.threads;
        LOADED.store(true, Ordering::Relaxed);
        Ok(self.engine.insert(engine))
    }

    /// A WAV the client recorded (or any 16 kHz WAV) to a reply, on this computer.
    pub fn dictate(&mut self, cfg: &Config, wav: &[u8]) -> Result<Reply, Failure> {
        let samples = oliv_local::wav::decode(wav)
            .map_err(|e| failure(e, "รูปแบบเสียงไม่ถูกต้อง เก็บเสียงไว้แล้ว"))?;
        let settings = settings(cfg);
        let model = cleanup_model(cfg);
        let llm = model.as_ref().map(|m| m as &dyn Llm);
        let engine = self.load(cfg).map_err(|e| load_failure(&e))?;
        oliv_local::dictate::dictate(engine, &samples, &settings, llm)
            .map(reply)
            .map_err(|e| failure(e, "แปลงเสียงไม่สำเร็จ เก็บเสียงแล้ว ลอง oliv retry"))
    }

    /// [`Local::dictate`] under the request lock, timed: the local twin of
    /// `api::dictate_locked`. One dictation runs at a time across the daemon
    /// and `oliv retry`.
    pub fn dictate_locked(&mut self, cfg: &Config, wav: &[u8]) -> (Result<Reply, Failure>, f64) {
        let _lock = match crate::store::request_lock() {
            Ok(lock) => lock,
            Err(e) => return (Err(e.into()), 0.0),
        };
        self.dictate_timed(cfg, wav)
    }

    /// The caller holds the request lock.
    pub fn dictate_timed(&mut self, cfg: &Config, wav: &[u8]) -> (Result<Reply, Failure>, f64) {
        let start = Instant::now();
        let result = self.dictate(cfg, wav);
        (result, start.elapsed().as_secs_f64())
    }
}

// ---- oliv models --------------------------------------------------------------

/// One line per `step` percent on a pipe, a line redrawn in place on a terminal.
struct Meter {
    terminal: bool,
    last: Option<u8>,
    step: u8,
}

impl Meter {
    fn new() -> Meter {
        let terminal = std::io::stderr().is_terminal();
        Meter {
            terminal,
            last: None,
            step: if terminal { 1 } else { 10 },
        }
    }

    fn show(&mut self, what: &str, done: u64, total: u64) {
        let percent = Progress {
            file: "",
            done,
            total,
        }
        .percent();
        if self
            .last
            .is_some_and(|last| percent < last.saturating_add(self.step) && percent < 100)
            || self.last == Some(percent)
        {
            return;
        }
        self.last = Some(percent);
        let line = format!(
            "{percent:3}%  {} / {}  {what}",
            megabytes(done),
            megabytes(total)
        );
        let mut err = std::io::stderr().lock();
        let _ = if self.terminal {
            write!(err, "\r{line:<78}")
        } else {
            writeln!(err, "{line}")
        };
        let _ = err.flush();
    }

    fn end(&mut self) {
        if self.terminal && self.last.is_some() {
            eprintln!();
        }
        self.last = None;
    }
}

fn runtime_report() -> (std::path::PathBuf, runtime::State) {
    match runtime::library_path() {
        Ok(path) => {
            let state = runtime::state(&path);
            (path, state)
        }
        Err(e) => (std::path::PathBuf::new(), runtime::State::Unreadable(e)),
    }
}

/// Load the library for real when its file looks right: the file can be
/// Microsoft's and still not load (on Windows, without the Visual C++
/// runtime). None when it loads; otherwise what to tell the user.
fn runtime_load_problem(state: &runtime::State) -> Option<String> {
    if !runtime_usable(state) {
        return None;
    }
    let result = oliv_local::engine::load_runtime();
    oliv_local::engine::shutdown();
    result.err().map(|e| e.to_string())
}

fn runtime_line(state: &runtime::State) -> String {
    match state {
        runtime::State::Missing => "missing (run the installer again)".into(),
        runtime::State::Pinned => format!("ok (Microsoft's {} build)", runtime::VERSION),
        runtime::State::Different(sha256) => format!(
            "not Microsoft's {} build (sha256 {sha256})",
            runtime::VERSION
        ),
        runtime::State::Unchecked => "present (no pinned build for this platform)".into(),
        runtime::State::Unreadable(why) => format!("unreadable ({why})"),
    }
}

fn runtime_usable(state: &runtime::State) -> bool {
    matches!(state, runtime::State::Pinned | runtime::State::Unchecked)
        // Evaluation may point at another build on purpose.
        || (matches!(state, runtime::State::Different(_))
            && std::env::var_os("OLIV_ONNXRUNTIME_DYLIB").is_some_and(|v| !v.is_empty()))
}

/// `oliv models [status] [--json]`: what is there. Fails when the engine
/// could not run with it.
fn models_status(json_out: bool) -> Result<(), String> {
    let store = Store::open()?;
    let (library, state) = runtime_report();
    let engine = config::load().ok().map(|c| c.engine.as_str());
    let missing = store.missing();
    let load_problem = runtime_load_problem(&state);
    let ready = missing.is_empty() && runtime_usable(&state) && load_problem.is_none();
    // The optional cleanup model: where it is and whether it answers now.
    let cleanup = config::load().ok().and_then(|cfg| {
        let url = cfg.local.cleanup.as_ref()?.url.clone();
        let answers = cleanup_model(&cfg).is_some_and(|model| model.healthy());
        Some((url, answers))
    });
    if json_out {
        let files: Vec<Value> = store
            .files()
            .iter()
            .map(|f| {
                json!({"repo": f.repo, "revision": f.revision, "name": f.name,
                    "bytes": f.bytes, "present": store.present(f)})
            })
            .collect();
        println!(
            "{}",
            json!({
                "ok": ready,
                "engine": engine,
                "model": ENGINE,
                "models_dir": store.root(),
                "files": files,
                "bytes_total": store.total_bytes(),
                "bytes_to_fetch": store.bytes_to_fetch(),
                "downloading": store.downloading(),
                "onnxruntime": {"version": runtime::VERSION, "path": library,
                    "state": runtime_line(&state),
                    "loads": runtime_usable(&state) && load_problem.is_none(),
                    "problem": load_problem},
                "cleanup_model": cleanup.as_ref().map(|(url, answers)| {
                    json!({"url": url, "answers": answers})
                }),
            })
        );
    } else {
        if let Some(engine) = engine {
            println!("engine in config.toml: {engine}");
        }
        println!("model folder: {}", store.root().display());
        for file in store.files() {
            println!(
                "  {:<8} {:>9}  {}/{}",
                if store.present(file) { "ok" } else { "missing" },
                megabytes(file.bytes),
                file.repo,
                file.name
            );
        }
        match store.downloading() {
            Some(percent) => println!("a download is running: {percent}%"),
            None if !missing.is_empty() => println!(
                "{} to fetch: run `oliv models download`",
                megabytes(store.bytes_to_fetch())
            ),
            None => {}
        }
        println!("ONNX Runtime: {}", library.display());
        println!("  {}", runtime_line(&state));
        match &load_problem {
            Some(problem) => println!("  does not load: {problem}"),
            None if runtime_usable(&state) => println!("  loads"),
            None => {}
        }
        match &cleanup {
            Some((url, true)) => println!("cleanup model: {url}\n  answers"),
            Some((url, false)) => println!(
                "cleanup model: {url}\n  does not answer (the text rules are used until it does)"
            ),
            None => println!("cleanup model: none (text rules only)"),
        }
    }
    if ready {
        Ok(())
    } else {
        Err("the on-device engine is not ready".into())
    }
}

/// `oliv models download`: fetch what is missing, continuing an earlier try.
fn models_download() -> Result<(), String> {
    let store = Store::open()?;
    eprintln!("{MODEL_NOTICE}");
    if store.ready() {
        eprintln!("already downloaded: {}", store.root().display());
        return Ok(());
    }
    let endpoint = oliv_local::models::endpoint()?;
    eprintln!(
        "downloading {} of {} from {endpoint} to {}",
        megabytes(store.bytes_to_fetch()),
        megabytes(store.total_bytes()),
        store.root().display()
    );
    let mut meter = Meter::new();
    let result = store.download(&endpoint, &mut |p| meter.show(p.file, p.done, p.total));
    meter.end();
    result?;
    eprintln!("speech model ready");
    Ok(())
}

/// `oliv models verify`: read every file again against its pinned SHA-256.
fn models_verify() -> Result<(), String> {
    let store = Store::open()?;
    let total: u64 = store
        .files()
        .iter()
        .filter(|f| store.present(f))
        .map(|f| f.bytes)
        .sum();
    let mut meter = Meter::new();
    let problems = store.verify(&mut |done| meter.show("checking", done, total));
    meter.end();
    for file in store.files() {
        let problem = problems.iter().find(|(f, _)| f == &file).map(|(_, p)| p);
        println!(
            "  {:<18} {}/{}",
            problem.map_or_else(|| "ok".to_string(), Problem::to_string),
            file.repo,
            file.name
        );
        // A file with the wrong contents would otherwise count as downloaded.
        if problem == Some(&Problem::Checksum) {
            let _ = std::fs::remove_file(store.path(file));
        }
    }
    let (library, state) = runtime_report();
    println!("ONNX Runtime: {}", library.display());
    println!("  {}", runtime_line(&state));
    if problems.is_empty() && runtime_usable(&state) {
        Ok(())
    } else if problems.is_empty() {
        Err("the model files are intact; ONNX Runtime is not".into())
    } else {
        Err(format!(
            "{} model file(s) failed the check (damaged ones were deleted): run `oliv models download`",
            problems.len()
        ))
    }
}

pub fn models(args: &[String]) -> Result<(), String> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        [] | ["status"] => models_status(false),
        ["--json"] | ["status", "--json"] => models_status(true),
        ["download"] => models_download(),
        ["verify"] => models_verify(),
        _ => Err("usage: oliv models [status [--json] | download | verify]".into()),
    }
}

// ---- oliv transcribe ----------------------------------------------------------

/// `oliv transcribe <file.wav> [--json]`: one file through the whole local
/// pipeline with the `[dictate]` options of config.toml, whatever engine the
/// config names. Nothing is pasted, sent or written to history.
pub fn transcribe(args: &[String]) -> Result<(), String> {
    let usage = "usage: oliv transcribe <file.wav> [--json]";
    let (mut file, mut json_out) = (None, false);
    for arg in args {
        match arg.as_str() {
            "--json" => json_out = true,
            path if file.is_none() && !path.starts_with("--") => file = Some(path),
            _ => return Err(usage.into()),
        }
    }
    let file = file.ok_or(usage)?;
    let cfg = config::load()?;
    let wav = std::fs::read(file).map_err(|e| format!("{file}: {e}"))?;
    let samples = oliv_local::wav::decode(&wav).map_err(|e| format!("{file}: {e}"))?;
    let start = Instant::now();
    let mut local = Local::new();
    let result = (|| {
        let engine = local.load(&cfg).map_err(|e| e.to_string())?;
        let (threads, t_load) = (engine.threads, engine.load_seconds);
        let model = cleanup_model(&cfg);
        let llm = model.as_ref().map(|m| m as &dyn Llm);
        let d = oliv_local::dictate::dictate(engine, &samples, &settings(&cfg), llm)?;
        Ok::<_, String>((d, threads, t_load))
    })();
    // The model goes before ONNX Runtime does, and both before the process.
    local.unload();
    oliv_local::engine::shutdown();
    let (d, threads, t_load) = result?;
    if json_out {
        let r3 = |x: f64| (x * 1000.0).round() / 1000.0;
        println!(
            "{}",
            json!({
                "ok": true,
                "engine": ENGINE,
                "audio_s": r3(samples.len() as f64 / f64::from(oliv_local::SAMPLE_RATE)),
                "raw": d.raw,
                "final": d.final_text,
                "no_speech": d.no_speech,
                "gate_reason": d.gate_reason,
                "guardrail_flag": d.guardrail_flag,
                "llm_ran": d.llm_ran,
                "cleanup_error": d.cleanup_error,
                "threads": threads,
                "t_load": r3(t_load),
                "t_stt": r3(d.t_stt),
                "t_cleanup": r3(d.t_cleanup),
                "t_total": r3(start.elapsed().as_secs_f64()),
                // The most memory this command held at once, model included.
                "peak_memory_mb": oliv_local::memory::peak_bytes().map(|b| b.div_ceil(1 << 20)),
            })
        );
    } else if d.no_speech || d.final_text.trim().is_empty() {
        eprintln!("({})", crate::api::NO_SPEECH);
    } else {
        println!("{}", d.final_text);
    }
    Ok(())
}

/// `oliv health` in local mode: the model is in place and the runtime loads.
pub fn health() -> Result<(), String> {
    if let Some(why) = not_ready() {
        return Err(why.error().to_string());
    }
    let result = oliv_local::engine::load_runtime();
    oliv_local::engine::shutdown();
    result.map(|_| ()).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_local_reply_reads_like_a_server_reply() {
        let r = reply(Dictation {
            raw: "raw".into(),
            final_text: "final".into(),
            gate_reason: "g".into(),
            guardrail_flag: "rules".into(),
            t_stt: 0.5,
            t_cleanup: 0.01,
            ..Default::default()
        });
        assert!(r.ok && !r.no_speech && !r.stt_redecoded && r.error.is_none());
        assert_eq!(crate::api::action(&r), crate::api::Action::Paste("final"));
        let silent = reply(Dictation {
            no_speech: true,
            gate_reason: "silent".into(),
            ..Default::default()
        });
        assert_eq!(
            crate::api::action(&silent),
            crate::api::Action::Notice(crate::api::NO_SPEECH)
        );
    }

    #[test]
    fn config_options_reach_the_pipeline() {
        let cfg = config::parse(
            "[dictate]\nthai_format = false\nvocabulary = [\"Grafana\"]\n[replacements]\n\"ซี\" = \"C\"\n",
        )
        .unwrap();
        let s = settings(&cfg);
        assert!(s.cleanup && s.remove_fillers && !s.thai_format);
        assert_eq!(s.vocabulary, ["Grafana"]);
        assert_eq!(s.replacements, [("ซี".to_string(), "C".to_string())]);
    }

    #[test]
    fn failures_keep_the_audio_and_say_what_to_run() {
        let f = load_failure(&LoadError::ModelMissing(5_000_000));
        assert!(f.contains("oliv models download"), "{f}");
        assert!(f.notice.contains("oliv models download"));
        assert!(f.retry_after.is_none());
        let f = load_failure(&LoadError::Model("OpenSpeech: bad".into()));
        assert!(f.notice.contains("oliv models verify"));
        assert_eq!(
            NotReady::Downloading(42).notice(),
            "กำลังดาวน์โหลดโมเดลเสียง 42% รอสักครู่"
        );
        assert!(
            NotReady::ModelMissing
                .error()
                .contains("oliv models download")
        );
    }

    #[test]
    fn a_bad_wav_fails_before_any_model_is_loaded() {
        let cfg = config::parse("").unwrap();
        let mut local = Local::new();
        let error = local.dictate(&cfg, b"not audio").unwrap_err();
        assert!(error.contains("not a WAV file"), "{error}");
        assert!(!local.loaded());
    }

    #[test]
    fn the_meter_reports_in_steps() {
        let mut meter = Meter {
            terminal: false,
            last: None,
            step: 10,
        };
        let mut shown = Vec::new();
        for done in [0, 5, 10, 11, 55, 99, 100, 100] {
            let before = meter.last;
            meter.show("x", done, 100);
            if meter.last != before {
                shown.push(done);
            }
        }
        assert_eq!(shown, [0, 10, 55, 99, 100]);
        assert_eq!(megabytes(544_671_308), "544.7 MB");
    }
}
