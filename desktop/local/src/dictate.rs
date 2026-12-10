//! Audio to finished text on this computer, in the order the Mac app's
//! worker does it (`oliv-sidecar`, `dictate`): the microphone's silence gate,
//! the speech model, then OLIV's text pipeline (`oliv_pipeline::local::clean`:
//! hallucination and length gates, fillers, the built-in dictionary, the
//! user's vocabulary by sound, the gate and guards around the cleanup
//! language model, replacements, Thai number formatting).
//!
//! The cleanup language model is optional. Without one the pipeline's rules
//! still run and the text they produce is the result.

use std::time::Instant;

use oliv_pipeline::audio;
use oliv_pipeline::dictate::Options;
use oliv_pipeline::llm::{Llm, LlmError, Request};
use oliv_pipeline::pipeline::LLM_ERROR_FLAG;

use crate::engine::Engine;

/// What a dictation asks of the text pipeline (`[dictate]` and
/// `[replacements]` of the client's config).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Settings {
    pub cleanup: bool,
    pub remove_fillers: bool,
    pub thai_format: bool,
    pub vocabulary: Vec<String>,
    /// `(spoken, written)` in the order they apply.
    pub replacements: Vec<(String, String)>,
}

/// One dictation's result, in the terms of an OLIV server reply.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Dictation {
    /// What the speech model heard.
    pub raw: String,
    /// What to type.
    pub final_text: String,
    pub no_speech: bool,
    /// Why nothing was typed, or why the cleanup model was (or would be) asked.
    pub gate_reason: String,
    pub guardrail_flag: String,
    pub llm_ran: bool,
    pub cleanup_error: Option<String>,
    pub t_stt: f64,
    pub t_cleanup: f64,
}

/// `guardrail_flag` when the text wanted the cleanup model and none is set
/// up: the rules' text was used.
pub const RULES_FLAG: &str = "rules";

/// No cleanup model: the pipeline falls back to its rules' text.
struct NoModel;
impl Llm for NoModel {
    fn generate(&self, _request: &Request) -> Result<String, LlmError> {
        Err(LlmError("no cleanup model".into()))
    }
}

/// 16-bit samples as the floats the engine takes.
pub fn floats(samples: &[i16]) -> Vec<f32> {
    samples.iter().map(|s| f32::from(*s) / 32768.0).collect()
}

/// Mono 16 kHz audio to text.
pub fn dictate(
    engine: &mut Engine,
    samples: &[f32],
    settings: &Settings,
    llm: Option<&dyn Llm>,
) -> Result<Dictation, String> {
    if samples.len() > audio::MAX_SAMPLES {
        return Err("the recording is longer than 10 minutes".into());
    }
    if samples.iter().any(|s| !s.is_finite()) {
        return Err("the recording holds invalid samples".into());
    }
    if audio::is_silent(samples) {
        return Ok(Dictation {
            no_speech: true,
            gate_reason: "silent".into(),
            ..Default::default()
        });
    }
    let start = Instant::now();
    let raw = engine.transcribe(samples)?;
    let t_stt = start.elapsed().as_secs_f64();
    let duration = samples.len() as f64 / audio::RATE as f64;
    Ok(Dictation {
        t_stt,
        ..clean(&raw, Some(duration), settings, llm)
    })
}

/// The text half of [`dictate`]: what the pipeline makes of a transcript of
/// `duration` seconds of audio.
pub fn clean(
    raw: &str,
    duration: Option<f64>,
    settings: &Settings,
    llm: Option<&dyn Llm>,
) -> Dictation {
    let start = Instant::now();
    let options = Options {
        cleanup: settings.cleanup,
        remove_fillers: settings.remove_fillers,
        thai_format: settings.thai_format,
        vocabulary: settings.vocabulary.clone(),
        replacements: settings.replacements.clone(),
        ..Options::default()
    };
    let out = oliv_pipeline::local::clean(raw, duration, &options, false, llm.unwrap_or(&NoModel))
        .outcome;
    let mut dictation = Dictation {
        raw: raw.to_string(),
        final_text: out.final_text,
        no_speech: out.no_speech,
        gate_reason: out.gate_reason,
        guardrail_flag: out.guardrail_flag,
        llm_ran: out.llm_ran,
        cleanup_error: out.cleanup_error,
        t_stt: 0.0,
        t_cleanup: start.elapsed().as_secs_f64(),
    };
    if llm.is_none() {
        // Not having a cleanup model is a setting, not a failure.
        dictation.llm_ran = false;
        dictation.cleanup_error = None;
        if dictation.guardrail_flag == LLM_ERROR_FLAG {
            dictation.guardrail_flag = RULES_FLAG.into();
        }
    }
    dictation
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings() -> Settings {
        Settings {
            cleanup: true,
            remove_fillers: true,
            thai_format: true,
            ..Default::default()
        }
    }

    /// A cleanup model that answers with a fixed text.
    struct Fixed(&'static str);
    impl Llm for Fixed {
        fn generate(&self, _request: &Request) -> Result<String, LlmError> {
            Ok(self.0.to_string())
        }
    }

    #[test]
    fn samples_scale_to_floats() {
        assert_eq!(
            floats(&[0, 16384, -32768, 32767]),
            [0.0, 0.5, -1.0, 32767.0 / 32768.0]
        );
    }

    #[test]
    fn rules_alone_format_thai_numbers_and_spell_the_vocabulary() {
        let out = clean("ราคาสองร้อยห้าสิบบาท", Some(3.0), &settings(), None);
        assert_eq!(out.final_text, "ราคา 250 บาท");
        assert_eq!(out.raw, "ราคาสองร้อยห้าสิบบาท");
        assert!(!out.no_speech && !out.llm_ran && out.cleanup_error.is_none());

        let with_words = Settings {
            vocabulary: vec!["Grafana".into()],
            replacements: vec![("ซี".into(), "C".into())],
            ..settings()
        };
        let out = clean("เปิด Graphana ดูหน่อย ซี", Some(4.0), &with_words, None);
        assert!(out.final_text.contains("Grafana"), "{}", out.final_text);
        assert!(out.final_text.ends_with('C'), "{}", out.final_text);
        assert!(out.cleanup_error.is_none() && !out.llm_ran);
    }

    #[test]
    fn text_that_wants_the_cleanup_model_keeps_the_rules_text_without_one() {
        // Thai-script English that the gate sends to the cleanup model.
        let raw = "รีสตาร์ทเซิร์ฟเวอร์แล้วเช็คล็อกในกราฟาน่า";
        let without = clean(raw, Some(5.0), &settings(), None);
        assert!(!without.final_text.is_empty());
        assert!(!without.llm_ran && without.cleanup_error.is_none());
        assert!(
            without.guardrail_flag == RULES_FLAG || without.guardrail_flag == "skipped",
            "{}",
            without.guardrail_flag
        );
        assert_ne!(without.guardrail_flag, LLM_ERROR_FLAG);
        // With a model the same call reports that it ran.
        let with = clean(
            raw,
            Some(5.0),
            &settings(),
            Some(&Fixed("restart server แล้วเช็ค log ใน Grafana")),
        );
        if without.guardrail_flag == RULES_FLAG {
            assert!(with.llm_ran);
        }
    }

    #[test]
    fn gates_report_no_speech() {
        // A transcript far too long for the audio it came from.
        let long = "สวัสดีครับ".repeat(40);
        let out = clean(&long, Some(1.0), &settings(), None);
        assert!(out.no_speech && out.final_text.is_empty());
        assert_eq!(out.gate_reason, "too_long");
        assert!(
            clean("", Some(1.0), &settings(), None)
                .final_text
                .is_empty()
        );
    }

    #[test]
    fn cleanup_off_leaves_the_words_alone() {
        let verbatim = Settings {
            cleanup: false,
            remove_fillers: false,
            thai_format: false,
            ..Default::default()
        };
        let out = clean("ราคาสองร้อยห้าสิบบาท", Some(3.0), &verbatim, None);
        assert_eq!(out.final_text, "ราคาสองร้อยห้าสิบบาท");
    }
}
