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
//! A second addition: asked to ([`Options::plain`]), a window is decoded a
//! second time from the same encoder run for plain words, without
//! punctuation and capitals. Asked for those, the decoder writes English
//! said inside Thai less well (`Pool Request`, `Bill` for build, or Thai
//! letters); the plain words are the better transcript, and the first
//! decode says where the speaker paused and which words are acronyms
//! ([`merge`]).
//!
//! # What a caller does
//!
//! Every OLIV app (Mac, iPhone, Windows) types the same words this way:
//!
//! - A dictation: decode with `Options { plain: true, ..Default::default() }`
//!   and type [`Transcript::dictation`]. Where memory allows, load a second
//!   step graph once ([`Engine::load_beside`]): the two decodes then run at
//!   the same time, with the same words.
//! - A live preview: decode once with `Options { pnc: false,
//!   ..Default::default() }` and show [`Transcript::text`]: the same plain
//!   words, at the cost of one decode.
//!
//! ONNX Runtime is loaded at run time from a dynamic library ([`init`]).

pub mod merge;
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
    /// Decode each window once more without punctuation and capitals, from
    /// the same encoder run ([`Transcript::plain`]). It costs a second
    /// decode, not a second encoder run; with [`Engine::load_beside`] the
    /// second decode runs beside the first.
    pub plain: bool,
}
impl Default for Options {
    fn default() -> Self {
        Self {
            language: None,
            pnc: true,
            itn: false,
            plain: false,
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
    /// The same audio decoded for plain words, when [`Options::plain`] asked.
    pub plain: Option<String>,
}

impl Transcript {
    /// What OLIV types for a dictation, trimmed. With [`Options::plain`]:
    /// the plain words with the pauses, acronyms and names of [`Transcript::text`]
    /// ([`merge`]), unless the dictation is English alone, which is typed
    /// as decoded, a sentence with its capital and stop. Without it:
    /// [`Transcript::text`].
    pub fn dictation(&self) -> String {
        match &self.plain {
            Some(words) if !merge::english_alone(&self.text) => {
                let words = merge::with_pauses(words, &self.text);
                let words = merge::with_acronyms(&words, &self.text);
                merge::with_names(&words, &self.text).trim().to_string()
            }
            _ => self.text.trim().to_string(),
        }
    }
}

struct Vocab {
    ids: std::collections::HashMap<String, i64>,
    text0: u32,
    eot: i64,
}

/// The decoder's two graphs: the prompt at once, then one token per step.
struct Decoder {
    prefill: Session,
    step: Session,
}

/// What a decode needs to know of the model besides its graphs.
struct Shape {
    eot: i64,
    layers: usize,
    max_prompt_pos: i64,
    max_text_pos: i64,
}

pub struct Engine {
    tokenizer: sp::Tokenizer,
    vocab: Vocab,
    encoder: Session,
    cross: Session,
    decoder: Decoder,
    /// A second step graph, so the plain decode ([`Options::plain`]) runs
    /// its steps at the same time as the first decode instead of after it.
    beside: Option<Session>,
    shape: Shape,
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
            decoder: Decoder {
                prefill: session(&model_dir.join(GRAPHS[2]), threads)?,
                step: session(&model_dir.join(GRAPHS[3]), threads)?,
            },
            beside: None,
            shape: Shape {
                eot: vocab.eot,
                layers: dim("n_layers")? as usize,
                max_prompt_pos: dim("max_prompt_pos")?,
                max_text_pos: dim("max_text_pos")?,
            },
            vocab,
        })
    }

    /// Load a second copy of the decoder's step graph from `model_dir`, run
    /// with `threads`, so the two decodes of a dictation
    /// ([`Options::plain`]) take their steps at the same time instead of one
    /// after the other. The words are the same; it costs the memory of one
    /// more graph (about 0.2 GB).
    pub fn load_beside(&mut self, model_dir: &Path, threads: usize) -> Result<(), String> {
        self.beside = Some(session(&model_dir.join(GRAPHS[3]), threads.max(1))?);
        Ok(())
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
        stop: &(dyn Fn() -> bool + Sync),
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
        stop: &(dyn Fn() -> bool + Sync),
    ) -> Result<Transcript, String> {
        let mut prompts = vec![self.prompt(options)?];
        if options.plain {
            prompts.push(self.prompt(&Options {
                pnc: false,
                ..options.clone()
            })?);
        }
        let cuts = window::windows(x);
        let mut tokens = Vec::new();
        let mut plain = Vec::new();
        let mut runs = Runs::default();
        for &(a, b) in &cuts {
            let mut decodes = self
                .piece(&x[a..b], &prompts, HALVINGS, &mut runs, stop)?
                .into_iter();
            tokens.extend(decodes.next().unwrap_or_default());
            plain.extend(decodes.next().unwrap_or_default());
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
        let text0 = self.vocab.text0;
        let written = |ids: &mut dyn Iterator<Item = u32>| -> Vec<u32> {
            ids.filter(|v| *v >= 256 && !(512..text0).contains(v))
                .collect()
        };
        let kept = written(&mut tokens.iter().copied());
        let plain = options.plain.then(|| {
            self.tokenizer
                .decode(&written(&mut plain.iter().map(|v| *v as u32)))
        });
        Ok(Transcript {
            text: self.tokenizer.decode(&kept),
            plain,
            language,
            windows: cuts.len(),
            capped: runs.away > 0,
            dropped: runs.dropped,
            tokens,
        })
    }

    /// The tokens of one stretch of audio, one list for each prompt. A
    /// greedy decode can fall into repeating a phrase until the token limit,
    /// and the words of the whole window are lost to it (seen on a 28 s
    /// window of continuous speech).
    /// Such a stretch is decoded again as two halves that meet in a pause,
    /// at most `halvings` times over; a piece that still runs away is left
    /// out rather than typed.
    fn piece(
        &mut self,
        x: &[f32],
        prompts: &[Vec<i64>],
        halvings: usize,
        runs: &mut Runs,
        stop: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<Vec<i64>>, String> {
        let decodes = self.window(x, prompts, stop)?;
        let ended = |t: &Vec<i64>| t.len() < MAX_NEW || t.last() == Some(&self.vocab.eot);
        if decodes.iter().all(ended) {
            return Ok(decodes);
        }
        runs.away += 1;
        if halvings == 0 || x.len() < 2 * PIECE_LEAST {
            runs.dropped += 1;
            return Ok(vec![Vec::new(); prompts.len()]);
        }
        let cut = window::split(x).clamp(PIECE_LEAST, x.len() - PIECE_LEAST);
        let mut decodes = self.piece(&x[..cut], prompts, halvings - 1, runs, stop)?;
        let rest = self.piece(&x[cut..], prompts, halvings - 1, runs, stop)?;
        for (tokens, more) in decodes.iter_mut().zip(rest) {
            tokens.extend(more);
        }
        Ok(decodes)
    }

    /// One window: encoder, cross-attention keys and values, then greedy
    /// decoding (prefill on the prompt, one token per step) once for each
    /// prompt.
    fn window(
        &mut self,
        x: &[f32],
        prompts: &[Vec<i64>],
        stop: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<Vec<i64>>, String> {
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
        let mut cross_kv: Vec<(String, DynValue)> = Vec::with_capacity(2 * self.shape.layers);
        for kind in ["k", "v"] {
            for l in 0..self.shape.layers {
                let name = format!("cross_{kind}{l}");
                let value = take(&mut cross, &name)?;
                cross_kv.push((name, value));
            }
        }
        drop(cross);
        let shape = &self.shape;
        if let ([first, second], Some(beside)) = (prompts, self.beside.as_mut()) {
            // Both prompts through the prefill graph, then the two decodes'
            // steps at once, each on its own step graph: the same tokens as
            // one decode after the other, in about the time of one.
            stopped()?;
            let main = &mut self.decoder;
            let a = prefill(&mut main.prefill, shape, first, &cross_add, &cross_kv)?;
            let b = prefill(&mut main.prefill, shape, second, &cross_add, &cross_kv)?;
            let step = &mut main.step;
            let (a, b) = std::thread::scope(|s| {
                let other = s.spawn(|| steps(beside, shape, b, &cross_add, &cross_kv, stop));
                let a = steps(step, shape, a, &cross_add, &cross_kv, stop);
                (a, other.join())
            });
            let b = b.map_err(|_| "OpenSpeech: a decode failed".to_string())?;
            return Ok(vec![a?, b?]);
        }
        let mut decodes = Vec::with_capacity(prompts.len());
        for prompt in prompts {
            stopped()?;
            decodes.push(generate(
                &mut self.decoder,
                shape,
                prompt,
                &cross_add,
                &cross_kv,
                stop,
            )?);
        }
        Ok(decodes)
    }
}

/// Greedy decoding of one prompt over a window's cross-attention values.
fn generate(
    decoder: &mut Decoder,
    shape: &Shape,
    prompt: &[i64],
    cross_add: &DynValue,
    cross_kv: &[(String, DynValue)],
    stop: &(dyn Fn() -> bool + Sync),
) -> Result<Vec<i64>, String> {
    let first = prefill(&mut decoder.prefill, shape, prompt, cross_add, cross_kv)?;
    steps(&mut decoder.step, shape, first, cross_add, cross_kv, stop)
}

/// Where a decode stands after its prompt: the prompt's length, the first
/// generated token and the decoder's past keys and values.
struct Prefilled {
    p: usize,
    next: i64,
    past: Vec<(String, DynValue)>,
}

/// The prompt through the prefill graph.
fn prefill(
    graph: &mut Session,
    shape: &Shape,
    prompt: &[i64],
    cross_add: &DynValue,
    cross_kv: &[(String, DynValue)],
) -> Result<Prefilled, String> {
    let p = prompt.len();
    let mut inputs: Vec<(Cow<str>, ort::session::SessionInputValue)> = vec![
        (
            "tokens".into(),
            Tensor::from_array(([1usize, p], prompt.to_vec()))
                .map_err(err)?
                .into(),
        ),
        ("cross_add".into(), cross_add.into()),
    ];
    inputs.extend(
        cross_kv
            .iter()
            .map(|(n, v)| (Cow::from(n.as_str()), v.into())),
    );
    let mut out = graph.run(inputs).map_err(err)?;
    let next = next_id(&out)?;
    let past = presents(&mut out, shape.layers)?;
    Ok(Prefilled { p, next, past })
}

/// One token per step graph run from where the prefill left the decode,
/// until `<|eot|>` or the token limit.
fn steps(
    graph: &mut Session,
    shape: &Shape,
    from: Prefilled,
    cross_add: &DynValue,
    cross_kv: &[(String, DynValue)],
    stop: &(dyn Fn() -> bool + Sync),
) -> Result<Vec<i64>, String> {
    let stopped = || {
        if stop() {
            Err(STOPPED.to_string())
        } else {
            Ok(())
        }
    };
    let Prefilled {
        p,
        mut next,
        mut past,
    } = from;
    let layers = shape.layers;
    let mut ids = Vec::new();
    let mut t = p as i64;
    loop {
        ids.push(next);
        if next == shape.eot || ids.len() >= MAX_NEW {
            return Ok(ids);
        }
        stopped()?;
        let pos = (shape.max_prompt_pos + t - p as i64)
            .min(shape.max_prompt_pos + shape.max_text_pos - 1);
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
            ("cross_add".into(), cross_add.into()),
        ];
        inputs.extend(past.iter().map(|(n, v)| (Cow::from(n.as_str()), v.into())));
        inputs.extend(
            cross_kv
                .iter()
                .map(|(n, v)| (Cow::from(n.as_str()), v.into())),
        );
        let mut out = graph.run(inputs).map_err(err)?;
        next = next_id(&out)?;
        let presents = presents(&mut out, layers)?;
        drop(out);
        past = presents;
        t += 1;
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

#[cfg(test)]
mod tests {
    use super::*;

    fn heard(text: &str, plain: Option<&str>) -> Transcript {
        Transcript {
            text: text.into(),
            language: None,
            windows: 1,
            capped: false,
            dropped: 0,
            tokens: Vec::new(),
            plain: plain.map(str::to_string),
        }
    }

    #[test]
    fn a_dictation_types_the_plain_words_with_the_pauses_and_acronyms() {
        let t = heard(
            " ช่วยเปิด Pool Request ให้หน่อยครับ แล้วค่อย Merge ตอน CI ผ่าน ",
            Some(" ช่วยเปิด pull request ให้หน่อยครับแล้วค่อย merge ตอน ci ผ่าน "),
        );
        assert_eq!(
            t.dictation(),
            "ช่วยเปิด pull request ให้หน่อยครับ แล้วค่อย merge ตอน CI ผ่าน"
        );
    }

    #[test]
    fn a_dictation_keeps_the_spelling_of_names() {
        let t = heard(
            " พรุ่งนี้อัปเดต JavaScript บน GitHub ด้วยนะ ",
            Some(" พรุ่งนี้อัปเดต java script บน github ด้วยนะ "),
        );
        assert_eq!(t.dictation(), "พรุ่งนี้อัปเดต JavaScript บน GitHub ด้วยนะ");
    }

    #[test]
    fn english_alone_is_typed_with_its_capitals_and_stop() {
        let t = heard(
            " Please send the draft by Friday. ",
            Some(" please send the draft by friday "),
        );
        assert_eq!(t.dictation(), "Please send the draft by Friday.");
    }

    #[test]
    fn without_the_plain_decode_the_text_is_typed() {
        assert_eq!(heard(" ไว้คุยกันใหม่ ", None).dictation(), "ไว้คุยกันใหม่");
    }
}
