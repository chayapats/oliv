//! The trained Smart mode rewrite, off line: which vocabulary terms a
//! transcript is shown with, and what the app keeps of a model's answer. Both
//! are the library's own code, so a measurement made here is of what ships.
use crate::{Result, read_json, write_json};
use oliv_pipeline::rewrite::{content, settle, shortlist, worth_asking};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::PathBuf;

#[derive(clap::Args)]
pub struct Args {
    /// JSON lines of `id` and `raw` (the transcript), and optionally `terms`
    /// (that case's own vocabulary). With `--terms`: writes, for each, the
    /// terms the model is shown, the request and whether the model would be
    /// asked at all.
    #[arg(long)]
    cases: Option<PathBuf>,
    /// One vocabulary term a line.
    #[arg(long)]
    terms: Option<PathBuf>,
    /// A JSON array of `id`, `raw`, `model` (the model's answer) and `listed`
    /// (the terms it was shown): writes what the app keeps of each answer as
    /// `settled`, with its `flag`.
    #[arg(long)]
    answers: Option<PathBuf>,
    /// JSON lines of `said` and `term`: writes how far apart each pair sounds
    /// (`apart`; `vowels` with vowels heard too, from the sounds `heard` and
    /// `term_heard`).
    #[arg(long)]
    pairs: Option<PathBuf>,
    /// JSON lines of `id`, `before` and `after` (a text and its cleanup):
    /// writes where Latin was written over Thai, and how far apart the two sound.
    #[arg(long)]
    edits: Option<PathBuf>,
    #[arg(long)]
    out: PathBuf,
}

pub fn run(args: Args) -> Result<()> {
    if let Some(answers) = &args.answers {
        let mut rows = read_json(answers)?;
        let mut flags: BTreeMap<String, usize> = BTreeMap::new();
        for row in rows.as_array_mut().ok_or("Answers are not an array")? {
            let text = |name: &str| row[name].as_str().unwrap_or_default().to_owned();
            let listed: Vec<String> = row["listed"]
                .as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(|t| t.as_str().map(str::to_owned))
                        .collect()
                })
                .unwrap_or_default();
            let smart = if row["asked"] == json!(false) {
                oliv_pipeline::flow::Smart {
                    text: text("raw"),
                    flag: "none",
                }
            } else {
                settle(&text("raw"), &text("model"), &listed)
            };
            *flags.entry(smart.flag.to_owned()).or_default() += 1;
            row["settled"] = smart.text.into();
            row["flag"] = smart.flag.into();
        }
        println!("{}", json!({"flags": flags}));
        return write_json(&args.out, &rows);
    }
    if let Some(edits) = &args.edits {
        let mut rows = Vec::new();
        for line in std::fs::read_to_string(edits)?
            .lines()
            .filter(|l| !l.trim().is_empty())
        {
            let case: Value = serde_json::from_str(line)?;
            let text = |name: &str| case[name].as_str().unwrap_or_default();
            for (thai, latin, far, translated) in
                oliv_pipeline::cleanup_guard::latin_over_thai(text("before"), text("after"))
            {
                rows.push(json!({"id": case["id"], "thai": thai, "latin": latin,
                    "apart": (far * 1000.0).round() / 1000.0, "translated": translated}));
            }
        }
        return write_json(&args.out, &Value::Array(rows));
    }
    if let Some(pairs) = &args.pairs {
        let mut rows = Vec::new();
        for line in std::fs::read_to_string(pairs)?
            .lines()
            .filter(|l| !l.trim().is_empty())
        {
            let mut pair: Value = serde_json::from_str(line)?;
            let (said, term) = (
                pair["said"].as_str().unwrap_or_default().to_owned(),
                pair["term"].as_str().unwrap_or_default().to_owned(),
            );
            let far = oliv_pipeline::rewrite::sound_distance(&said, &term);
            pair["apart"] = json!((far * 1000.0).round() / 1000.0);
            let vowels = oliv_pipeline::sound::vowel_apart(&said, &term);
            pair["vowels"] = json!((vowels * 1000.0).round() / 1000.0);
            pair["heard"] = json!(oliv_pipeline::sound::vowel_spelling(&said));
            pair["term_heard"] = json!(oliv_pipeline::sound::vowel_spelling(&term));
            rows.push(pair);
        }
        return write_json(&args.out, &Value::Array(rows));
    }
    let cases = args
        .cases
        .as_ref()
        .ok_or("Give --cases, --answers, --pairs or --edits")?;
    let terms: Vec<String> = match &args.terms {
        Some(path) => std::fs::read_to_string(path)?
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .map(str::to_owned)
            .collect(),
        None => Vec::new(),
    };
    let mut rows = Vec::new();
    let (mut asked, mut shown) = (0, 0);
    for line in std::fs::read_to_string(cases)?
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
    {
        let case: Value = serde_json::from_str(line)?;
        let raw = case["raw"].as_str().ok_or("Case has no raw")?;
        // A case may bring its own vocabulary (`terms`) in place of the file's.
        let own: Option<Vec<String>> = case["terms"].as_array().map(|a| {
            a.iter()
                .filter_map(|t| t.as_str().map(str::to_owned))
                .collect()
        });
        let listed = shortlist(raw, own.as_deref().unwrap_or(&terms));
        let ask = worth_asking(raw, &listed);
        asked += usize::from(ask);
        shown += listed.len();
        let words = oliv_pipeline::tokenize::word_tokenize(raw, false);
        // How close every term comes (for choosing what the model is shown).
        let vocabulary = own.as_deref().unwrap_or(&terms);
        let round = |far: f64| {
            if far > 1.0 {
                json!(null)
            } else {
                json!((far * 1000.0).round() / 1000.0)
            }
        };
        let near: Vec<Value> = oliv_pipeline::rewrite::near(raw, vocabulary)
            .iter()
            .filter(|n| n.written || n.ordinary <= 1.0 || n.unknown <= 1.0)
            .map(|n| {
                json!([
                    vocabulary[n.term],
                    n.written,
                    round(n.ordinary),
                    round(n.unknown)
                ])
            })
            .collect();
        rows.push(
            json!({"id": case["id"], "raw": raw, "listed": listed, "asked": ask, "words": words,
            "near": near, "content": content(raw, &listed)}),
        );
    }
    println!(
        "{}",
        json!({"cases": rows.len(), "asked": asked, "terms_shown": shown})
    );
    write_json(&args.out, &Value::Array(rows))
}
