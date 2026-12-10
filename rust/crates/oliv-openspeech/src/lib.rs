//! VISAI OpenSpeech (offline, attention decoder) on the CPU through ONNX
//! Runtime, with the int8 graphs PyThaiNLP exported: the "Normal" setup the
//! benchmark measured (greedy decoding, automatic language, punctuation and
//! capitals on, numbers as spoken). It decodes as the OpenSpeech server does
//! one clip at a time (`speech_server.runtime.Engine`, decoder mode, v2
//! graphs): the same windows, prompt, positions and stopping rule, so a
//! transcript here is the transcript the benchmark scored. One addition: a
//! window whose decode runs to the token limit without ending is decoded
//! again in shorter pieces (`Engine::piece`). A live preview can be stopped
//! part way (`Engine::transcribe_until`).
//!
//! ONNX Runtime is loaded at run time from a dynamic library ([`init`]).

pub mod sp;
pub mod window;

use ort::session::Session;
use ort::session::builder::{GraphOptimizationLevel, SessionBuilder};
use ort::value::{DynValue, Tensor};
use std::borrow::Cow;
use std::path::Path;
use std::sync::Mutex;

/// The graphs this engine runs, from the int8 package.
pub const GRAPHS: [&str; 4] = [
    "encoder5.int8.onnx",
    "cross_kv3.int8.onnx",
    "dec_prefill_argmax.int8.onnx",
    "dec_lean_argmax.int8.onnx",
];

/// Generated tokens per window, `<|eot|>` included (the server's default).
const MAX_NEW: usize = 448;
/// How many times over a window whose decode ran away is halved and decoded
/// again before the piece that still runs away is left out.
const HALVINGS: usize = 2;
/// A piece shorter than twice this is not halved again.
const PIECE_LEAST: usize = 4 * SAMPLE_RATE;
pub const SAMPLE_RATE: usize = 16_000;
/// The error a stopped decode unwinds with, inside this crate only.
const STOPPED: &str = "OpenSpeech: stopped";

enum Runtime {
    Unloaded,
    Ready(ort::environment::Environment),
    Failed(String),
    Closed,
}

static RUNTIME: Mutex<Runtime> = Mutex::new(Runtime::Unloaded);

/// Load ONNX Runtime from `dylib` once per process. Later calls return the
/// first result.
pub fn init(dylib: &Path) -> Result<(), String> {
    let mut runtime = RUNTIME
        .lock()
        .map_err(|_| "OpenSpeech: runtime state unavailable")?;
    if let Runtime::Unloaded = *runtime {
        let built = ort::init_from(dylib)
            .map_err(|e| format!("ONNX Runtime: {e}"))
            .and_then(|b| {
                b.with_name("oliv-openspeech")
                    .with_telemetry(false)
                    .build()
                    .map_err(|e| format!("ONNX Runtime: {e}"))
            });
        *runtime = match built {
            Ok(env) => Runtime::Ready(env),
            Err(e) => Runtime::Failed(e),
        };
    }
    match &*runtime {
        Runtime::Ready(_) => Ok(()),
        Runtime::Failed(e) => Err(e.clone()),
        _ => Err("OpenSpeech: ONNX Runtime was shut down".into()),
    }
}

/// Release ONNX Runtime before the process exits, after every [`Engine`] is
/// dropped. Without it ONNX Runtime's own exit-time clean-up aborts the
/// process ("mutex lock failed") while its environment is still open.
pub fn shutdown() {
    if let Ok(mut runtime) = RUNTIME.lock() {
        *runtime = Runtime::Closed;
    }
}

fn environment() -> Result<ort::environment::Environment, String> {
    match &*RUNTIME
        .lock()
        .map_err(|_| "OpenSpeech: runtime state unavailable")?
    {
        Runtime::Ready(env) => Ok(env.clone()),
        Runtime::Failed(e) => Err(e.clone()),
        Runtime::Unloaded => Err("OpenSpeech: ONNX Runtime not loaded".into()),
        Runtime::Closed => Err("OpenSpeech: ONNX Runtime was shut down".into()),
    }
}

fn err(e: impl std::fmt::Display) -> String {
    format!("OpenSpeech: {e}")
}

/// What one decode asks the model for.
#[derive(Clone, Debug)]
pub struct Options {
    /// A language tag the model knows ("th", "en", ...); None lets it choose.
    pub language: Option<String>,
    /// Punctuation and capitals.
    pub pnc: bool,
    /// Numbers written as digits.
    pub itn: bool,
}
impl Default for Options {
    fn default() -> Self {
        Self {
            language: None,
            pnc: true,
            itn: false,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Transcript {
    pub text: String,
    /// The language the model wrote first (its own choice when not given).
    pub language: Option<String>,
    pub windows: usize,
    /// A decode ran to the token limit without ending (a loop).
    pub capped: bool,
    /// Pieces of audio left out because their decode ran away even when
    /// decoded shorter.
    pub dropped: usize,
    pub tokens: Vec<u32>,
}

struct Vocab {
    ids: std::collections::HashMap<String, i64>,
    text0: u32,
    eot: i64,
}

pub struct Engine {
    tokenizer: sp::Tokenizer,
    vocab: Vocab,
    encoder: Session,
    cross: Session,
    prefill: Session,
    step: Session,
    layers: usize,
    max_prompt_pos: i64,
    max_text_pos: i64,
}

fn session(path: &Path, threads: usize) -> Result<Session, String> {
    let env = environment()?;
    let fail = |e: ort::Error<SessionBuilder>| err(e);
    Session::builder(&env)
        .map_err(err)?
        .with_optimization_level(GraphOptimizationLevel::All)
        .map_err(fail)?
        .with_intra_threads(threads)
        .map_err(fail)?
        .with_inter_threads(1)
        .map_err(fail)?
        .with_config_entry("session.intra_op.allow_spinning", "0")
        .map_err(fail)?
        .with_config_entry("session.set_denormal_as_zero", "1")
        .map_err(fail)?
        .with_log_level(ort::logging::LogLevel::Error)
        .map_err(fail)?
        .commit_from_file(path)
        .map_err(|e| {
            err(format!(
                "{}: {e}",
                path.file_name().unwrap_or_default().to_string_lossy()
            ))
        })
}

impl Engine {
    /// `model_dir` holds `spec.json` and [`GRAPHS`]; `tokenizer` is the
    /// model's SentencePiece file. `threads` per graph run.
    pub fn load(model_dir: &Path, tokenizer: &Path, threads: usize) -> Result<Self, String> {
        let spec: serde_json::Value =
            serde_json::from_slice(&std::fs::read(model_dir.join("spec.json")).map_err(err)?)
                .map_err(err)?;
        let vocab = &spec["vocab"];
        let ids: std::collections::HashMap<String, i64> = vocab["ids"]
            .as_object()
            .ok_or("OpenSpeech: spec has no vocabulary ids")?
            .iter()
            .filter_map(|(k, v)| Some((k.clone(), v.as_i64()?)))
            .collect();
        let get = |k: &str| {
            ids.get(k)
                .copied()
                .ok_or_else(|| format!("OpenSpeech: spec lacks {k}"))
        };
        let vocab = Vocab {
            text0: vocab["text0"]
                .as_u64()
                .ok_or("OpenSpeech: spec lacks text0")? as u32,
            eot: get("<|eot|>")?,
            ids,
        };
        let decoder = &spec["decoder"];
        let dim = |k: &str| {
            decoder[k]
                .as_i64()
                .ok_or_else(|| format!("OpenSpeech: spec lacks decoder.{k}"))
        };
        let tokenizer = sp::Tokenizer::from_file(tokenizer)?;
        let threads = threads.max(1);
        Ok(Self {
            tokenizer,
            encoder: session(&model_dir.join(GRAPHS[0]), threads)?,
            cross: session(&model_dir.join(GRAPHS[1]), threads)?,
            prefill: session(&model_dir.join(GRAPHS[2]), threads)?,
            step: session(&model_dir.join(GRAPHS[3]), threads)?,
            layers: dim("n_layers")? as usize,
            max_prompt_pos: dim("max_prompt_pos")?,
            max_text_pos: dim("max_text_pos")?,
            vocab,
        })
    }

    /// `<|sot|> [<|lang|>] <|transcribe|> <|itn|noitn|> <|pnc|nopnc|>
    /// <|notimestamps|> <|nospeakerchange|>` (`ModelSpec.prompt`); an unknown
    /// language is left for the model to choose.
    fn prompt(&self, o: &Options) -> Result<Vec<i64>, String> {
        let mut names = vec!["<|sot|>".to_string()];
        if let Some(lang) = &o.language {
            let tag = format!("<|{lang}|>");
            if self.vocab.ids.contains_key(&tag) {
                names.push(tag);
            }
        }
        names.extend(
            [
                "<|transcribe|>",
                if o.itn { "<|itn|>" } else { "<|noitn|>" },
                if o.pnc { "<|pnc|>" } else { "<|nopnc|>" },
            ]
            .map(String::from),
        );
        names.extend(["<|notimestamps|>", "<|nospeakerchange|>"].map(String::from));
        names
            .iter()
            .map(|n| {
                self.vocab
                    .ids
                    .get(n)
                    .copied()
                    .ok_or_else(|| format!("OpenSpeech: spec lacks {n}"))
            })
            .collect()
    }

    /// Mono 16 kHz samples to text.
    pub fn transcribe(&mut self, x: &[f32], options: &Options) -> Result<Transcript, String> {
        self.transcribe_until(x, options, &|| false)?
            .ok_or_else(|| STOPPED.to_string())
    }

    /// `transcribe`, given up as soon as `stop` says so: it is asked before
    /// each graph run and between generated tokens, so a graph already
    /// running finishes first. `Ok(None)` when it stopped.
    pub fn transcribe_until(
        &mut self,
        x: &[f32],
        options: &Options,
        stop: &dyn Fn() -> bool,
    ) -> Result<Option<Transcript>, String> {
        match self.decode(x, options, stop) {
            Err(e) if e == STOPPED => Ok(None),
            other => other.map(Some),
        }
    }

    fn decode(
        &mut self,
        x: &[f32],
        options: &Options,
        stop: &dyn Fn() -> bool,
    ) -> Result<Transcript, String> {
        let prompt = self.prompt(options)?;
        let cuts = window::windows(x);
        let mut tokens = Vec::new();
        let mut runs = Runs::default();
        for &(a, b) in &cuts {
            tokens.extend(self.piece(&x[a..b], &prompt, HALVINGS, &mut runs, stop)?);
        }
        // language tags are ids 18-36 (`spec.V1_LANGS`)
        let language = tokens
            .first()
            .filter(|id| (18..=36).contains(*id))
            .and_then(|first| {
                self.vocab
                    .ids
                    .iter()
                    .find(|(_, id)| *id == first)
                    .map(|(name, _)| name.trim_matches(['<', '|', '>']).to_string())
            });
        let tokens: Vec<u32> = tokens.iter().map(|v| *v as u32).collect();
        // the model's own decoding rule: byte and text pieces only, in one call
        let kept: Vec<u32> = tokens
            .iter()
            .copied()
            .filter(|v| *v >= 256 && !(512..self.vocab.text0).contains(v))
            .collect();
        Ok(Transcript {
            text: self.tokenizer.decode(&kept),
            language,
            windows: cuts.len(),
            capped: runs.away > 0,
            dropped: runs.dropped,
            tokens,
        })
    }

    /// The tokens of one stretch of audio. A greedy decode can fall into
    /// repeating a phrase until the token limit, and the words of the whole
    /// window are lost to it (seen on a 28 s window of continuous speech).
    /// Such a stretch is decoded again as two halves that meet in a pause,
    /// at most `halvings` times over; a piece that still runs away is left
    /// out rather than typed.
    fn piece(
        &mut self,
        x: &[f32],
        prompt: &[i64],
        halvings: usize,
        runs: &mut Runs,
        stop: &dyn Fn() -> bool,
    ) -> Result<Vec<i64>, String> {
        let t = self.window(x, prompt, stop)?;
        if t.len() < MAX_NEW || t.last() == Some(&self.vocab.eot) {
            return Ok(t);
        }
        runs.away += 1;
        if halvings == 0 || x.len() < 2 * PIECE_LEAST {
            runs.dropped += 1;
            return Ok(Vec::new());
        }
        let cut = window::split(x).clamp(PIECE_LEAST, x.len() - PIECE_LEAST);
        let mut tokens = self.piece(&x[..cut], prompt, halvings - 1, runs, stop)?;
        tokens.extend(self.piece(&x[cut..], prompt, halvings - 1, runs, stop)?);
        Ok(tokens)
    }

    /// One window: encoder, cross-attention keys and values, then greedy
    /// decoding (prefill on the prompt, one token per step).
    fn window(
        &mut self,
        x: &[f32],
        prompt: &[i64],
        stop: &dyn Fn() -> bool,
    ) -> Result<Vec<i64>, String> {
        let stopped = || {
            if stop() {
                Err(STOPPED.to_string())
            } else {
                Ok(())
            }
        };
        stopped()?;
        let audio = Tensor::from_array(([1usize, x.len()], x.to_vec())).map_err(err)?;
        let lens = Tensor::from_array(([1usize], vec![x.len() as i64])).map_err(err)?;
        let mut enc = self
            .encoder
            .run(ort::inputs!["audio" => audio, "audio_lens" => lens])
            .map_err(err)?;
        let enc_out = enc
            .remove("enc")
            .ok_or("OpenSpeech: encoder gave no output")?;
        let enc_lens = enc
            .remove("enc_lens")
            .ok_or("OpenSpeech: encoder gave no lengths")?;
        drop(enc);
        stopped()?;
        let mut cross = self
            .cross
            .run(ort::inputs!["enc" => enc_out, "enc_lens" => enc_lens])
            .map_err(err)?;
        let take = |o: &mut ort::session::SessionOutputs, n: &str| {
            o.remove(n).ok_or_else(|| format!("OpenSpeech: no {n}"))
        };
        let cross_add = take(&mut cross, "cross_add")?;
        let mut cross_kv: Vec<(String, DynValue)> = Vec::with_capacity(2 * self.layers);
        for kind in ["k", "v"] {
            for l in 0..self.layers {
                let name = format!("cross_{kind}{l}");
                let value = take(&mut cross, &name)?;
                cross_kv.push((name, value));
            }
        }
        drop(cross);
        stopped()?;

        let p = prompt.len();
        let layers = self.layers;
        let mut inputs: Vec<(Cow<str>, ort::session::SessionInputValue)> = vec![
            (
                "tokens".into(),
                Tensor::from_array(([1usize, p], prompt.to_vec()))
                    .map_err(err)?
                    .into(),
            ),
            ("cross_add".into(), (&cross_add).into()),
        ];
        inputs.extend(
            cross_kv
                .iter()
                .map(|(n, v)| (Cow::from(n.as_str()), v.into())),
        );
        let mut out = self.prefill.run(inputs).map_err(err)?;
        let mut next = next_id(&out)?;
        let mut past = presents(&mut out, layers)?;
        drop(out);

        let mut ids = Vec::new();
        let mut t = p as i64;
        loop {
            ids.push(next);
            if next == self.vocab.eot || ids.len() >= MAX_NEW {
                return Ok(ids);
            }
            stopped()?;
            let pos = (self.max_prompt_pos + t - p as i64)
                .min(self.max_prompt_pos + self.max_text_pos - 1);
            let mut inputs: Vec<(Cow<str>, ort::session::SessionInputValue)> = vec![
                (
                    "tokens".into(),
                    Tensor::from_array(([1usize, 1], vec![next]))
                        .map_err(err)?
                        .into(),
                ),
                (
                    "pos".into(),
                    Tensor::from_array(([1usize], vec![pos]))
                        .map_err(err)?
                        .into(),
                ),
                ("cross_add".into(), (&cross_add).into()),
            ];
            inputs.extend(past.iter().map(|(n, v)| (Cow::from(n.as_str()), v.into())));
            inputs.extend(
                cross_kv
                    .iter()
                    .map(|(n, v)| (Cow::from(n.as_str()), v.into())),
            );
            let mut out = self.step.run(inputs).map_err(err)?;
            next = next_id(&out)?;
            let presents = presents(&mut out, layers)?;
            drop(out);
            past = presents;
            t += 1;
        }
    }
}

/// Decodes of one transcript that ran to the token limit, and pieces left out.
#[derive(Default)]
struct Runs {
    away: usize,
    dropped: usize,
}

fn next_id(out: &ort::session::SessionOutputs) -> Result<i64, String> {
    let (_, ids) = out["next_ids"].try_extract_tensor::<i64>().map_err(err)?;
    ids.first()
        .copied()
        .ok_or_else(|| "OpenSpeech: no next token".into())
}

/// A decoder run's `present_{k,v}{l}` outputs, named as the next step's `past_*`.
fn presents(
    out: &mut ort::session::SessionOutputs,
    layers: usize,
) -> Result<Vec<(String, DynValue)>, String> {
    let mut past = Vec::with_capacity(2 * layers);
    for kind in ["k", "v"] {
        for l in 0..layers {
            let value = out
                .remove(format!("present_{kind}{l}"))
                .ok_or_else(|| format!("OpenSpeech: no present_{kind}{l}"))?;
            past.push((format!("past_{kind}{l}"), value));
        }
    }
    Ok(past)
}
