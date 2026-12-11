//! Evaluation only: transcribe a benchmark manifest (JSON lines with "id",
//! "path", "reference") with this crate, one clip at a time, into an
//! `oliv-dev eval`-shaped file, decoding audio with ffmpeg the way the
//! benchmark's OpenSpeech runner did. Prints counts only, never text.
//!
//! transcribe_manifest MODEL_DIR TOKENIZER ORT_DYLIB MANIFEST OUT [THREADS] [LIMIT]
//!
//! `OLIV_OPENSPEECH_PLAIN=1` decodes as OLIV does for a dictation
//! (`Options::plain`) and writes `Transcript::dictation`: the words an OLIV
//! app types before its text rules, and each decode beside it (`punctuated`,
//! `plain`). Without it, the punctuated decode.
use serde_json::{Value, json};
use std::io::BufRead;
use std::time::Instant;

fn pcm(path: &str) -> Vec<f32> {
    let out = std::process::Command::new("ffmpeg")
        .args([
            "-v", "error", "-nostdin", "-i", path, "-ar", "16000", "-ac", "1", "-f", "f32le", "-t",
            "601", "-",
        ])
        .output()
        .expect("ffmpeg");
    assert!(out.status.success(), "ffmpeg failed");
    out.stdout
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| f32::from_le_bytes(*c))
        .collect()
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let threads = a.get(6).map(|t| t.parse().unwrap()).unwrap_or(10);
    let limit: usize = a.get(7).map(|t| t.parse().unwrap()).unwrap_or(0);
    oliv_openspeech::init(std::path::Path::new(&a[3])).unwrap();
    let t = Instant::now();
    let mut engine = oliv_openspeech::Engine::load(a[1].as_ref(), a[2].as_ref(), threads).unwrap();
    let load_s = t.elapsed().as_secs_f64();
    let rows: Vec<Value> = std::io::BufReader::new(std::fs::File::open(&a[4]).unwrap())
        .lines()
        .map(Result::unwrap)
        .filter(|l| !l.trim().is_empty() && !l.starts_with('#'))
        .map(|l| serde_json::from_str(&l).unwrap())
        .take(if limit > 0 { limit } else { usize::MAX })
        .collect();
    let plain = std::env::var("OLIV_OPENSPEECH_PLAIN").as_deref() == Ok("1");
    let options = oliv_openspeech::Options {
        plain,
        ..Default::default()
    };
    let (mut clips, mut audio_s, mut decode_s, mut capped, mut dropped) =
        (Vec::new(), 0.0, 0.0, 0, 0);
    for (i, r) in rows.iter().enumerate() {
        let x = pcm(r["path"].as_str().unwrap());
        let t = Instant::now();
        let out = engine.transcribe(&x, &options).unwrap();
        let dt = t.elapsed().as_secs_f64();
        decode_s += dt;
        audio_s += x.len() as f64 / 16000.0;
        capped += usize::from(out.capped);
        dropped += out.dropped;
        let text = out.dictation();
        let id = r["id"].as_str().unwrap();
        let bucket: String = id.chars().take_while(|c| c.is_ascii_lowercase()).collect();
        clips.push(json!({"id": id, "bucket": if bucket.is_empty() { id.to_string() } else { bucket },
            "difficulty": r.get("difficulty"), "reference": r["reference"], "keywords": r.get("keywords").cloned().unwrap_or(json!([])),
            "raw": text, "final": text, "punctuated": out.text, "plain": out.plain,
            "audio_s": x.len() as f64 / 16000.0, "latency_s": dt,
            "windows": out.windows, "language": out.language}));
        if (i + 1) % 50 == 0 {
            eprintln!(
                "{}/{} clips, RTF {:.3}",
                i + 1,
                rows.len(),
                decode_s / audio_s
            );
        }
    }
    let label = if plain {
        "openspeech-rust-int8-plain"
    } else {
        "openspeech-rust-int8"
    };
    let report = json!({"label": label, "runtime": "oliv-openspeech", "engine": "visai-openspeech-int8",
        "cleanup_model": null, "manifest": a[4], "model_load_s": load_s, "audio_s": audio_s, "decode_s": decode_s,
        "threads": threads, "latency_scope": "ASR only, one clip at a time", "metric_version": "newmm_nfc_v1",
        "clips": clips, "missing": []});
    std::fs::write(&a[5], serde_json::to_vec_pretty(&report).unwrap()).unwrap();
    drop(engine);
    oliv_openspeech::shutdown();
    eprintln!(
        "done: {} clips, {audio_s:.0} s audio, decode {decode_s:.1} s, load {load_s:.1} s, capped {capped}, dropped {dropped}",
        rows.len()
    );
}
