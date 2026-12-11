//! The whole on-device path against the real speech model, on a computer
//! that has (or may fetch) it. Nothing here runs in an ordinary `cargo test`:
//!
//! ```text
//! OLIV_MODELS_DIR=<folder> cargo test -p oliv-local --test on_device \
//!     the_model_downloads -- --ignored
//! OLIV_MODELS_DIR=<folder> OLIV_ONNXRUNTIME_DYLIB=<ONNX Runtime library> \
//!     cargo test -p oliv-local --test on_device the_public_clip -- --ignored
//! ```
//!
//! The first fetches about 545 MB from Hugging Face (nothing when the folder
//! already holds the files). The clips are public recordings; see
//! `desktop/tests/fixtures/README.md`.
//!
//! The engine loads only with ONNX Runtime's telemetry switched off, as the
//! client's `main` does; the second test does the same, so run it on its own
//! (a name filter, as above). The third test is for comparison only: see it.
//!
//! With `OLIV_TEST_CLEANUP_URL=http://127.0.0.1:<port>` the second test also
//! sends the clip that wants the cleanup model to a llama.cpp server running
//! Gemma there, and prints how long the answer took.

use std::time::Duration;

use oliv_local::cleanup::{LlamaServer, Llm};
use oliv_local::dictate::{Settings, dictate};
use oliv_local::engine::{self, Engine};
use oliv_local::models::{self, Store};

const CLIP: &[u8] = include_bytes!("../../tests/fixtures/fleurs-th-15912532957086827000.wav");
/// What the speech model hears in it (the Mac app's worker gets the same).
const RAW: &str = include_str!("../../tests/fixtures/fleurs-th-15912532957086827000.raw.txt");
/// What the clip becomes with every `[dictate]` pass on (the client's defaults).
const EXPECTED: &str = include_str!("../../tests/fixtures/fleurs-th-15912532957086827000.txt");

/// A second recording, with a name the model writes in Thai letters: the text
/// pipeline's gate sends this one to the cleanup model when there is one.
const NAME_CLIP: &[u8] = include_bytes!("../../tests/fixtures/fleurs-th-11242970885386071809.wav");
const NAME_RAW: &str = include_str!("../../tests/fixtures/fleurs-th-11242970885386071809.raw.txt");
/// What the rules alone make of it.
const NAME_EXPECTED: &str = include_str!("../../tests/fixtures/fleurs-th-11242970885386071809.txt");

/// A cleanup model that writes the name in English and changes nothing else.
struct WritesTheName;
impl Llm for WritesTheName {
    fn generate(
        &self,
        request: &oliv_pipeline::llm::Request,
    ) -> Result<String, oliv_pipeline::llm::LlmError> {
        Ok(request.text.replace("นอทเทิร์นมาเรียน่า", "Northern Mariana"))
    }
}

fn store() -> Store {
    assert!(
        std::env::var_os("OLIV_MODELS_DIR").is_some(),
        "set OLIV_MODELS_DIR: this test must not touch the user's own model folder"
    );
    Store::open().unwrap()
}

#[test]
#[ignore = "fetches about 545 MB from Hugging Face into OLIV_MODELS_DIR"]
fn the_model_downloads_and_passes_its_checksums() {
    let store = store();
    let mut last = 0;
    store
        .download(&models::endpoint().unwrap(), &mut |p| {
            if p.percent() >= last + 10 {
                last = p.percent();
                eprintln!("{last}% {}", p.file);
            }
        })
        .unwrap();
    assert!(store.ready());
    assert_eq!(store.bytes_to_fetch(), 0);
    assert_eq!(store.verify(&mut |_| {}), []);
    // A second run has nothing to do and asks the network for nothing.
    store
        .download("http://127.0.0.1:9", &mut |_| {})
        .expect("a complete store needs no network");
}

#[test]
#[ignore = "needs the downloaded model (OLIV_MODELS_DIR) and ONNX Runtime"]
fn the_public_clip_becomes_the_expected_text() {
    // As the client's `main` does. SAFETY: run this test on its own (a filter
    // or `--test-threads=1`), so no other test thread reads the environment.
    unsafe { oliv_local::telemetry::switch_off() };
    let store = store();
    let samples = oliv_local::wav::decode(CLIP).unwrap();
    assert_eq!(samples.len(), 122_880);
    let mut engine = Engine::load(&store, 0).unwrap_or_else(|e| panic!("{e}"));
    eprintln!(
        "loaded in {:.2}s, {} threads",
        engine.load_seconds, engine.threads
    );
    let settings = Settings {
        cleanup: true,
        remove_fillers: true,
        thai_format: true,
        ..Default::default()
    };
    let first = dictate(&mut engine, &samples, &settings, None).unwrap();
    eprintln!("raw:   {}", first.raw);
    eprintln!("final: {}", first.final_text);
    eprintln!(
        "stt {:.2}s for {:.2}s of audio, cleanup {:.3}s, gate {}, flag {}",
        first.t_stt,
        samples.len() as f64 / 16_000.0,
        first.t_cleanup,
        first.gate_reason,
        first.guardrail_flag
    );
    // The same audio gives the same text every time.
    let second = dictate(&mut engine, &samples, &settings, None).unwrap();
    assert_eq!(second.final_text, first.final_text);
    assert!(!first.no_speech && !first.llm_ran && first.cleanup_error.is_none());
    // With number formatting off the spoken words stay as the model wrote them.
    let words = Settings {
        thai_format: false,
        ..settings.clone()
    };
    let spoken = dictate(&mut engine, &samples, &words, None).unwrap();
    assert_text(&spoken.final_text, RAW.trim_end());
    // Silence never reaches the model.
    let silent = dictate(&mut engine, &vec![0.0; 16_000], &settings, None).unwrap();
    assert!(silent.no_speech && silent.final_text.is_empty());

    // The recording with a name in it: the rules alone, then a cleanup model.
    let name_samples = oliv_local::wav::decode(NAME_CLIP).unwrap();
    assert_eq!(name_samples.len(), 107_520);
    let rules = dictate(&mut engine, &name_samples, &settings, None).unwrap();
    eprintln!("name clip raw:   {}", rules.raw);
    eprintln!("name clip final: {}", rules.final_text);
    eprintln!(
        "name clip: stt {:.2}s, gate {}, flag {}",
        rules.t_stt, rules.gate_reason, rules.guardrail_flag
    );
    let helped = dictate(&mut engine, &name_samples, &settings, Some(&WritesTheName)).unwrap();
    eprintln!("name clip with a cleanup model: {}", helped.final_text);
    let measured = std::env::var("OLIV_TEST_CLEANUP_URL").ok().map(|url| {
        let gemma = LlamaServer::new(&url, Duration::from_secs(120)).unwrap();
        assert!(gemma.healthy(), "no llama.cpp server answers at {url}");
        let mut answers = Vec::new();
        for run in 1..=4 {
            let d = dictate(&mut engine, &name_samples, &settings, Some(&gemma)).unwrap();
            eprintln!(
                "llama.cpp run {run}: cleanup {:.2}s, flag {}, error {:?}: {}",
                d.t_cleanup, d.guardrail_flag, d.cleanup_error, d.final_text
            );
            answers.push(d);
        }
        answers
    });
    drop(engine);
    engine::shutdown();

    assert_text(&first.raw, RAW.trim_end());
    assert_text(&first.final_text, EXPECTED.trim_end());
    assert_text(&rules.raw, NAME_RAW.trim_end());
    assert_text(&rules.final_text, NAME_EXPECTED.trim_end());
    // Without a model the gate's wish is on record and the rules' text stands.
    assert_eq!(rules.guardrail_flag, "rules");
    assert!(!rules.llm_ran && rules.cleanup_error.is_none());
    assert!(rules.final_text.contains("นอทเทิร์นมาเรียน่า"));
    // With one, its answer is what gets typed.
    assert!(helped.llm_ran && helped.cleanup_error.is_none());
    assert_eq!(helped.guardrail_flag, "ok");
    assert_text(
        &helped.final_text,
        "สำนักงานจัดการเหตุฉุกเฉินของ Northern Mariana แสดงว่าไม่มีรายงานความเสียหายภายในประเทศ",
    );
    for d in measured.unwrap_or_default() {
        assert!(d.llm_ran && d.cleanup_error.is_none(), "{d:?}");
        // The name in English letters (Gemma 4 E2B writes "Northern Marina").
        assert!(
            d.final_text.contains("Northern") && !d.final_text.contains("นอทเทิร์น"),
            "{}",
            d.final_text
        );
    }
}

/// Assert that the speech model gave a fixture's text. Its int8 arithmetic
/// takes a different path on each kind of processor, and now and then that
/// changes the text: on an x64 processor without AVX2 (old or low-end PCs;
/// measured under emulation) 30 of the 237 public FLEURS test clips came out
/// different, half of them only in spaces or letter case, at the same
/// accuracy; on GitHub's Windows on Arm runner (an Arm Neoverse) the first
/// fixture once came out with a space less. The text is exact where the
/// fixtures were made and checked: x64 with AVX2 (every x64 CI runner) and
/// Apple silicon. Elsewhere it is compared without spaces and letter case, so a
/// change of spacing or capitals alone goes unnoticed there; the exact runs
/// catch it, since that part of the pipeline is the same code everywhere.
#[track_caller]
fn assert_text(got: &str, expected: &str) {
    if exact_text() {
        assert_eq!(got, expected);
    } else {
        let letters = |t: &str| {
            t.chars()
                .filter(|c| !c.is_whitespace())
                .flat_map(char::to_lowercase)
                .collect::<String>()
        };
        assert_eq!(
            letters(got),
            letters(expected),
            "{got:?} is not {expected:?}"
        );
    }
}

fn exact_text() -> bool {
    #[cfg(target_arch = "x86_64")]
    return std::arch::is_x86_feature_detected!("avx2");
    #[cfg(all(target_arch = "aarch64", target_os = "macos"))]
    return true;
    #[cfg(not(any(
        target_arch = "x86_64",
        all(target_arch = "aarch64", target_os = "macos")
    )))]
    return false;
}

/// For comparison only: Microsoft's library started as the client must never
/// start it, without the telemetry switch, so that CI can show what the
/// library leaves in the user's folders then (see `oliv_local::telemetry`).
/// It goes around the engine's check on purpose. Run it in its own process
/// with `ORT_DISABLE_TELEMETRY` and `ORT_RUNNING_UNIT_TESTS` unset, and without
/// a CI service's variables (`CI`, `GITHUB_ACTIONS`, ...), which keep the
/// library quiet by themselves; it checks nothing about the text.
#[test]
#[ignore = "for comparison in CI: starts ONNX Runtime without the telemetry switch"]
fn onnx_runtime_started_without_the_telemetry_switch() {
    for name in [oliv_local::telemetry::SWITCH, oliv_local::telemetry::QUIET] {
        assert!(
            std::env::var_os(name).is_none(),
            "unset {name} for this comparison"
        );
    }
    let store = store();
    let library = oliv_local::runtime::library_path().unwrap();
    oliv_openspeech::init(&library).unwrap();
    let mut model =
        oliv_openspeech::Engine::load(&store.model_dir(), &store.tokenizer(), 2).unwrap();
    let samples = oliv_local::wav::decode(CLIP).unwrap();
    let heard = model
        .transcribe(&samples, &oliv_openspeech::Options::default())
        .unwrap();
    eprintln!("without the switch: {}", heard.text.trim());
    assert!(!heard.text.trim().is_empty());
    drop(model);
    oliv_openspeech::shutdown();
}
