//! Local sidecar ordering. Formatting commands split before cleanup, with
//! Thai formatting after the segments are rejoined, matching the Mac app.
//!
//! Smart mode, where the model trained for it is installed, comes first: it
//! turns the transcript into the lines the speaker meant (see
//! [`crate::rewrite`]) and each line then takes the same path as any other
//! dictation. Without that model the older Smart mode runs last, on the
//! finished text.
use crate::dictate::{Options, Outcome};
use crate::flow::Smart;
use crate::llm::Llm;
use crate::pyu::{is_blank, strip};
use serde::Serialize;

#[derive(Clone, Debug, Default, Serialize)]
pub struct LocalOutcome {
    #[serde(flatten)]
    pub outcome: Outcome,
    pub format_commands_fired: usize,
    /// See `commands::around`.
    #[serde(skip)]
    pub breaks: (String, String),
}

pub fn clean(
    text: &str,
    duration: Option<f64>,
    opts: &Options,
    format: bool,
    llm: &dyn Llm,
) -> LocalOutcome {
    let t = crate::hallucination::strip_foreign(text);
    let reason = if !is_blank(text) && is_blank(&t) {
        Some("no_speech")
    } else if !is_blank(&t) && crate::hallucination::text_hallucination(&t) {
        Some("hallucination")
    } else if crate::audio::implausible_length(&t, duration) {
        Some("too_long")
    } else {
        None
    };
    if let Some(reason) = reason {
        return LocalOutcome {
            outcome: Outcome {
                no_speech: true,
                gate_reason: reason.to_string(),
                ..Default::default()
            },
            ..Default::default()
        };
    }
    let smart = opts.smart && opts.cleanup;
    if smart && !is_blank(&t) {
        // The trained model reads the transcript as it was heard, hesitations
        // and all: they are what tells it where the speaker started over.
        let listed = crate::rewrite::shortlist(&t, &opts.effective_vocabulary());
        if let Some(meant) = crate::rewrite::apply(&t, &listed, llm) {
            return rewritten(&t, &meant, opts, format, llm);
        }
    }
    let mut out = standard(t, opts, format, llm, opts.effective_vocabulary());
    if smart && !is_blank(&out.outcome.final_text) {
        // No trained model here: the older Smart mode, on the standard text.
        let meant = crate::flow::apply(&out.outcome.final_text, llm);
        out.outcome.final_text = meant.text;
        out.outcome.smart_flag = meant.flag.to_string();
    }
    out
}

/// What the trained Smart mode made of `transcript`, through the standard
/// path: each line on its own, a list item's number kept in front of it.
fn rewritten(
    transcript: &str,
    meant: &Smart,
    opts: &Options,
    format: bool,
    llm: &dyn Llm,
) -> LocalOutcome {
    let lines: Vec<&str> = if meant.text == transcript {
        vec![transcript]
    } else {
        meant.text.split('\n').collect()
    };
    let mut out = LocalOutcome::default();
    let mut text = Vec::with_capacity(lines.len());
    // The model read the transcript and answered (whatever was kept of it).
    let answered = !matches!(
        meant.flag,
        "none" | "lines" | "long" | "error->standard" | "unfinished->standard"
    );
    for line in &lines {
        let (number, body) = if lines.len() > 1 {
            numbered(line)
        } else {
            ("", *line)
        };
        // The model read the transcript with the vocabulary before it and
        // wrote the terms it found. The standard path is not told of the
        // vocabulary again: it writes a term over ordinary words that sound
        // like one (`ทุกคืน` as `token`), words the model was shown the term
        // for and left alone.
        let vocabulary = if answered {
            Vec::new()
        } else {
            opts.effective_vocabulary()
        };
        let one = standard(body.to_string(), opts, format, llm, vocabulary);
        out.format_commands_fired += one.format_commands_fired;
        let (all, o) = (&mut out.outcome, one.outcome);
        all.llm_ran |= o.llm_ran;
        all.dict_hits += o.dict_hits;
        all.vocab_fired += o.vocab_fired;
        all.fillers_removed += o.fillers_removed;
        all.replacements_fired += o.replacements_fired;
        all.thai_format_fired += o.thai_format_fired;
        if all.gate_reason.is_empty() {
            all.gate_reason = o.gate_reason;
        }
        if all.guardrail_flag.is_empty() {
            all.guardrail_flag = o.guardrail_flag;
        }
        if o.cleanup_error.is_some() {
            all.cleanup_error = o.cleanup_error;
        }
        text.push(format!(
            "{number}{}",
            crate::rewrite::percent(&o.final_text)
        ));
    }
    out.outcome.final_text = text.join("\n");
    out.outcome.smart_flag = meant.flag.to_string();
    out
}

/// `3. ` at the head of a list line, and the item after it.
fn numbered(line: &str) -> (&str, &str) {
    let digits = line.bytes().take_while(u8::is_ascii_digit).count();
    if (1..=2).contains(&digits) && line[digits..].starts_with(". ") {
        line.split_at(digits + 2)
    } else {
        ("", line)
    }
}

/// The standard path on a transcript that passed the gates.
fn standard(
    mut t: String,
    opts: &Options,
    format: bool,
    llm: &dyn Llm,
    vocabulary: Vec<String>,
) -> LocalOutcome {
    let mut out = LocalOutcome::default();
    let mut across_fillers = Default::default();
    if opts.remove_fillers && !is_blank(&t) {
        if opts.thai_format {
            across_fillers = crate::thai_format::words_across_fillers(&t);
        }
        (t, out.outcome.fillers_removed) = crate::fillers::remove_fillers(&t);
    }
    let (segments, separators) = if format && !is_blank(&t) {
        crate::commands::split(&t)
    } else {
        (vec![t], vec![])
    };
    out.format_commands_fired = separators.len();
    let mut cleaned = Vec::new();
    for mut segment in segments {
        let ran_cleanup = opts.cleanup && !is_blank(&segment);
        let mut corrected = Vec::new();
        if ran_cleanup {
            let r = crate::pipeline::clean_ex_screen(
                &segment,
                &vocabulary,
                &opts.dictionary,
                &opts.replacements,
                &opts.screen_terms,
                opts.prompt,
                llm,
            );
            segment = r.text;
            corrected = r.corrected;
            out.outcome.llm_ran |= r.llm_ran;
            out.outcome.dict_hits += r.dict_hits;
            out.outcome.vocab_fired += r.vocab_fired;
            if out.outcome.gate_reason.is_empty() {
                out.outcome.gate_reason = r.gate_reason;
            }
            if out.outcome.guardrail_flag.is_empty() {
                out.outcome.guardrail_flag = r.guardrail_flag;
            }
            if r.llm_error.is_some() {
                out.outcome.cleanup_error = r.llm_error;
            }
        }
        if crate::pipeline::has_replacements(&opts.dictionary, &opts.replacements, ran_cleanup)
            && !is_blank(&segment)
        {
            let (s, n) = crate::pipeline::apply_replacements(
                &segment,
                &opts.dictionary,
                &opts.replacements,
                ran_cleanup.then_some(corrected.as_slice()),
            );
            segment = s;
            out.outcome.replacements_fired += n;
        }
        cleaned.push(if separators.is_empty() {
            segment
        } else {
            strip(&segment).to_string()
        });
    }
    let mut final_text = if separators.is_empty() {
        cleaned.pop().unwrap_or_default()
    } else {
        out.breaks = crate::commands::around(&cleaned, &separators);
        crate::commands::join(&cleaned, &separators)
    };
    if opts.thai_format && !is_blank(&final_text) {
        (final_text, out.outcome.thai_format_fired) =
            crate::thai_format::format_dictation(&final_text, &across_fillers);
    }
    out.outcome.final_text = final_text;
    out
}
