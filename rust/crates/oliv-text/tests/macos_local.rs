mod common;
#[path = "common/spoken.rs"]
mod spoken;
use oliv_pipeline::{
    audio, commands,
    dictate::Options,
    hallucination,
    llm::{Llm, LlmError, Request},
    local, voice,
};
use serde_json::json;
use spoken::spoken;
struct MustNotRun;
impl Llm for MustNotRun {
    fn generate(&self, _: &Request) -> Result<String, LlmError> {
        panic!("Gate must not call inference")
    }
}
#[test]
fn commands_match_mac_reference() {
    common::check("macos_commands.jsonl", |v| {
        let (text, n) = commands::apply(common::s(&v["args"][0]));
        Ok(json!([text, n]))
    });
}
#[test]
fn a_punctuating_recogniser_leaves_no_marks_at_a_line_break() {
    // the marks it writes at the pause around the command go with it
    assert_eq!(
        commands::apply("Agenda New Line. Budget first."),
        ("Agenda\nBudget first.".into(), 1)
    );
    assert_eq!(
        commands::apply("Call the bank, new line, pay the rent."),
        ("Call the bank\npay the rent.".into(), 1)
    );
    // a stop the writer ended a sentence with stays
    assert_eq!(
        commands::apply("That is all. New paragraph. Thanks!"),
        ("That is all.\n\nThanks!".into(), 1)
    );
    assert_eq!(
        commands::apply("ซื้อนม ขึ้นบรรทัดใหม่ ซื้อไข่"),
        ("ซื้อนม\nซื้อไข่".into(), 1)
    );
}
#[test]
fn a_voice_is_heard_however_quiet_and_nothing_else_is() {
    let loud = spoken(2.0, 0.4);
    assert_eq!(
        audio::voice(&loud),
        Some(audio::Voice {
            gain: 1.0,
            sure: true
        })
    );
    // Quieter than the old limit of −46 dBFS: found, and made loud enough.
    for quiet in [0.02, 0.004] {
        let mut samples = spoken(2.0, quiet);
        let voice = audio::voice(&samples).unwrap();
        assert!(voice.sure && voice.gain > 5.0, "{voice:?}");
        audio::raise(&mut samples, voice.gain);
        let peak = samples.iter().fold(0f32, |most, x| most.max(x.abs()));
        assert!((0.1..=0.5).contains(&peak), "{peak}");
    }
    // Loud, and nobody speaks: a tone, a hum of the mains, a constant.
    let wave = |hz: f32, loud: f32| -> Vec<f32> {
        (0..32_000)
            .map(|i| (i as f32 * hz * std::f32::consts::TAU / 16_000.0).sin() * loud)
            .collect()
    };
    for samples in [
        wave(1000.0, 0.3),
        wave(50.0, 0.3),
        vec![0.1; 32_000],
        vec![0.0; 32_000],
    ] {
        assert_eq!(audio::voice(&samples), None);
    }
    // Somebody in the next room, and too short for a word.
    assert_eq!(audio::voice(&spoken(2.0, 0.001)), None);
    assert_eq!(audio::voice(&loud[..2399]), None);
    assert_eq!(audio::voice(&[]), None);
}
#[test]
fn a_loud_key_does_not_keep_a_quiet_voice_quiet() {
    let mut samples = spoken(2.0, 0.01);
    let alone = audio::voice(&samples).unwrap();
    for (i, sample) in samples[..160].iter_mut().enumerate() {
        *sample += if i % 3 == 0 { 0.5 } else { -0.3 } * (-(i as f32) / 40.0).exp();
    }
    let keyed = audio::voice(&samples).unwrap();
    assert!(
        (keyed.gain / alone.gain - 1.0).abs() < 0.2,
        "{keyed:?} {alone:?}"
    );
    audio::raise(&mut samples, keyed.gain);
    assert!(samples.iter().all(|x| x.abs() <= 1.0));
}
#[test]
fn a_rumble_louder_than_the_voice_does_not_hide_it() {
    // A car: 40 Hz, 12 dB over the voice.
    let mut samples = spoken(2.0, 0.1);
    for (i, sample) in samples.iter_mut().enumerate() {
        *sample += (i as f32 * 40.0 * std::f32::consts::TAU / 16_000.0).sin() * 0.12;
    }
    assert!(audio::voice(&samples).is_some());
}
#[test]
fn voice_check_answers_like_the_original() {
    // Silero VAD 6.3 (PyTorch) on the same samples, every fourth piece; ours
    // has its weights rounded to 16 bits.
    let heard: Vec<f32> = voice::chances(&spoken(2.0, 0.1)).collect();
    assert_eq!(heard.len(), 63);
    let original = [
        0.6438, 0.2791, 0.7142, 0.1095, 0.5408, 0.2099, 0.0325, 0.0172, 0.0287, 0.0091, 0.0018,
        0.0007, 0.0017, 0.0034, 0.0017, 0.0003,
    ];
    for (ours, original) in heard.iter().step_by(4).zip(original) {
        assert!((ours - original).abs() < 0.01, "{ours} {original}");
    }
}
#[test]
fn a_noise_reads_like_sounds() {
    for noise in ["อืม", "อ่า อ่า อ่า", "อันนี้ อันนี้ อันนี้", "Uh, um.", ""]
    {
        assert!(hallucination::only_sounds(noise), "{noise}");
    }
    for speech in ["ครับ", "อืม ได้", "โอเค", "จะไป จะไป แล้ว"]
    {
        assert!(!hallucination::only_sounds(speech), "{speech}");
    }
}
#[test]
fn prompt_is_capped_without_losing_commands() {
    assert_eq!(commands::initial_prompt(None, &[], false), None);
    let prompt = commands::initial_prompt(Some(&"ก".repeat(3000)), &[], true).unwrap();
    assert_eq!(prompt.chars().count(), 960);
    assert!(prompt.ends_with("bullet point"));
    assert!(!prompt.contains("นิวไลน์"));
}
#[test]
fn gates_and_segment_replacements_do_not_call_model() {
    let mut opts = Options {
        cleanup: false,
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    let pure = local::clean("日本語", Some(2.), &opts, false, &MustNotRun);
    assert!(pure.outcome.no_speech);
    assert_eq!(local::clean("abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnop",Some(1.),&opts,false,&MustNotRun).outcome.gate_reason,"too_long");
    opts.replacements = vec![("hello".into(), "world".into())];
    let result = local::clean("hello new line hello", None, &opts, true, &MustNotRun);
    assert_eq!(result.outcome.final_text, "world\nworld");
    assert_eq!(result.outcome.replacements_fired, 2);
    assert_eq!(result.format_commands_fired, 1);
}

#[test]
fn llm_failure_keeps_dictionary_corrections() {
    struct Failing;
    impl Llm for Failing {
        fn generate(&self, _: &Request) -> Result<String, LlmError> {
            Err(LlmError("synthetic timeout".into()))
        }
    }
    let opts = Options {
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    let result = local::clean(
        "รีสตาร์ทเซิร์ฟเวอร์แล้วเช็คล็อกในกราฟา",
        None,
        &opts,
        false,
        &Failing,
    );
    assert_eq!(
        result.outcome.final_text,
        "restart server แล้วเช็คล็อกใน Grafana"
    );
    assert_eq!(result.outcome.guardrail_flag, "llmError->dict");
    assert!(result.outcome.cleanup_error.is_some());
}

struct Fixed(&'static str);
impl Llm for Fixed {
    fn generate(&self, _: &Request) -> Result<String, LlmError> {
        Ok(self.0.into())
    }
}

#[test]
fn other_scripts_in_a_transcript_are_dropped() {
    let opts = Options {
        cleanup: false,
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    // FLEURS Thai: a hallucinated tail ended in Cyrillic and an undecodable byte.
    let result = local::clean("ที่ควิเ\u{fffd} Ал", Some(5.), &opts, false, &MustNotRun);
    assert_eq!(result.outcome.final_text, "ที่ควิเ");
    // Nothing else left: no speech, like a CJK-only caption.
    assert!(
        local::clean("Ал", Some(2.), &opts, false, &MustNotRun)
            .outcome
            .no_speech
    );
}

#[test]
fn cleanup_that_writes_another_script_is_rejected() {
    let opts = Options {
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    // FLEURS Thai: the cleanup model wrote a Hangul syllable for ทูป, and Lao
    // letters into ซึนดาบันส์.
    let cases = [
        (
            "ส่งผลให้ ทูปปัว ธามาซิส รีรอฟฟิ ผู้เป็นหัวหน้าใหญ่",
            Fixed("ส่งผลให้ 투ปัวธามาซิสรีรอฟฟิผู้เป็นหัวหน้าใหญ่"),
            "ส่งผลให้ทูปปัวธามาซิสรีรอฟฟิผู้เป็นหัวหน้าใหญ่",
        ),
        (
            "องค์กร UNESCO ประกาศให้ซึนดาบันส์ เป็นมรดกโลก",
            Fixed("องค์กร UNESCO ประกาศให้\u{e8a}ึน\u{e94}\u{eb2}\u{e9a}\u{eb1}\u{e99}ส์เป็นมรดกโลก"),
            "องค์กร UNESCO ประกาศให้ซึนดาบันส์เป็นมรดกโลก",
        ),
    ];
    for (text, llm, expected) in cases {
        let result = local::clean(text, None, &opts, false, &llm);
        assert!(result.outcome.llm_ran);
        assert_eq!(result.outcome.guardrail_flag, "script->dict");
        assert_eq!(result.outcome.final_text, expected);
    }
}

#[test]
fn cleanup_keeps_thai_names_as_spoken() {
    let opts = Options {
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    // FLEURS Thai: a misheard surname turned into มาเจอ ("came to meet") and
    // รีวิว ("review").
    let text = "เมื่อวานนี้มาเทอรี่ได้สาบานต่อสภา";
    let llm = Fixed("เมื่อวานนี้มาเจอรีวิวได้สาบานต่อสภา");
    let result = local::clean(text, None, &opts, false, &llm);
    assert_eq!(result.outcome.guardrail_flag, "ok-thaiKept");
    assert_eq!(result.outcome.final_text, text);
    // A Thai name the model romanized goes back; the restoration stays.
    let llm = Fixed("restart server แล้วส่งให้คุณ Nattapong");
    let result = local::clean("รีสตาร์ทเซิร์ฟเวอร์แล้วส่งให้คุณณัฐพงศ์", None, &opts, false, &llm);
    assert_eq!(result.outcome.guardrail_flag, "ok-thaiKept");
    assert_eq!(result.outcome.final_text, "restart server แล้วส่งให้คุณณัฐพงศ์");
}

#[test]
fn cleanup_scales_max_tokens_and_rejects_length_truncated_replies() {
    use oliv_pipeline::llm::{Generation, MAX_GENERATION_TOKENS, MAX_TOKENS, Prompt};
    use oliv_pipeline::pipeline::UNFINISHED_FLAG;

    // Short text keeps the 200-token baseline; long text scales cleanly up to 1024.
    let short = Request {
        prompt: Prompt::V2,
        text: "รีสตาร์ทเซิร์ฟเวอร์",
        hints: &[],
    };
    assert_eq!(short.max_tokens(), MAX_TOKENS);
    let long_text = "วันนี้เราประชุมเรื่องเซิร์ฟเวอร์กับทีมแบ็กเอนด์ ".repeat(20);
    let long = Request {
        prompt: Prompt::V2,
        text: &long_text,
        hints: &[],
    };
    assert!(long.max_tokens() > 500 && long.max_tokens() <= MAX_GENERATION_TOKENS);
    let huge_text = "ก".repeat(3000);
    let huge = Request {
        prompt: Prompt::V2,
        text: &huge_text,
        hints: &[],
    };
    assert_eq!(huge.max_tokens(), MAX_GENERATION_TOKENS);

    struct CutOff {
        text: &'static str,
        finished: bool,
    }
    impl Llm for CutOff {
        fn generate(&self, _: &Request) -> Result<String, LlmError> {
            Ok(self.text.to_string())
        }
        fn generate_checked(&self, _: &Request) -> Result<Generation, LlmError> {
            Ok(Generation {
                text: self.text.to_string(),
                finished: self.finished,
            })
        }
    }

    let opts = Options {
        remove_fillers: false,
        thai_format: false,
        ..Options::default()
    };
    // Truncated by token limit without a stop marker: falls back to dict_text
    // even when latin_gain would otherwise let the shortened text slip past guardrail.
    let source = "วันนี้เราเช็คล็อกในกราฟาแล้วพบว่าทุกอย่างปกติดีเลยครับ";
    let dict_expected = "วันนี้เราเช็คล็อกใน Grafana แล้วพบว่าทุกอย่างปกติดีเลยครับ";
    let truncated = local::clean(
        source,
        None,
        &opts,
        false,
        &CutOff {
            text: "วันนี้เราเช็คล็อกใน Grafana แล้วพบว่าทุกอย่างปกติดี",
            finished: false,
        },
    );
    assert_eq!(truncated.outcome.guardrail_flag, UNFINISHED_FLAG);
    assert_eq!(truncated.outcome.final_text, dict_expected);

    // If the model already emitted a cleanup stop marker before hitting max_tokens,
    // the answer itself is complete and guardrail still accepts it.
    let ran_past_stop = local::clean(
        source,
        None,
        &opts,
        false,
        &CutOff {
            text: "วันนี้เราเช็คล็อกใน Grafana แล้วพบว่าทุกอย่างปกติดีเลยครับ\nIN: noise",
            finished: false,
        },
    );
    assert_eq!(ran_past_stop.outcome.guardrail_flag, "ok");
    assert_eq!(ran_past_stop.outcome.final_text, dict_expected);
}

/// The cleanup model's answer is the text it was given.
struct Unchanged;
impl Llm for Unchanged {
    fn generate(&self, request: &Request) -> Result<String, LlmError> {
        Ok(request.text.into())
    }
}

fn dictated(text: &str) -> String {
    local::clean(text, Some(8.), &Options::default(), true, &Unchanged)
        .outcome
        .final_text
}

#[test]
fn a_word_the_speaker_started_over_is_not_a_repeated_word() {
    // A filler between the two: hesitation, whatever the word.
    assert_eq!(dictated("พรุ่งนี้จะเริ่ม เอ่อ เริ่มทำได้เลย"), "พรุ่งนี้จะเริ่มเริ่มทำได้เลย");
    assert_eq!(dictated("คือผม เอ่อ อืม ผมขอถามหน่อยครับ"), "คือผมผมขอถามหน่อยครับ");
    // The speaker's own pronoun, with only a pause.
    assert_eq!(dictated("ตอนนี้เรา เราต้องรีบไปก่อน"), "ตอนนี้เราเราต้องรีบไปก่อน");
    // "Each": the count's word, then this one's.
    assert_eq!(dictated("ผ่อนสี่งวด งวดละสามพันบาท"), "ผ่อนสี่งวดงวดละ 3000 บาท");
    // The recogniser writes a repeated word as two, with or without a space:
    // those are still shortened.
    assert_eq!(dictated("ร้านอื่น อื่นก็มีขาย"), "ร้านอื่นๆก็มีขาย");
    assert_eq!(dictated("ในประเทศต่าง ต่าง ทั่วโลก"), "ในประเทศต่างๆทั่วโลก");
    assert_eq!(dictated("เดินไปเรื่อยเรื่อย"), "เดินไปเรื่อยๆ");
    assert_eq!(dictated("ดีดีเลย"), "ดีๆเลย");
    // A filler elsewhere in the sentence changes nothing for them.
    assert_eq!(dictated("เอ่อ ร้านอื่น อื่นก็มีขาย"), "ร้านอื่นๆก็มีขาย");
}

#[test]
fn a_number_written_as_digits_stands_apart_from_the_words_beside_it() {
    // Two amounts with a word between them were unreadable as 20000เอ๊ะ30000.
    assert_eq!(
        dictated("ค่าเช่าประมาณสองหมื่น เอ๊ะ สามหมื่นบาทครับ"),
        "ค่าเช่าประมาณ 20000 เอ๊ะ 30000 บาทครับ"
    );
    // The same amount reads the same whether the recogniser wrote it in
    // digits or in words.
    assert_eq!(dictated("ราคา 500 บาท"), "ราคา 500 บาท");
    assert_eq!(dictated("ราคาห้าร้อยบาท"), "ราคา 500 บาท");
    assert_eq!(
        dictated("ลดลงยี่สิบเปอร์เซ็นต์จากปีก่อน"),
        "ลดลง 20 เปอร์เซ็นต์จากปีก่อน"
    );
    assert_eq!(dictated("เจอกันสิบโมง ห้าสิบคนนะ"), "เจอกัน 10 โมง 50 คนนะ");
    assert_eq!(dictated("ปีสองพันห้าร้อยหกสิบเก้า"), "ปี 2569");
    assert_eq!(dictated("เวอร์ชันสองจุดสี่จุดหนึ่ง"), "เวอร์ชัน 2.4.1");
    // Nothing to stand apart from.
    assert_eq!(dictated("สี่สิบห้า"), "45");
    assert_eq!(dictated("ได้ (สิบห้า) คะแนน"), "ได้ (15) คะแนน");
    // Small counts stay words, as before.
    assert_eq!(dictated("ซื้อมาสองสามอัน"), "ซื้อมาสองสามอัน");
}

/// The model trained for Smart mode answers `rewrite`; cleanup answers with
/// the text it was given.
struct Trained(&'static str);
impl Llm for Trained {
    fn generate(&self, request: &Request) -> Result<String, LlmError> {
        Ok(request.text.into())
    }
    fn has_rewrite(&self) -> bool {
        true
    }
    fn rewrite(&self, _: &str, _: u32) -> Result<oliv_pipeline::llm::Generation, LlmError> {
        Ok(oliv_pipeline::llm::Generation::finished(self.0))
    }
}

#[test]
fn smart_mode_rewrites_first_then_cleans_each_line() {
    let smart = Options {
        smart: true,
        ..Options::default()
    };
    let said = "พรุ่งนี้มีงานสองอย่าง อย่างแรกส่งรายงานยี่สิบหน้า อย่างที่สองโทรหาลูกค้าห้าสิบเปอร์เซ็นต์";
    let listed = local::clean(
        said,
        Some(12.),
        &smart,
        true,
        &Trained("พรุ่งนี้มีงานสองอย่าง\n1. ส่งรายงานยี่สิบหน้า\n2. โทรหาลูกค้าห้าสิบเปอร์เซ็นต์"),
    );
    assert_eq!(
        listed.outcome.final_text,
        "พรุ่งนี้มีงานสองอย่าง\n1. ส่งรายงาน 20 หน้า\n2. โทรหาลูกค้า 50%"
    );
    assert_eq!(listed.outcome.smart_flag, "ok");

    // An answer that is not the transcript rewritten: nothing of it is taken
    // but the hesitation, which has its reason, so the text is the standard one.
    let said = "เดี๋ยวบ่ายนี้ เอ่อ ผมจะโทรไปคุยกับลูกค้าเรื่องราคาอีกรอบครับ";
    let refused = local::clean(
        said,
        Some(8.),
        &smart,
        true,
        &Trained("ส่งรายงานให้เจ้านายแล้ว"),
    );
    assert_eq!(refused.outcome.smart_flag, "partly");
    assert_eq!(
        refused.outcome.final_text,
        local::clean(said, Some(8.), &Options::default(), true, &Unchanged)
            .outcome
            .final_text
    );

    // Smart mode off: the trained model is not asked.
    struct NotAsked;
    impl Llm for NotAsked {
        fn generate(&self, request: &Request) -> Result<String, LlmError> {
            Ok(request.text.into())
        }
        fn has_rewrite(&self) -> bool {
            true
        }
        fn rewrite(&self, _: &str, _: u32) -> Result<oliv_pipeline::llm::Generation, LlmError> {
            panic!("Smart mode is off")
        }
    }
    local::clean(said, Some(12.), &Options::default(), true, &NotAsked);
}

#[test]
fn a_counted_word_said_again_to_start_the_first_item_is_not_a_repeated_word() {
    // `สองข้อ ข้อแรก`: the count, then the first of them.
    assert_eq!(
        dictated("ผมมีคำถามสองข้อ ข้อแรกเรื่องราคา ข้อที่สองเรื่องเวลา"),
        "ผมมีคำถามสองข้อข้อแรกเรื่องราคาข้อที่สองเรื่องเวลา"
    );
    assert_eq!(
        dictated("ของที่ต้องซื้อเหลือสามอย่าง อย่างแรกคือกระดาษ"),
        "ของที่ต้องซื้อเหลือสามอย่างอย่างแรกคือกระดาษ"
    );
    // A word doubled on purpose still is one.
    assert_eq!(dictated("ช่วยทำให้เสร็จเร็วเร็วหน่อยนะ"), "ช่วยทำให้เสร็จเร็วๆหน่อยนะ");
}

#[test]
fn after_the_trained_model_answered_a_listed_term_is_not_written_over_ordinary_words() {
    let said = "ผมออกไปวิ่งทุกคืนก่อนนอนครับ";
    let listed = |smart| Options {
        smart,
        vocabulary: vec!["token".to_string()],
        ..Options::default()
    };
    // The model was shown `token` and left `ทุกคืน` alone.
    let kept = local::clean(said, Some(6.), &listed(true), true, &Trained(said));
    assert_eq!(kept.outcome.smart_flag, "same");
    assert!(kept.outcome.final_text.contains("ทุกคืน"));
    assert!(!kept.outcome.final_text.contains("token"));

    // A term the model wrote stays, and is not written again over the
    // words beside it that sound like it.
    let said = "เดี๋ยวผมส่งโทเคนให้ทุกคืนครับ";
    let written = local::clean(
        said,
        Some(6.),
        &listed(true),
        true,
        &Trained("เดี๋ยวผมส่ง token ให้ทุกคืนครับ"),
    );
    assert_eq!(written.outcome.smart_flag, "ok");
    assert!(written.outcome.final_text.contains("token"));
    assert!(written.outcome.final_text.contains("ทุกคืน"));
}
