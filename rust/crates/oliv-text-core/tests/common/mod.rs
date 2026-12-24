//! Golden-fixture harness: each line is `{"args", "kwargs", "out" | "raises", ...}`.
#![allow(dead_code)]

use std::io::{BufRead, BufReader, Read};
use std::path::PathBuf;

use serde_json::Value;

/// `OLIV_GOLDEN_DIR` points the suite at another fixture directory (e.g. a
/// differential fuzz run against the Python reference); missing fixtures fail the suite.
fn golden_dir() -> Option<PathBuf> {
    std::env::var_os("OLIV_GOLDEN_DIR").map(PathBuf::from)
}

pub fn golden_path(name: &str) -> PathBuf {
    let path = golden_dir()
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/golden"))
        .join(name);
    if path.exists() {
        path
    } else {
        path.with_extension("jsonl.gz")
    }
}

pub fn load(name: &str) -> Vec<Value> {
    let path = golden_path(name);
    let f = std::fs::File::open(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    let reader: Box<dyn Read> = if path.extension().is_some_and(|ext| ext == "gz") {
        Box::new(flate2::read::GzDecoder::new(f))
    } else {
        Box::new(f)
    };
    BufReader::new(reader)
        .lines()
        .map(|l| serde_json::from_str(&l.unwrap()).unwrap())
        .collect()
}

/// A deliberate difference from frozen cases: in the expected output of a
/// case whose first argument is `.0`, `.1` reads `.2`. Each is listed in
/// `oliv-text/UPSTREAM_KNOWN_DIFFS.md`.
pub type Known = (&'static str, &'static str, &'static str);

/// A replaced term keeps the punctuation after it attached; the reference
/// spaced it off.
pub const ATTACHED_PUNCTUATION: &[Known] = &[
    (
        "Grafana, คูเบอร์เนติส",
        "Grafana , Kubernetes",
        "Grafana, Kubernetes",
    ),
    (
        "พอร์ต must survive adjacent to Kubernetes: ",
        "Kubernetes :",
        "Kubernetes:",
    ),
];

/// Run `f` on every case; `Err(name)` stands for a raised exception.
/// Panics with the first few mismatches unless every case matches.
pub fn check(name: &str, f: impl Fn(&Value) -> Result<Value, String>) {
    check_except(name, &[], f)
}

/// [`check`] with the `known` deliberate differences applied; each must
/// change at least one case, so a stale entry fails too.
pub fn check_except(name: &str, known: &[Known], f: impl Fn(&Value) -> Result<Value, String>) {
    let cases = load(name);
    let mut bad = Vec::new();
    let mut used = vec![false; known.len()];
    for c in &cases {
        let got = f(c);
        let mut want = c.get("out").cloned();
        if let (Some(out), Some(arg)) = (&want, c["args"][0].as_str())
            && let Some(i) = known.iter().position(|k| k.0 == arg)
            && out.to_string().contains(known[i].1)
        {
            let text = out.to_string().replace(known[i].1, known[i].2);
            want = Some(serde_json::from_str(&text).unwrap());
            used[i] = true;
        }
        let ok = match (&got, c.get("raises")) {
            (Err(e), Some(r)) => r.as_str() == Some(e.as_str()),
            (Ok(v), None) => Some(v) == want.as_ref(),
            _ => false,
        };
        if !ok {
            bad.push((c, got));
        }
    }
    for (k, used) in known.iter().zip(used) {
        assert!(used, "{name}: no case for the known difference {:?}", k.0);
    }
    if !bad.is_empty() {
        let mut msg = format!("{name}: {} of {} cases differ\n", bad.len(), cases.len());
        for (c, got) in bad.iter().take(8) {
            msg += &format!(
                "  args={} kwargs={}\n    want={}\n    got ={:?}\n",
                c["args"],
                c["kwargs"],
                c.get("out").or(c.get("raises")).unwrap(),
                got
            );
        }
        panic!("{msg}");
    }
    eprintln!("{name}: {} cases ok", cases.len());
}

pub fn s(v: &Value) -> &str {
    v.as_str().expect("string arg")
}

pub fn strs(v: &Value) -> Vec<String> {
    v.as_array()
        .unwrap()
        .iter()
        .map(|x| s(x).to_string())
        .collect()
}
