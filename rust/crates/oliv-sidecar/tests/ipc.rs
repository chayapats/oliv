#[path = "../../oliv-text/tests/common/spoken.rs"]
mod spoken;
use serde_json::{Value, json};
use std::io::Write;
use std::process::{Command, Stdio};
/// Two seconds of a voice.
fn speech() -> String {
    sent(&spoken::spoken(2.0, 0.4))
}
/// As the app sends them.
fn sent(samples: &[f32]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.encode(
        samples
            .iter()
            .flat_map(|s| s.to_le_bytes())
            .collect::<Vec<_>>(),
    )
}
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
    let pcm = speech();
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
    let pcm = speech();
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
    let pcm = speech();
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

/// Answers `generate` after SLEEP seconds with ANSWER, and `stt` with the next
/// text of SAID, or the last, after LISTEN seconds. What it was asked is kept
/// in ASKED.
const HELPER: &str = r#"#!/bin/sh
while read -r line; do
  printf '%s\n' "$line" >> "$ASKED"
  id=$(printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
  case "$line" in
    *'"cmd":"generate"'*) sleep "$SLEEP"
      printf '{"id":%s,"ok":true,"generation":%s,"stop_reason":"stop"}\n' "$id" "$ANSWER";;
    *'"cmd":"stt"'*) sleep "${LISTEN:-0}"
      printf '{"id":%s,"ok":true,"text":"%s"}\n' "$id" "${SAID%%|*}"
      SAID=${SAID#*|};;
    *) printf '{"id":%s,"ok":true,"pid":%s}\n' "$id" "$$";;
  esac
done
"#;

/// The worker with that helper.
fn helper(name: &str) -> Command {
    use std::os::unix::fs::PermissionsExt;
    let helper = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("{name}.sh"));
    std::fs::write(&helper, HELPER).unwrap();
    std::fs::set_permissions(&helper, std::fs::Permissions::from_mode(0o755)).unwrap();
    let mut worker = Command::new(env!("CARGO_BIN_EXE_oliv-sidecar"));
    worker.env("OLIV_INFERENCE_EXECUTABLE", &helper);
    worker
}

/// The replies to `requests` with that helper, what it was asked, and how long
/// it all took.
fn run_with_helper(
    name: &str,
    answer: &str,
    sleep: &str,
    requests: &[Value],
) -> (Vec<Value>, Vec<Value>, std::time::Duration) {
    run_saying("the next one", name, answer, sleep, requests)
}
fn run_saying(
    said: &str,
    name: &str,
    answer: &str,
    sleep: &str,
    requests: &[Value],
) -> (Vec<Value>, Vec<Value>, std::time::Duration) {
    let asked = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("{name}.asked"));
    let _ = std::fs::remove_file(&asked);
    let start = std::time::Instant::now();
    let replies = run_worker(
        helper(name)
            .env("ANSWER", json!(answer).to_string())
            .env("SLEEP", sleep)
            .env("SAID", said)
            .env("ASKED", &asked)
            .env_remove("OLIV_HEARING_FILE"),
        requests,
    );
    let took = start.elapsed();
    let asked = std::fs::read_to_string(&asked).unwrap_or_default();
    let asked = asked
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    (replies, asked, took)
}

fn count(asked: &[Value], cmd: &str) -> usize {
    asked.iter().filter(|r| r["cmd"] == cmd).count()
}

/// A dictation whose speech text is given: two seconds of a voice.
fn dictation(said: &str, options: Value) -> Value {
    let pcm = speech();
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
    assert_eq!(count(&asked, "generate"), 1);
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

/// A voice, a long pause, and the voice again: two parts.
fn long() -> Vec<f32> {
    let voice = spoken::spoken(3.0, 0.4);
    [voice.clone(), vec![0.0; 23 * 16_000], voice].concat()
}

// What is over while the key is held is worked on then, and once.
#[test]
fn a_part_done_ahead_is_not_done_again() {
    let whole = sent(&long());
    let ahead = |options: Value| {
        let mut request = json!({"id":1,"cmd":"ahead","first":true,"pcm_b64":whole});
        for (key, value) in options.as_object().unwrap() {
            request[key] = value.clone();
        }
        request
    };
    let dictate = json!({"id":2,"cmd":"dictate","pcm_b64":whole});
    let run = |name: &str, requests: &[Value]| {
        let (replies, asked, _) = run_with_helper(name, "the next one", "0", requests);
        let counts = (count(&asked, "stt"), count(&asked, "generate"));
        (replies, counts)
    };

    let (alone, counts) = run("whole", std::slice::from_ref(&dictate));
    assert_eq!(alone[0]["final"], "the next one the next one");
    assert_eq!(counts, (2, 2));

    let (replies, counts) = run(
        "ahead",
        &[ahead(json!({})), dictate.clone(), dictate.clone()],
    );
    let done = replies[0]["done"].as_u64().unwrap();
    assert!((16_000 * 3..16_000 * 26).contains(&done), "{done}");
    assert_eq!(replies[1]["final"], alone[0]["final"]);
    assert_eq!(replies[1]["raw"], alone[0]["raw"]);
    // Two for the first, and it is not kept for the one after.
    assert_eq!(counts, (4, 4));

    // Wanted differently in the end: only the text is worked on again.
    let (replies, counts) = run("other", &[ahead(json!({"remove_fillers":true})), dictate]);
    assert_eq!(replies[1]["final"], alone[0]["final"]);
    assert_eq!(counts, (2, 3));

    // Short enough so far to be heard at once.
    let (replies, counts) = run(
        "early",
        &[json!({"id":1,"cmd":"ahead","first":true,"pcm_b64":speech()})],
    );
    assert_eq!(replies[0]["done"], 0);
    assert_eq!(counts, (0, 0));
}

// Each part is cut off and written without the other.
#[test]
fn nothing_is_lost_between_two_parts() {
    let format = json!({"cleanup":false,"format_commands":true});
    for (name, said, options, text) in [
        ("line", "milk new line|eggs", format.clone(), "milk\neggs"),
        (
            "bullets",
            "Buy bullet point milk|bullet point eggs",
            format.clone(),
            "Buy\n- milk\n- eggs",
        ),
        (
            "last-bullet",
            "Buy bullet point milk bullet point|eggs",
            format,
            "Buy\n- milk\n- eggs",
        ),
        (
            "filler",
            "milk|um new line eggs",
            json!({"cleanup":false,"format_commands":true,"remove_fillers":true}),
            "milk\neggs",
        ),
        // Alone it would be what the model writes for silence.
        (
            "caption",
            "This is how you build it.|Thank you for watching.",
            json!({}),
            "This is how you build it. Thank you for watching.",
        ),
    ] {
        let mut request = json!({"id":1,"cmd":"dictate","pcm_b64":sent(&long())});
        for (key, value) in options.as_object().unwrap() {
            request[key] = value.clone();
        }
        let (replies, ..) = run_saying(said, name, "", "0", &[request]);
        assert_eq!(replies[0]["final"], text, "{name}");
    }
}

#[test]
fn a_late_polisher_is_waited_for_once_for_all_parts() {
    let (replies, asked, _) = run_saying(
        "Meet me at the station|and bring the blue folder",
        "late",
        "x",
        "11",
        &[json!({"id":1,"cmd":"dictate","pcm_b64":sent(&long())})],
    );
    let text = "Meet me at the station and bring the blue folder";
    assert_eq!(replies[0]["final"], text);
    assert_eq!((count(&asked, "stt"), count(&asked, "generate")), (2, 1));
    assert!(replies[0]["t_cleanup"].as_f64().unwrap() < 9.0);
}

#[test]
fn a_slow_mac_hears_what_is_left_of_a_long_recording_once() {
    let whole = sent(&long());
    let requests = [
        json!({"id":1,"cmd":"ahead","first":true,"pcm_b64":whole}),
        json!({"id":2,"cmd":"dictate","pcm_b64":whole}),
    ];
    for (seconds, heard) in [("0", [true, true]), ("2.1", [true, false])] {
        let name = format!("slow-{seconds}");
        let asked = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(&name);
        let _ = std::fs::remove_file(&asked);
        run_worker(
            helper(&name)
                .env("LISTEN", seconds)
                .env("SAID", "the next one")
                .env("ANSWER", json!("the next one").to_string())
                .env("SLEEP", "0")
                .env("ASKED", &asked)
                .env(
                    "OLIV_HEARING_FILE",
                    concat!(env!("CARGO_MANIFEST_DIR"), "/Cargo.toml"),
                ),
            &requests,
        );
        let asked = std::fs::read_to_string(&asked).unwrap();
        let asked = asked
            .lines()
            .map(|l| serde_json::from_str::<Value>(l).unwrap());
        let polished = asked.filter(|r| r["cmd"] == "generate");
        let with_sound: Vec<bool> = polished.map(|r| r["pcm_b64"].is_string()).collect();
        assert_eq!(with_sound, heard, "{seconds} s");
    }
}
