//! Long dictations: does the whole text come back, and the same every time?
//!
//! Each clip is decoded several times by the recogniser alone, then dictated
//! once through the sidecar as the Mac app does. Per clip: whether the
//! decodes agree, how long they took, the decode passes its 30 s windows
//! needed, the character error rate against the reference, and whether the
//! reference's closing words are there. Transcripts go only to `--out`.
use crate::{Result, captured_pcm, metrics, worker::Worker, write_json};
use base64::Engine;
use serde_json::{Value, json};
use std::path::PathBuf;
use std::time::{Duration, Instant};

#[derive(clap::Args)]
pub struct Args {
    /// JSON lines of `id`, `path`, `reference` and, optionally, `tail`: the
    /// reference's closing words (otherwise its last 30 characters).
    #[arg(long)]
    manifest: PathBuf,
    /// The directory the manifest's paths are relative to (default: its own).
    #[arg(long)]
    audio_root: Option<PathBuf>,
    #[arg(long, default_value = "build/native-runtime")]
    runtime_dir: PathBuf,
    #[arg(long, default_value = "typhoon-turbo-mlx")]
    engine: String,
    /// Decodes of each clip by the recogniser alone.
    #[arg(long, default_value_t = 3)]
    runs: usize,
    /// Dictate with cleanup on, as the app does by default.
    #[arg(long)]
    cleanup: bool,
    #[arg(long)]
    out: PathBuf,
}

/// Letters and digits only, for comparing what was said.
fn letters(text: &str) -> Vec<char> {
    oliv_pipeline::metrics::normalize(text)
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect()
}

/// Whether `tail` is among the last words of `text`: within a third of its
/// characters, and no further from the end than its own length or 30 letters.
fn ends_with(text: &str, tail: &str) -> bool {
    let (text, tail) = (letters(text), letters(tail));
    if tail.is_empty() || text.len() < tail.len() {
        return false;
    }
    (0..=tail.len().max(30).min(text.len() - tail.len())).any(|after| {
        let end = text.len() - after;
        3 * metrics::distance(&tail, &text[end - tail.len()..end]) <= tail.len()
    })
}

fn tail_of(row: &Value, reference: &str) -> String {
    match row["tail"].as_str() {
        Some(tail) => tail.to_owned(),
        None => {
            let all = letters(reference);
            all[all.len().saturating_sub(30)..].iter().collect()
        }
    }
}

struct Clip {
    id: String,
    audio: PathBuf,
    reference: String,
    tail: String,
}

fn clips(args: &Args) -> Result<Vec<Clip>> {
    let root = match &args.audio_root {
        Some(root) => root.clone(),
        None => args.manifest.parent().unwrap_or(".".as_ref()).to_owned(),
    };
    let mut clips = Vec::new();
    for line in std::fs::read_to_string(&args.manifest)?
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
    {
        let row: Value = serde_json::from_str(line)?;
        let field = |name: &str| {
            row[name]
                .as_str()
                .ok_or(format!("Manifest row has no {name}"))
        };
        let audio = root.join(field("path")?);
        // A kit is recorded a few clips at a time.
        if !audio.is_file() {
            continue;
        }
        let reference = field("reference")?.to_owned();
        clips.push(Clip {
            id: field("id")?.to_owned(),
            audio,
            tail: tail_of(&row, &reference),
            reference,
        });
    }
    if clips.is_empty() {
        return Err("No recorded clips in the manifest".into());
    }
    Ok(clips)
}

fn cer(reference: &str, text: &str) -> f64 {
    metrics::score(reference, text, &[])["cer"]
        .as_f64()
        .unwrap_or(1.0)
}

pub fn run(args: Args) -> Result<()> {
    let clips = clips(&args)?;
    let mut rows = Vec::new();

    let mut recogniser = Worker::new(&args.runtime_dir, "oliv-inference", &[])?;
    recogniser.request(
        json!({"cmd":"stt_load","engine":args.engine}),
        Duration::from_secs(300),
    )?;
    for clip in &clips {
        let seconds = captured_pcm(&clip.audio)?.len() as f64 / 4.0 / 16000.0;
        let (mut texts, mut times, mut decodes) = (Vec::new(), Vec::new(), Vec::new());
        for _ in 0..args.runs.max(1) {
            let start = Instant::now();
            let reply = recogniser.request(
                json!({"cmd":"stt","engine":args.engine,"wav_path":clip.audio}),
                Duration::from_secs_f64(120.0 + 10.0 * seconds),
            )?;
            times.push(start.elapsed().as_secs_f64());
            texts.push(reply["text"].as_str().unwrap_or_default().to_owned());
            decodes.push(reply["decode"].clone());
        }
        let identical = texts.iter().all(|t| *t == texts[0]);
        let errors: Vec<f64> = texts.iter().map(|t| cer(&clip.reference, t)).collect();
        let tails: Vec<bool> = texts.iter().map(|t| ends_with(t, &clip.tail)).collect();
        println!(
            "{}: {seconds:.1} s; {} decodes {}; {:.1}-{:.1} s; CER {:.3}-{:.3}; ending in {}/{}; passes {} for {} windows",
            clip.id,
            texts.len(),
            if identical { "identical" } else { "DIFFER" },
            times.iter().copied().fold(f64::INFINITY, f64::min),
            times.iter().copied().fold(0.0, f64::max),
            errors.iter().copied().fold(f64::INFINITY, f64::min),
            errors.iter().copied().fold(0.0, f64::max),
            tails.iter().filter(|t| **t).count(),
            tails.len(),
            decodes[0]["passes"],
            decodes[0]["windows"],
        );
        rows.push(
            json!({"id":clip.id,"seconds":seconds,"reference":clip.reference,
            "decodes":{"identical":identical,"seconds":times,"cer":errors,"ending":tails,
                "decode":decodes,"texts":texts}}),
        );
    }
    drop(recogniser);

    let start_sidecar = || -> Result<Worker> {
        let mut sidecar = Worker::new(&args.runtime_dir, "oliv-sidecar", &[])?;
        sidecar.request(
            json!({"cmd":"warm","engine":args.engine,"cleanup":args.cleanup}),
            Duration::from_secs(300),
        )?;
        Ok(sidecar)
    };
    let mut sidecar = start_sidecar()?;
    for (clip, row) in clips.iter().zip(&mut rows) {
        let pcm = captured_pcm(&clip.audio)?;
        let seconds = pcm.len() as f64 / 4.0 / 16000.0;
        let start = Instant::now();
        let reply = sidecar.request(
            json!({"cmd":"dictate","engine":args.engine,"cleanup":args.cleanup,
                "pcm_b64":base64::engine::general_purpose::STANDARD.encode(&pcm)}),
            Duration::from_secs_f64(120.0 + 10.0 * seconds),
        );
        let took = start.elapsed().as_secs_f64();
        row["dictation"] = match reply {
            Ok(reply) => {
                let text = reply["final"].as_str().unwrap_or_default();
                let raw = reply["raw"].as_str().unwrap_or_default();
                println!(
                    "{}: dictated in {took:.1} s (recogniser {:.1}, cleanup {:.1}); CER {:.3}; ending {}; cleanup {}",
                    clip.id,
                    reply["t_stt"].as_f64().unwrap_or(0.0),
                    reply["t_cleanup"].as_f64().unwrap_or(0.0),
                    cer(&clip.reference, raw),
                    if ends_with(text, &clip.tail) {
                        "there"
                    } else {
                        "MISSING"
                    },
                    reply["guardrail_flag"]
                        .as_str()
                        .filter(|flag| !flag.is_empty())
                        .unwrap_or("off"),
                );
                json!({"ok":true,"seconds":took,"t_stt":reply["t_stt"],"t_cleanup":reply["t_cleanup"],
                    "cer":cer(&clip.reference, raw),"ending":ends_with(text, &clip.tail),
                    "llm_ran":reply["llm_ran"],"guardrail_flag":reply["guardrail_flag"],
                    "raw":raw,"final":text})
            }
            Err(error) => {
                println!("{}: NO TEXT after {took:.1} s", clip.id);
                // A request that timed out leaves the sidecar unusable.
                sidecar = start_sidecar()?;
                json!({"ok":false,"seconds":took,"error":error})
            }
        };
    }

    let count = |test: &dyn Fn(&Value) -> bool| rows.iter().filter(|r| test(r)).count();
    let summary = json!({"clips":rows.len(),
        "decodes_identical":count(&|r| r["decodes"]["identical"] == true),
        "decodes_with_the_ending":count(&|r| r["decodes"]["ending"].as_array().is_some_and(|a| a.iter().all(|e| *e == true))),
        "windows_decoded_again":count(&|r| r["decodes"]["decode"].as_array().is_some_and(|a| a.iter().any(|d| d["passes"] != d["windows"]))),
        "windows_cut_at_the_limit":count(&|r| r["decodes"]["decode"].as_array().is_some_and(|a| a.iter().any(|d| d["limited"].as_u64().unwrap_or(0) > 0))),
        "dictations_with_text":count(&|r| r["dictation"]["ok"] == true),
        "dictations_with_the_ending":count(&|r| r["dictation"]["ending"] == true)});
    println!("{summary}");
    write_json(
        &args.out,
        &json!({"engine":args.engine,"runs":args.runs,"cleanup":args.cleanup,
            "runtime_dir":args.runtime_dir,"manifest":args.manifest,"summary":summary,"clips":rows}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_ending_is_found_despite_small_differences() {
        let said = "ฝนตกหนักทั้งคืน แล้วตอนเช้าถนนหน้าบ้านก็แห้งสนิทครับ";
        assert!(ends_with(said, "ถนนหน้าบ้านก็แห้งสนิทครับ"));
        // A misheard syllable, spacing and a trailing word.
        assert!(ends_with(
            "แล้วตอนเช้าถนนหน้าบ้าน ก็แห้งสนิดครับ ครับ",
            "ถนนหน้าบ้านก็แห้งสนิทครับ"
        ));
        // Closing words that a short sentence follows.
        assert!(ends_with(said, "ตอนเช้า"));
        // The last sentence never came back.
        assert!(!ends_with("ฝนตกหนักทั้งคืน", "ถนนหน้าบ้านก็แห้งสนิทครับ"));
        // Words from the start of a long text are not its ending.
        let long = format!("ขอบคุณทุกคน{}จบแล้วครับ", "ก".repeat(60));
        assert!(!ends_with(&long, "ขอบคุณทุกคน"));
        assert!(!ends_with("", "ครับ"));
        assert!(!ends_with("ครับ", ""));
    }

    #[test]
    fn a_manifest_without_closing_words_uses_the_end_of_the_reference() {
        let reference = "ก".repeat(50) + "ขอบคุณครับ";
        let tail = tail_of(&json!({}), &reference);
        assert_eq!(tail.chars().count(), 30);
        assert!(tail.ends_with("ขอบคุณครับ"));
        assert_eq!(tail_of(&json!({"tail":"จบ"}), &reference), "จบ");
    }
}
