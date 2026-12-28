//! macOS spoken formatting commands, preserving the Python sidecar's fuzzy
//! Thai matching and guarded English matching before per-segment cleanup.
use crate::dictionary::token_spans;
use crate::phonetic::{norm_dist, thai_fold};
use crate::pyu::{has_thai, is_blank, strip};
use std::sync::LazyLock;

const CANONICAL: &[&str] = &[
    "ขึ้นย่อหน้าใหม่",
    "ย่อหน้าใหม่",
    "new paragraph",
    "ขึ้นบรรทัดใหม่",
    "บรรทัดใหม่",
    "new line",
    "newline",
    "bullet point",
];
const THAI: &[(&str, &str)] = &[
    ("ขึ้นย่อหน้าใหม่", "\n\n"),
    ("ย่อหน้าใหม่", "\n\n"),
    ("นิวพารากราฟ", "\n\n"),
    ("ขึ้นบรรทัดใหม่", "\n"),
    ("บรรทัดใหม่", "\n"),
    ("นิวไลน์", "\n"),
    ("บุลเล็ตพอยต์", "\n- "),
];
static ENGLISH: LazyLock<fancy_regex::Regex> = LazyLock::new(|| {
    fancy_regex::Regex::new(
    r"(?i)(?<![A-Za-z0-9฀-๿])(?:newparagraph|new paragraph|bulletpoint|bullet point|new line|newline)(?![A-Za-z0-9฀-๿])"
).unwrap()
});
static FOLDS: LazyLock<Vec<(String, &'static str)>> = LazyLock::new(|| {
    THAI.iter()
        .map(|(p, r)| (thai_fold(p), *r))
        .filter(|(f, _)| f.len() >= 4)
        .collect()
});

pub fn split(text: &str) -> (Vec<String>, Vec<String>) {
    let chars: Vec<char> = text.chars().collect();
    let mut spans: Vec<(usize, usize, &str)> = Vec::new();
    for m in ENGLISH.find_iter(text).flatten() {
        let separator = match m.as_str().to_ascii_lowercase().as_str() {
            "new paragraph" | "newparagraph" => "\n\n",
            "bullet point" | "bulletpoint" => "\n- ",
            _ => "\n",
        };
        spans.push((
            text[..m.start()].chars().count(),
            text[..m.end()].chars().count(),
            separator,
        ));
    }
    if has_thai(text) {
        let tokens = token_spans(text);
        let indices: Vec<usize> = tokens
            .iter()
            .enumerate()
            .filter(|(_, (_, _, t))| !is_blank(t) && has_thai(t))
            .map(|(i, _)| i)
            .collect();
        let mut proposals = Vec::new();
        for a in 0..indices.len() {
            for w in 1..=7 {
                if a + w > indices.len() {
                    break;
                }
                let start = tokens[indices[a]].0;
                let end = tokens[indices[a + w - 1]].1;
                let phrase = chars[start..end].iter().collect::<String>();
                // A correctly heard noun followed by a different adjective
                // (บรรทัดแรก, บรรทัดเดิม) can be within the fuzzy threshold of
                // a line break. Require the sound of ใหม่ after that noun.
                // Still accept the recognizer's บันทัดใหม่ and บรรทัดไหม.
                if let Some((_, tail)) = phrase.rsplit_once("บรรทัด")
                    && thai_fold(tail) != thai_fold("ใหม่")
                {
                    continue;
                }
                let fold = thai_fold(&phrase);
                if fold.len() < 4 {
                    continue;
                }
                for (canonical, repl) in FOLDS.iter() {
                    let distance = norm_dist(&fold, canonical);
                    let threshold = if canonical.len() >= 6 { 0.28 } else { 0.0 };
                    if distance <= threshold {
                        proposals.push((distance, start, end, *repl));
                    }
                }
            }
        }
        proposals.sort_by(|a, b| {
            a.0.total_cmp(&b.0)
                .then_with(|| (b.2 - b.1).cmp(&(a.2 - a.1)))
        });
        let mut claimed = vec![false; chars.len()];
        for (_, start, end, repl) in proposals {
            if claimed[start..end].iter().any(|x| *x) {
                continue;
            }
            claimed[start..end].fill(true);
            spans.push((start, end, repl));
        }
    }
    spans.sort();
    let (mut segments, mut separators): (Vec<String>, Vec<String>) = (Vec::new(), Vec::new());
    let mut last = 0;
    for (start, end, repl) in spans {
        if start < last {
            continue;
        }
        segments.push(chars[last..start].iter().collect());
        separators.push(repl.to_string());
        last = end;
    }
    segments.push(chars[last..].iter().collect());
    let commands = separators.len();
    for (i, segment) in segments.iter_mut().enumerate() {
        if i > 0 {
            *segment = without_pause_marks(segment, true);
        }
        if i < commands {
            *segment = without_pause_marks(segment, false);
        }
    }
    (segments, separators)
}

/// A segment without the marks a recogniser that punctuates writes at the
/// pause around a spoken command (`Title New Line. Body`, `milk, new line,
/// eggs`): a line does not start with one, and a comma or colon before the
/// break is the pause. A stop or question mark before it is kept.
fn without_pause_marks(segment: &str, after_command: bool) -> String {
    let marks: &[char] = if after_command {
        &[',', '.', ';', ':', '!', '?']
    } else {
        &[',', ';', ':']
    };
    let edge = if after_command {
        segment.trim_start().chars().next()
    } else {
        segment.trim_end().chars().last()
    };
    if !edge.is_some_and(|c| marks.contains(&c)) {
        return segment.to_string();
    }
    let mark_or_space = |c: char| marks.contains(&c) || c.is_whitespace();
    if after_command {
        segment.trim_start_matches(mark_or_space).to_string()
    } else {
        segment.trim_end_matches(mark_or_space).to_string()
    }
}

fn lines(segments: &[String], separators: &[String]) -> String {
    static AROUND: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"[ \t]*\n[ \t]*").unwrap());
    static RUNS: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(r"\n{3,}").unwrap());
    let mut text = String::new();
    for (i, segment) in segments.iter().enumerate() {
        text.push_str(segment);
        if let Some(separator) = separators.get(i) {
            text.push_str(separator);
        }
    }
    RUNS.replace_all(&AROUND.replace_all(&text, "\n"), "\n\n")
        .into_owned()
}

pub fn join(segments: &[String], separators: &[String]) -> String {
    strip(&lines(segments, separators)).to_string()
}

/// The line breaks that `join` leaves out, before the first word and after the
/// last: somebody may have more to say.
pub fn around(segments: &[String], separators: &[String]) -> (String, String) {
    let lines = lines(segments, separators);
    let start = lines.len() - lines.trim_start().len();
    let end = lines.trim_end().len().max(start);
    (lines[..start].to_string(), lines[end..].to_string())
}

pub fn apply(text: &str) -> (String, usize) {
    let (segments, separators) = split(text);
    if separators.is_empty() {
        return (text.to_string(), 0);
    }
    let segments: Vec<String> = segments.iter().map(|s| strip(s).to_string()).collect();
    (join(&segments, &separators), separators.len())
}

/// STT bias prompt: explicit override, else the vocabulary joined with ", ",
/// plus formatting commands. `vocabulary` must already be ordered with starred
/// dictionary words first (`dictate::Options::effective_vocabulary`);
/// truncation at 960 chars keeps the head, so starred terms survive.
pub fn initial_prompt(
    explicit: Option<&str>,
    vocabulary: &[String],
    format: bool,
) -> Option<String> {
    let mut user = explicit
        .filter(|s| !is_blank(s))
        .map(|s| strip(s).to_string())
        .unwrap_or_else(|| {
            vocabulary
                .iter()
                .map(|s| strip(s))
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
                .join(", ")
        });
    let commands = if format {
        CANONICAL.join(", ")
    } else {
        String::new()
    };
    if user.is_empty() && commands.is_empty() {
        return None;
    }
    if !user.is_empty() && !commands.is_empty() {
        user = user
            .chars()
            .take(960usize.saturating_sub(commands.chars().count() + 2))
            .collect();
        return Some(if user.is_empty() {
            commands
        } else {
            format!("{user}, {commands}")
        });
    }
    Some(format!("{user}{commands}").chars().take(960).collect())
}

#[cfg(test)]
mod spoken_line_tests {
    use super::*;
    #[test]
    fn a_line_description_is_not_a_command() {
        for word in ["แรก", "นี้", "เดิม", "สุดท้าย"] {
            let s = format!("อ่านบรรทัด{word}ให้ฟัง");
            assert_eq!(apply(&s), (s, 0));
        }
        assert_eq!(
            apply("ทดสอบบรรทัดแรกขึ้นบรรทัดใหม่ทดสอบอีกครั้ง"),
            ("ทดสอบบรรทัดแรก\nทดสอบอีกครั้ง".into(), 1)
        );
    }
}
