//! Smart mode beside the standard cleanup, on the same transcript: what it
//! changes, how often the model is asked, and the time it adds.
//!
//! Each clip is dictated through the sidecar as the Mac app does, once
//! without Smart mode and once with it. The second run replays the first
//! run's transcript, so the two differ in Smart mode alone. The result is a
//! JSON array `flow-score` reads (`--field smart`, `--field standard`).
//! Transcripts go only to `--out`.
use crate::{Result, captured_pcm, worker::Worker, write_json};
use base64::Engine;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

#[derive(clap::Args)]
pub struct Args {
    /// JSON lines of `id` and `path`, and optionally `raw`: a transcript of
    /// the clip to replay instead of recognising it again.
    #[arg(long)]
    manifest: PathBuf,
    /// The directory the manifest's paths are relative to (default: its own).
    #[arg(long)]
    audio_root: Option<PathBuf>,
    #[arg(long, default_value = "build/native-runtime")]
    runtime_dir: PathBuf,
    #[arg(long, default_value = crate::models::ENGINE)]
    engine: String,
    #[arg(long)]
    out: PathBuf,
}

/// Flags that mean Smart mode did not ask the model.
const NOT_ASKED: [&str; 4] = ["", "none", "lines", "long"];

pub fn run(args: Args) -> Result<()> {
    let root = match &args.audio_root {
        Some(root) => root.clone(),
        None => args.manifest.parent().unwrap_or(".".as_ref()).to_owned(),
    };
    let mut sidecar = Worker::new(&args.runtime_dir, "oliv-sidecar", &[])?;
    sidecar.request(
        json!({"cmd":"warm","engine":args.engine,"cleanup":true}),
        Duration::from_secs(300),
    )?;
    let mut rows = Vec::new();
    let mut flags = BTreeMap::<String, usize>::new();
    let (mut changed, mut added) = (0, Vec::new());
    for line in std::fs::read_to_string(&args.manifest)?
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
    {
        let clip: Value = serde_json::from_str(line)?;
        let id = clip["id"].as_str().ok_or("Manifest row has no id")?;
        let audio = root.join(clip["path"].as_str().ok_or("Manifest row has no path")?);
        if !audio.is_file() {
            continue;
        }
        let pcm = captured_pcm(&audio)?;
        let timeout = Duration::from_secs_f64(120.0 + 10.0 * pcm.len() as f64 / 4.0 / 16000.0);
        let mut body = json!({"cmd":"dictate","engine":args.engine,"cleanup":true,
            "remove_fillers":true,"thai_format":true,
            "pcm_b64":base64::engine::general_purpose::STANDARD.encode(&pcm)});
        if let Some(raw) = clip["raw"].as_str() {
            body["stt_text"] = json!(raw);
        }
        let standard = sidecar.request(body.clone(), timeout)?;
        let raw = standard["raw"].as_str().unwrap_or_default().to_owned();
        body["stt_text"] = json!(raw);
        body["smart"] = json!(true);
        let smart = sidecar.request(body, timeout)?;
        let text = |reply: &Value| reply["final"].as_str().unwrap_or_default().to_owned();
        let seconds = |reply: &Value| reply["t_cleanup"].as_f64().unwrap_or(0.0);
        let flag = smart["smart_flag"].as_str().unwrap_or_default().to_owned();
        let differs = text(&standard) != text(&smart);
        changed += usize::from(differs);
        if !NOT_ASKED.contains(&flag.as_str()) {
            added.push(seconds(&smart) - seconds(&standard));
        }
        println!(
            "{id}: {}; cleanup {:.2} s, with Smart mode {:.2} s; text {}",
            if flag.is_empty() { "no speech" } else { &flag },
            seconds(&standard),
            seconds(&smart),
            if differs { "changed" } else { "the same" },
        );
        *flags.entry(flag.clone()).or_default() += 1;
        rows.push(json!({"id":id,"raw":raw,"standard":text(&standard),"smart":text(&smart),
            "smart_flag":flag,"changed":differs,
            "cleanup_seconds":{"standard":seconds(&standard),"smart":seconds(&smart)},
            "standard_cleanup":{"llm_ran":standard["llm_ran"],"guardrail_flag":standard["guardrail_flag"]}}));
    }
    if rows.is_empty() {
        return Err("No recorded clips in the manifest".into());
    }
    added.sort_by(f64::total_cmp);
    let asked = added.len();
    let summary = json!({"clips":rows.len(),"model_asked":asked,"text_changed":changed,"flags":flags,
        "seconds_added_when_asked":{
            "median":added.get(asked / 2),
            "mean":(asked > 0).then(|| added.iter().sum::<f64>() / asked as f64),
            "most":added.last()}});
    println!("{summary}");
    write_json(
        &args.out,
        &json!({"engine":args.engine,"runtime_dir":args.runtime_dir,"manifest":args.manifest,
            "summary":summary,"results":rows}),
    )
}
