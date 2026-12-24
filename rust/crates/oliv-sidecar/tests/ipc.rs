use serde_json::{Value, json};
use std::io::Write;
use std::process::{Command, Stdio};
fn run(requests: &[Value]) -> Vec<Value> {
    let mut worker = Command::new(env!("CARGO_BIN_EXE_oliv-sidecar"));
    worker.env_remove("OLIV_INFERENCE_EXECUTABLE");
    run_worker(&mut worker, requests)
}
fn run_worker(worker: &mut Command, requests: &[Value]) -> Vec<Value> {
    let mut child = worker
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    for request in requests {
        writeln!(input, "{request}").unwrap();
    }
    drop(input);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    String::from_utf8(output.stdout)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect()
}
#[test]
fn ping_silence_and_text_work_without_inference() {
    let replies = run(&[
        json!({"id":4,"cmd":"ping"}),
        json!({"id":5,"cmd":"dictate","pcm_b64":"AAAAAA=="}),
        json!({"id":6,"cmd":"text","cleanup":false,"format_commands":true,"text":"hello new line world"}),
    ]);
    assert_eq!(replies.len(), 3);
    assert_eq!(replies[0]["runtime"], "rust-core");
    assert_eq!(replies[0]["id"], 4);
    assert_eq!(replies[1]["no_speech"], true);
    assert_eq!(replies[2]["final"], "hello\nworld");
}
// A program that ends before its first answer, as macOS ends one whose library
// is missing: every request that needs a model says so, and the worker stays.
#[test]
fn a_helper_that_cannot_start_has_its_own_code() {
    use base64::Engine;
    let pcm = base64::engine::general_purpose::STANDARD.encode(0.1f32.to_le_bytes().repeat(16_000));
    let replies = run_worker(
        Command::new(env!("CARGO_BIN_EXE_oliv-sidecar"))
            .env("OLIV_INFERENCE_EXECUTABLE", "/usr/bin/false"),
        &[
            json!({"id":1,"cmd":"warm"}),
            json!({"id":2,"cmd":"dictate","pcm_b64":pcm}),
            json!({"id":3,"cmd":"ping"}),
        ],
    );
    for reply in &replies[..2] {
        assert_eq!(reply["ok"], false);
        assert_eq!(reply["code"], "helperCannotStart");
        assert_eq!(reply["reason"], "exit status: 1");
    }
    assert_eq!(replies[2]["ok"], true);
}
#[test]
fn bad_request_does_not_poison_following_request() {
    let replies = run(&[
        json!(["not an object"]),
        json!({"id":2,"cmd":"dictate","pcm_b64":"invalid"}),
        json!({"id":3,"cmd":"ping"}),
    ]);
    assert_eq!(replies[0]["code"], "invalidRequest");
    assert_eq!(replies[1]["ok"], false);
    assert_eq!(replies[2]["ok"], true);
    assert_eq!(replies[2]["id"], 3);
}
#[test]
fn evaluation_replay_runs_text_stage_without_inference() {
    use base64::Engine;
    // One second of a 0.1-amplitude square wave: well above the silence gate.
    let pcm: Vec<u8> = (0..16000)
        .flat_map(|i| (if i % 2 == 0 { 0.1f32 } else { -0.1 }).to_le_bytes())
        .collect();
    let pcm = base64::engine::general_purpose::STANDARD.encode(pcm);
    let replies = run(&[
        json!({"id":1,"cmd":"dictate","pcm_b64":pcm,"stt_text":"ไปดูล็อกในกราฟาน่า",
            "cleanup_llm":false,"vocabulary":["Grafana"]}),
        json!({"id":2,"cmd":"dictate","pcm_b64":pcm,"stt_text":"สวัสดีครับ","cleanup":false}),
    ]);
    assert_eq!(replies[0]["ok"], true, "{}", replies[0]);
    assert_eq!(replies[0]["stt_replayed"], true);
    assert_eq!(replies[0]["raw"], "ไปดูล็อกในกราฟาน่า");
    assert!(replies[0]["final"].as_str().unwrap().contains("Grafana"));
    assert_eq!(replies[0]["guardrail_flag"], "llmError->dict");
    assert_eq!(replies[1]["final"], "สวัสดีครับ");
}

// The server's `/v1/clean` has a text and no recording: it goes through the
// same steps as a dictation.
#[test]
fn a_text_without_a_recording_is_cleaned_like_a_dictation() {
    let replies = run(&[
        json!({"id":1,"cmd":"dictate","engine":"oliv-typhoon-bi-v2","wav_path":"",
        "stt_text":"เปิดโอลีฟ new line จบ","cleanup_llm":false,"format_commands":true,
        "dictionary":[{"word":"OLIV","correction":"โอลีฟ"}]}),
        json!({"id":2,"cmd":"dictate","engine":"oliv-typhoon-bi-v2"}),
    ]);
    assert_eq!(replies[0]["ok"], true, "{}", replies[0]);
    assert_eq!(replies[0]["final"], "เปิด OLIV\nจบ");
    assert_eq!(replies[1]["code"], "invalidAudio");
}

// Cancellation must not require the model helper.
#[test]
fn release_cancels_preview_and_accepts_the_next_final() {
    use base64::Engine;
    let pcm: Vec<u8> = (0..16000)
        .flat_map(|i| (if i % 2 == 0 { 0.1f32 } else { -0.1 }).to_le_bytes())
        .collect();
    let pcm = base64::engine::general_purpose::STANDARD.encode(pcm);
    let result = run(&[
        json!({"cmd":"cancel_preview","through":7}),
        json!({"id":1,"cmd":"preview","preview_seq":7,"pcm_b64":pcm}),
        json!({"id":2,"cmd":"dictate","cleanup":false,"pcm_b64":pcm,"stt_text":"final words"}),
        json!({"id":3,"cmd":"preview","preview_seq":8,"pcm_b64":pcm}),
    ]);
    assert_eq!(result.len(), 3);
    assert_eq!(result[0]["skipped"], "cancelled");
    assert_eq!(result[1]["final"], "final words");
    assert_eq!(result[1]["engine"], "oliv-typhoon-bi-v2");
    // The next preview is the helper's again, and there is none here.
    assert_eq!(result[2]["code"], "Inference runtime not configured");
}

#[test]
fn no_other_engine_and_no_download() {
    let replies = run(&[
        json!({"cmd":"warm","engine":"openspeech-int8"}),
        json!({"cmd":"dictate","engine":"openspeech-int8","stt_text":"audio"}),
        json!({"cmd":"preview","engine":"typhoon-turbo-mlx"}),
        json!({"cmd":"api_dictate"}),
        json!({"cmd":"download","repos":["unknown"]}),
    ]);
    assert_eq!(
        replies
            .iter()
            .map(|r| r["code"].as_str().unwrap())
            .collect::<Vec<_>>(),
        [
            "unsupportedEngine",
            "unsupportedEngine",
            "previewUnavailable",
            "invalidCommand",
            "invalidCommand"
        ]
    );
}

/// Answers `generate` after SLEEP seconds with ANSWER, and `stt` with a fixed
/// text. What it was asked is kept in ASKED.
const HELPER: &str = r#"#!/bin/sh
while read -r line; do
  printf '%s\n' "$line" >> "$ASKED"
  id=$(printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
  case "$line" in
    *'"cmd":"generate"'*) sleep "$SLEEP"
      printf '{"id":%s,"ok":true,"generation":%s,"stop_reason":"stop"}\n' "$id" "$ANSWER";;
    *'"cmd":"stt"'*) printf '{"id":%s,"ok":true,"text":"the next one"}\n' "$id";;
    *) printf '{"id":%s,"ok":true,"pid":%s}\n' "$id" "$$";;
  esac
done
"#;

/// The replies to `requests` with that helper, what it was asked to write, and
/// how long it all took.
fn run_with_helper(
    name: &str,
    answer: &str,
    sleep: &str,
    requests: &[Value],
) -> (Vec<Value>, Vec<Value>, std::time::Duration) {
    use std::os::unix::fs::PermissionsExt;
    let helper = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("{name}.sh"));
    let asked = helper.with_extension("asked");
    std::fs::write(&helper, HELPER).unwrap();
    std::fs::set_permissions(&helper, std::fs::Permissions::from_mode(0o755)).unwrap();
    let _ = std::fs::remove_file(&asked);
    let start = std::time::Instant::now();
    let replies = run_worker(
        Command::new(env!("CARGO_BIN_EXE_oliv-sidecar"))
            .env("OLIV_INFERENCE_EXECUTABLE", &helper)
            .env("ANSWER", json!(answer).to_string())
            .env("SLEEP", sleep)
            .env("ASKED", &asked)
            .env_remove("OLIV_HEARING_FILE"),
        requests,
    );
    let took = start.elapsed();
    let asked = std::fs::read_to_string(&asked).unwrap_or_default();
    let asked = asked
        .lines()
        .map(|l| serde_json::from_str::<Value>(l).unwrap())
        .filter(|r| r["cmd"] == "generate")
        .collect();
    (replies, asked, took)
}

/// A dictation whose speech text is given: two seconds of a square wave.
fn dictation(said: &str, options: Value) -> Value {
    use base64::Engine;
    let pcm: Vec<u8> = (0..32_000)
        .flat_map(|i| (if i % 2 == 0 { 0.1f32 } else { -0.1 }).to_le_bytes())
        .collect();
    let pcm = base64::engine::general_purpose::STANDARD.encode(pcm);
    let mut request = json!({"id":1,"cmd":"dictate","pcm_b64":pcm,"stt_text":said});
    for (key, value) in options.as_object().unwrap() {
        request[key] = value.clone();
    }
    request
}

// The app gives a worker up that is silent for too long, and one line after the
// other must not wait for a model that is stuck.
#[test]
fn a_stuck_model_is_waited_for_once_a_dictation() {
    let (replies, asked, took) = run_with_helper(
        "stuck",
        "x",
        "11",
        &[
            dictation(
                "ข้าว new line แกงจืด new line ผลไม้ new line น้ำแข็ง",
                json!({"format_commands":true}),
            ),
            json!({"id":2,"cmd":"ping"}),
        ],
    );
    assert_eq!(replies[0]["final"], "ข้าว\nแกงจืด\nผลไม้\nน้ำแข็ง");
    assert_eq!(replies[1]["ok"], true);
    assert_eq!(asked.len(), 1);
    assert!(took.as_secs() < 14, "{took:?}");
}

#[test]
fn fillers_are_left_out_of_a_draft_that_is_typed() {
    let on = json!({"remove_fillers":true});
    let (replies, ..) = run_with_helper(
        "fillers-refused",
        "",
        "0",
        &[
            dictation("เอ่อ เก้าอี้ตัวนี้นั่งสบายดีนะ", on.clone()),
            dictation("Um, the garden needs, uh, water", on.clone()),
            // Switched off, a refused answer changes nothing.
            dictation("เอ่อ เก้าอี้ตัวนี้นั่งสบายดีนะ", json!({})),
        ],
    );
    assert_eq!(replies[0]["final"], "เก้าอี้ตัวนี้นั่งสบายดีนะ");
    assert_eq!(replies[1]["final"], "the garden needs, water");
    assert_eq!(replies[2]["final"], "เอ่อ เก้าอี้ตัวนี้นั่งสบายดีนะ");
    // What the model left in is a word.
    let word = "French verbs in er are easy";
    let (replies, ..) = run_with_helper("fillers-kept", word, "0", &[dictation(word, on)]);
    assert_eq!(replies[0]["final"], word);
}
