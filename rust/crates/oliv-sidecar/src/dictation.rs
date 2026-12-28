//! From a recording to finished text. A long one is worked on in parts, and
//! those that are over while somebody is still speaking can be done `ahead`.
use super::{
    DisabledLlm, ENGINE, ModelLlm, heard, inference::Inference, transcribe, x1_cleanup,
    x1_guard::taken_back_between,
};
use oliv_pipeline::{audio, dictate::Options, hallucination, local, parts};
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::time::Instant;

/// What was said in a recording, or in one part of a long one.
struct Said {
    raw: String,
    /// The recording for the polisher to hear.
    pcm: Value,
    duration: Option<f64>,
    /// Somebody surely speaks in it.
    sure: bool,
    /// Why there is nothing to write, if there is not.
    nothing: Option<&'static str>,
    t_stt: f64,
}

/// What came of it.
#[derive(Clone, Default)]
struct Part {
    raw: String,
    out: local::LocalOutcome,
    /// How long the polisher worked on it.
    polishing: f64,
    t_stt: f64,
    t_cleanup: f64,
}

/// A part that was done while somebody was still speaking.
struct Done {
    /// How long it is, in samples, and what it sounds like.
    sound: (usize, u64),
    /// What the user wanted done with the text, see `wishes`.
    wishes: Value,
    part: Part,
}

/// A Mac that needs this many seconds to write down one part of a recording
/// needs about as long again for the polisher to hear it.
const SLOW: f64 = 2.0;

/// The parts of the recording that is being made, so far.
#[derive(Default)]
pub struct Ahead(VecDeque<Done>);

fn fingerprint(samples: &[f32]) -> u64 {
    let mut hasher = DefaultHasher::new();
    for sample in samples {
        sample.to_bits().hash(&mut hasher);
    }
    hasher.finish()
}

/// Everything in a request but the recording and what is about the request.
fn wishes(request: &Value) -> Value {
    let mut wishes = request.clone();
    if let Some(all) = wishes.as_object_mut() {
        all.retain(|key, _| {
            !matches!(
                key.as_str(),
                "id" | "cmd" | "pcm_b64" | "first" | "cleanup_idle_seconds"
            )
        });
    }
    wishes
}

/// `samples`: no more than `parts::LONGEST` of a recording that is worked on
/// in parts, or `None` for a text without one. `known`: what the speech model
/// wrote for them before.
fn listen(
    request: &Value,
    samples: Option<&[f32]>,
    known: Option<String>,
    inference: &Inference,
) -> Result<Said, String> {
    let mut said = Said {
        raw: String::new(),
        pcm: Value::Null,
        duration: samples.map(|s| s.len() as f64 / audio::RATE as f64),
        sure: true,
        nothing: None,
        t_stt: 0.0,
    };
    match samples.map(heard) {
        Some(Some(heard)) => (said.pcm, said.sure) = heard,
        Some(None) => {
            said.nothing = Some("silent");
            return Ok(said);
        }
        None => {}
    }
    let start = Instant::now();
    said.raw = match known {
        Some(text) => text,
        None => transcribe(request, &said.pcm, said.duration, inference)?,
    };
    said.t_stt = start.elapsed().as_secs_f64();
    if !said.sure && hallucination::only_sounds(&said.raw) {
        said.nothing = Some("noise");
    }
    Ok(said)
}

/// `one_of_many`: there is more to the recording than this.
fn write(request: &Value, said: Said, one_of_many: bool, opts: &Options, llm: &ModelLlm) -> Part {
    let start = Instant::now();
    let mut part = Part {
        t_stt: said.t_stt,
        ..Default::default()
    };
    if let Some(reason) = said.nothing {
        part.out.outcome.no_speech = true;
        part.out.outcome.gate_reason = reason.into();
        return part;
    }
    let (raw, duration, before) = (&said.raw, said.duration, llm.seconds.get());
    let format = request["format_commands"] == true;
    part.out = if request["cleanup_llm"] == false {
        local::clean(raw, duration, opts, format, &DisabledLlm)
    } else if opts.cleanup {
        let heard = x1_cleanup::recording(&said.pcm, duration);
        x1_cleanup::clean(raw, duration, heard, opts, format, llm)
    } else {
        local::clean(raw, duration, opts, format, llm)
    };
    let out = &mut part.out.outcome;
    if out.no_speech && one_of_many && said.sure && out.gate_reason == "hallucination" {
        // "Thank you for watching." at the end of what somebody dictates was
        // said, though it alone could be what the model writes for silence.
        out.no_speech = false;
        out.final_text = x1_cleanup::shorten_runs(raw).trim().into();
    }
    if !out.no_speech {
        part.raw = said.raw;
        part.polishing = llm.seconds.get() - before;
        part.t_cleanup = start.elapsed().as_secs_f64();
    }
    part
}

/// Work on the first part of what was said since the last one, once there is
/// more than one. The reply says how many samples are `done`.
pub fn ahead(
    request: &Value,
    samples: &[f32],
    opts: &Options,
    inference: &Inference,
    ahead: &mut Ahead,
) -> Result<Value, String> {
    if request["first"] == true {
        ahead.0.clear();
    }
    if samples.len() <= parts::LONGEST {
        return Ok(json!({"ok":true,"done":0}));
    }
    let samples = &samples[..parts::first_end(samples)];
    let said = listen(request, Some(samples), None, inference)?;
    let llm = ModelLlm::new(request, inference);
    ahead.0.push_back(Done {
        sound: (samples.len(), fingerprint(samples)),
        wishes: wishes(request),
        part: write(request, said, true, opts, &llm),
    });
    Ok(json!({"ok":true,"done":samples.len()}))
}

/// The whole recording, without the work that was done ahead.
pub fn finish(
    request: &Value,
    samples: Option<&[f32]>,
    opts: &Options,
    inference: &Inference,
    mut ahead: Ahead,
) -> Result<Value, String> {
    let llm = ModelLlm::new(request, inference);
    // Evaluation replay of an earlier decode of this same audio. The app never
    // sends it; silence and duration gates still use the PCM.
    let replay = request["stt_text"].as_str().map(str::to_owned);
    let replayed = replay.is_some() && samples.is_some();
    let Some(mut left) = samples.filter(|_| replay.is_none()) else {
        let said = listen(request, samples, replay, inference)?;
        return Ok(write(request, said, false, opts, &llm).reply(replayed));
    };
    // First all that was said, then the polish: that can do without a model
    // that is late.
    let wishes = wishes(request);
    let mut whole = Vec::new();
    while let Some(done) = ahead.0.pop_front() {
        let (length, sound) = done.sound;
        if left.len() <= length || fingerprint(&left[..length]) != sound {
            break;
        }
        let part = Part {
            t_stt: 0.0,
            t_cleanup: 0.0,
            ..done.part
        };
        whole.push(if done.wishes == wishes || part.out.outcome.no_speech {
            Ok(part)
        } else {
            Err(listen(
                request,
                Some(&left[..length]),
                Some(part.raw),
                inference,
            )?)
        });
        left = &left[length..];
    }
    for samples in parts::parts(left) {
        whole.push(Err(listen(request, Some(samples), None, inference)?));
    }
    let many = whole.len() > 1;
    let write = |mut said: Said| {
        // Somebody is waiting now.
        if many && said.t_stt > SLOW {
            said.pcm = Value::Null;
        }
        write(request, said, many, opts, &llm)
    };
    let written = whole
        .into_iter()
        .map(|part| part.unwrap_or_else(write))
        .collect();
    let mending = llm.seconds.get();
    let mut whole = Part::join(written, |before, mark, after| {
        let polished = opts.cleanup && request["cleanup_llm"] != false;
        polished.then(|| x1_cleanup::mend(before, mark, after, opts, &llm))?
    });
    let mending = llm.seconds.get() - mending;
    whole.polishing += mending;
    whole.t_cleanup += mending;
    Ok(whole.reply(false))
}

/// `after` when it starts with an item of a list, with the numbers that follow
/// those at the end of `before`: the polisher counts every part from one. A list
/// that starts further on in `after` keeps its numbers.
fn list_goes_on(before: &str, after: &str) -> Option<String> {
    fn number(line: &str) -> Option<usize> {
        Some(x1_cleanup::item_number(line)?.0)
    }
    let first = number(after)?;
    let last = before.lines().last().and_then(number).unwrap_or(0);
    let mut more = (last + 1).saturating_sub(first);
    let mut seen = 0;
    let lines = after.lines().map(|line| match number(line) {
        Some(n) => {
            if n <= seen {
                more = 0;
            }
            seen = n;
            format!("{}{}", n + more, line.trim_start_matches(char::is_numeric))
        }
        None => line.to_owned(),
    });
    Some(lines.collect::<Vec<_>>().join("\n"))
}

impl Part {
    /// The parts of one recording, in order. Those without speech add nothing.
    /// `mend`: see `x1_cleanup::mend`.
    fn join(parts: Vec<Part>, mend: impl Fn(&str, &str, &str) -> Option<String>) -> Part {
        let t_stt = parts.iter().map(|p| p.t_stt).sum();
        let t_cleanup = parts.iter().map(|p| p.t_cleanup).sum();
        let whole = parts.into_iter().reduce(|whole, part| {
            if part.out.outcome.no_speech {
                whole
            } else if whole.out.outcome.no_speech {
                part
            } else {
                whole.followed_by(part, &mend)
            }
        });
        Part {
            t_stt,
            t_cleanup,
            ..whole.unwrap_or_default()
        }
    }

    fn followed_by(
        mut self,
        next: Part,
        mend: impl Fn(&str, &str, &str) -> Option<String>,
    ) -> Part {
        fn add(text: &mut String, between: &str, more: &str) {
            if !text.is_empty() && !more.is_empty() {
                text.push_str(between);
            }
            text.push_str(more);
        }
        let taken_back = taken_back_between(&self.raw, &next.raw).map(str::to_owned);
        add(&mut self.raw, " ", next.raw.trim());
        self.polishing += next.polishing;
        self.out.format_commands_fired += next.out.format_commands_fired;
        let breaks = std::mem::take(&mut self.out.breaks.1) + &next.out.breaks.0;
        self.out.breaks.1 = next.out.breaks.1;
        let (all, next) = (&mut self.out.outcome, next.out.outcome);
        let text = next.final_text.trim();
        let lines = breaks.matches('\n').count();
        // Numbers that no model wrote were spoken, and a new paragraph starts anew.
        let list = (next.llm_ran && lines < 2)
            .then(|| list_goes_on(&all.final_text, text))
            .flatten();
        let between = match lines {
            0 if list.is_none() => " ",
            0 | 1 => "\n",
            _ => "\n\n",
        };
        if text.is_empty() {
            self.out.breaks.1.insert_str(0, &breaks);
        } else if let Some(mended) = taken_back
            // Nobody corrects a word on another line.
            .filter(|_| between == " " && !all.final_text.is_empty())
            .and_then(|mark| mend(&all.final_text, &mark, text))
        {
            all.final_text = mended;
        } else {
            add(
                &mut all.final_text,
                between,
                list.as_deref().unwrap_or(text),
            );
        }
        all.llm_ran |= next.llm_ran;
        all.dict_hits += next.dict_hits;
        all.vocab_fired += next.vocab_fired;
        all.fillers_removed += next.fillers_removed;
        all.replacements_fired += next.replacements_fired;
        all.thai_format_fired += next.thai_format_fired;
        all.cleanup_error = all.cleanup_error.take().or(next.cleanup_error);
        // One part that stayed as it was says so for all.
        if !matches!(next.guardrail_flag.as_str(), "" | "accepted") {
            all.guardrail_flag = next.guardrail_flag;
        }
        for step in next.gate_reason.split('+').rev() {
            if !all.gate_reason.split('+').any(|s| s == step) {
                all.gate_reason = format!("{step}+{}", all.gate_reason);
            }
        }
        self
    }

    fn reply(self, replayed: bool) -> Value {
        if self.out.outcome.no_speech {
            return json!({"ok":true,"engine":ENGINE,"raw":"","final":"","no_speech":true,
                "t_stt":self.t_stt,"t_cleanup":0,"gate_reason":self.out.outcome.gate_reason});
        }
        let mut reply = json!(self.out);
        reply["ok"] = json!(true);
        reply["raw"] = json!(self.raw);
        reply["engine"] = json!(ENGINE);
        reply["stt_redecoded"] = json!(false);
        reply["stt_replayed"] = json!(replayed);
        reply["t_stt"] = json!(self.t_stt);
        reply["t_cleanup"] = json!(self.t_cleanup);
        reply["t_llm"] = json!(self.polishing);
        reply
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_list_is_counted_on_from_one_part_to_the_next() {
        for (before, after, whole) in [
            (
                "สองอย่าง\n1. ข้าว\n2. น้ำ",
                "1. ผลไม้\n2. นม",
                Some("3. ผลไม้\n4. นม"),
            ),
            ("ซื้อของ\n1. ข้าว\n2. น้ำ", "3. ผลไม้", Some("3. ผลไม้")),
            ("ซื้อของดังนี้", "1. ข้าว\n2. น้ำ", Some("1. ข้าว\n2. น้ำ")),
            ("1. ข้าว\n2. น้ำ", "ขอบคุณครับ", None),
            ("ราคา", "3.5 บาท", None),
            // Only the list that goes on, not one that starts after it.
            (
                "1. Milk\n2. Eggs",
                "1. Soap\n2. Sponges\n\n1. Call home\n2. Rest",
                Some("3. Soap\n4. Sponges\n\n1. Call home\n2. Rest"),
            ),
        ] {
            assert_eq!(
                list_goes_on(before, after).as_deref(),
                whole,
                "{before} | {after}"
            );
        }
    }

    fn part(raw: &str, text: &str, breaks: (&str, &str)) -> Part {
        let mut part = Part {
            raw: raw.into(),
            ..Default::default()
        };
        part.out.outcome.final_text = text.into();
        part.out.breaks = (breaks.0.into(), breaks.1.into());
        part
    }

    #[test]
    fn a_line_that_somebody_asked_for_starts_between_two_parts() {
        let none = ("", "");
        for (parts, whole) in [
            (vec![("milk", none), ("eggs", none)], "milk eggs"),
            (vec![("milk", ("", "\n")), ("eggs", none)], "milk\neggs"),
            (
                vec![("- milk", none), ("- eggs", ("\n", ""))],
                "- milk\n- eggs",
            ),
            (
                vec![("- milk\n-", ("", " ")), ("eggs", none)],
                "- milk\n- eggs",
            ),
            (
                vec![("one", ("", "\n\n")), ("two", ("\n\n", ""))],
                "one\n\ntwo",
            ),
            (
                vec![("milk", none), ("", ("\n", "")), ("eggs", none)],
                "milk\neggs",
            ),
        ] {
            let parts = parts
                .into_iter()
                .map(|(text, breaks)| part(text, text, breaks));
            let joined = Part::join(parts.collect(), |_, _, _| None);
            assert_eq!(joined.out.outcome.final_text, whole);
        }
    }

    #[test]
    fn a_new_paragraph_and_the_words_as_spoken_keep_their_numbers() {
        for (polished, breaks, whole) in [
            (true, "", "1. milk\n2. eggs"),
            (true, "\n", "1. milk\n2. eggs"),
            (true, "\n\n", "1. milk\n\n1. eggs"),
            (false, "", "1. milk 1. eggs"),
            (false, "\n", "1. milk\n1. eggs"),
        ] {
            let mut parts = vec![
                part("", "1. milk", ("", breaks)),
                part("", "1. eggs", ("", "")),
            ];
            for part in &mut parts {
                part.out.outcome.llm_ran = polished;
            }
            let joined = Part::join(parts, |_, _, _| None);
            assert_eq!(joined.out.outcome.final_text, whole);
        }
    }

    #[test]
    fn only_a_word_on_the_same_line_is_corrected() {
        for (before, breaks, after, mended) in [
            ("นัดวันพุธ", "", "เอ้ย วันพฤหัส", true),
            ("นัดวันพุธ", "", "วันพฤหัส", false),
            ("เรียนคุณสมชาย", "\n", "ขอโทษที่ตอบช้า", false),
            ("นัดวันพุธ เอ้ย", "", "", false),
        ] {
            let parts = vec![
                part(before, before, ("", breaks)),
                part(after, after, ("", "")),
            ];
            let joined = Part::join(parts, |_, _, _| Some("mended".into()));
            let text = joined.out.outcome.final_text;
            assert_eq!(text == "mended", mended, "{before} | {after}");
        }
    }
}
