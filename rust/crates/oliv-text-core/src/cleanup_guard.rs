//! Edits of an accepted cleanup generation that are put back, shared by the
//! Mac pipeline (`oliv-text`) and the OLIV server (`server/oliv-api`) so the
//! two can't drift: edits to a listed Thai-script term
//! ([`protect_listed_terms`]) and Thai speech the model rewrote
//! ([`keep_thai_speech`]). Each pipeline runs them after its own guardrail
//! accepts a generation.

use std::collections::HashMap;

use crate::dictionary::token_spans;
use crate::phonetic::{correct_with_thai_vocab, thai_fold};
use crate::pyu::{has_thai, is_space, is_thai, strip};

/// Flag for a generation that passed the guardrail but rewrote a listed term.
pub const RESTRICTED_FLAG: &str = "ok-termKept";

/// Revert any edit the cleanup model made to a listed Thai-script vocabulary
/// term present in `dict_text`: the user's list states the spelling they want
/// (ยูทูบ stays ยูทูบ, a re-spelled name stays as listed). Every other edit is
/// kept: on Thai ContextASR Bench, reverting the model's Thai-only edits as
/// well raised CER on ordinary speech, because its deletions mostly remove
/// repeated or hallucinated ASR text. Returns the text and the edits reverted.
pub fn protect_listed_terms(dict_text: &str, cand: &str, vocab: &[String]) -> (String, usize) {
    let a: Vec<char> = dict_text.chars().collect();
    let mut protected = vec![false; a.len()];
    for term in vocab.iter().map(|t| strip(t)).filter(|t| has_thai(t)) {
        mark(&a, &term.chars().collect::<Vec<_>>(), &mut protected);
    }
    if !protected.contains(&true) {
        return (cand.to_string(), 0);
    }
    let b: Vec<char> = cand.chars().collect();
    let runs = align(&a, &b);
    let revert: Vec<bool> = runs
        .iter()
        .map(|(eq, run)| !eq && run.a.iter().any(|&k| protected[k]))
        .collect();
    rebuild(&a, &b, &runs, &revert)
}

/// Sets `marks` over every occurrence of `term` in `text`.
/// `mark`, but a term that starts or ends with an ASCII letter or digit
/// only matches whole there: `NAT` doesn't mark the start of `Nattapong`.
/// Thai edges still match inside text, which has no spaces between words.
fn mark_whole(text: &[char], term: &[char], marks: &mut [bool]) {
    if term.is_empty() || term.len() > text.len() {
        return;
    }
    let alnum = |c: &char| c.is_ascii_alphanumeric();
    for i in 0..=text.len() - term.len() {
        let j = i + term.len();
        if text[i..j] != *term {
            continue;
        }
        let open = !term.first().is_some_and(alnum) || i == 0 || !alnum(&text[i - 1]);
        let close = !term.last().is_some_and(alnum) || j == text.len() || !alnum(&text[j]);
        if open && close {
            marks[i..j].iter_mut().for_each(|p| *p = true);
        }
    }
}

fn mark(text: &[char], term: &[char], marks: &mut [bool]) {
    if term.is_empty() || term.len() > text.len() {
        return;
    }
    for i in 0..=text.len() - term.len() {
        if text[i..i + term.len()] == *term {
            marks[i..i + term.len()].iter_mut().for_each(|p| *p = true);
        }
    }
}

/// One edit of the alignment between dict text `a` and candidate `b`: where
/// it starts in `a`, the indices it covers on each side, those of `b` it wrote
/// (inserted or substituted, not matched), and its cost in letters:
/// insertions, deletions and substitutions, not counting whitespace.
struct Edit {
    at: usize,
    a: Vec<usize>,
    b: Vec<usize>,
    written: Vec<usize>,
    cost: usize,
}

/// Character alignment of `a` and `b` (Levenshtein) as alternating equal runs
/// (`true`) and edits; edits split by one or two coincidentally equal letters
/// form one edit.
fn align(a: &[char], b: &[char]) -> Vec<(bool, Edit)> {
    let (n, m) = (a.len(), b.len());
    let w = m + 1;
    let mut dp = vec![0u32; (n + 1) * w];
    for (j, cell) in dp.iter_mut().take(w).enumerate() {
        *cell = j as u32;
    }
    for i in 1..=n {
        dp[i * w] = i as u32;
        for j in 1..=m {
            let sub = dp[(i - 1) * w + j - 1] + u32::from(a[i - 1] != b[j - 1]);
            dp[i * w + j] = sub.min(dp[(i - 1) * w + j] + 1).min(dp[i * w + j - 1] + 1);
        }
    }
    // Backtrace into (dict index, cand index) steps; None marks a gap.
    let mut steps: Vec<(Option<usize>, Option<usize>)> = Vec::with_capacity(n.max(m));
    let (mut i, mut j) = (n, m);
    while i > 0 || j > 0 {
        if i > 0
            && j > 0
            && dp[i * w + j] == dp[(i - 1) * w + j - 1] + u32::from(a[i - 1] != b[j - 1])
        {
            steps.push((Some(i - 1), Some(j - 1)));
            i -= 1;
            j -= 1;
        } else if i > 0 && dp[i * w + j] == dp[(i - 1) * w + j] + 1 {
            steps.push((Some(i - 1), None));
            i -= 1;
        } else {
            steps.push((None, Some(j - 1)));
            j -= 1;
        }
    }
    steps.reverse();
    // Runs of (equal, dict indices, cand indices).
    let mut runs: Vec<(bool, Edit)> = Vec::new();
    let mut at = 0;
    for (x, y) in steps {
        let equal = matches!((x, y), (Some(x), Some(y)) if a[x] == b[y]);
        let absorb = !equal
            && runs.len() >= 2
            && runs[runs.len() - 1].0
            && runs[runs.len() - 1].1.a.len() <= 2;
        if absorb {
            let (_, e) = runs.pop().unwrap();
            let last = &mut runs.last_mut().unwrap().1;
            last.a.extend(e.a);
            last.b.extend(e.b);
            last.cost += e.cost;
        }
        let written = if equal { None } else { y };
        let blank = x.is_none_or(|x| is_space(a[x])) && y.is_none_or(|y| is_space(b[y]));
        let cost = usize::from(!equal && !blank);
        match runs.last_mut() {
            Some((eq, run)) if *eq == equal => {
                run.a.extend(x);
                run.b.extend(y);
                run.written.extend(written);
                run.cost += cost;
            }
            _ => runs.push((
                equal,
                Edit {
                    at,
                    a: x.into_iter().collect(),
                    b: y.into_iter().collect(),
                    written: written.into_iter().collect(),
                    cost,
                },
            )),
        }
        if let Some(x) = x {
            at = x + 1;
        }
    }
    runs
}

/// `b` with every run flagged in `revert` put back to `a`'s text; returns the
/// text and the number of edits reverted.
fn rebuild(a: &[char], b: &[char], runs: &[(bool, Edit)], revert: &[bool]) -> (String, usize) {
    let mut out = String::with_capacity(a.len().max(b.len()) * 3);
    for ((_, run), &back) in runs.iter().zip(revert) {
        if back {
            out.extend(run.a.iter().map(|&k| a[k]));
        } else {
            out.extend(run.b.iter().map(|&k| b[k]));
        }
    }
    (out, revert.iter().filter(|&&r| r).count())
}

/// Flag for a generation that passed the guardrail but rewrote Thai speech.
pub const THAI_KEPT_FLAG: &str = "ok-thaiKept";

/// Letters of Pali and Sanskrit spelling (ณ ศ ษ ฐ ฒ ภ ...). Thai names and
/// native words use them (ณัฐพงศ์, ศาสนา); transliterated English does not.
fn is_pali_letter(c: char) -> bool {
    "ฆฌญฎฏฐฑฒณศษภ".contains(c)
}

/// English loanwords whose usual Thai spelling has a Pali letter anyway
/// (the ศ of ออฟฟิศ): there it is no sign of a Thai name.
const PALI_LOANWORDS: &[&str] = &["ออฟฟิศ", "ไอศกรีม", "ไอศครีม"];

/// A span spelled like a Thai word or name: a Pali letter outside the
/// loanwords above.
fn spelled_thai(old: &[char]) -> bool {
    let mut text: String = old.iter().collect();
    for word in PALI_LOANWORDS {
        text = text.replace(word, "");
    }
    text.chars().any(is_pali_letter)
}

/// The largest Thai edit kept without a closer look, in letters changed: a
/// letter or two (เจส → เศส, รุกรัน → รุกราน, ลูก → รูป).
const THAI_EDIT_MAX_CHARS: usize = 2;
/// A small edit or deletion this close to a reverted rewrite (a short word
/// between them, no space) belongs to it: เจ็ดร้อยหกสิบ → เจ็ดสิบหก aligns
/// as a substitution, หก, then a deletion.
const THAI_EDIT_GAP: usize = 4;

/// The shortest stretch of Thai speech, in letters, that is put back when the
/// model leaves it out. On FLEURS Thai its shorter deletions are stutters and
/// garbled words as often as speech; from ten letters on they were speech
/// (ฟาโรห์ผู้ล่วงลับ → ฟาโรห์, a phrase between two สนธิสัญญา skipped).
const DROPPED_MIN_CHARS: usize = 10;
/// Letters in a row that a stretch shares with the rest of the text to count
/// as said there too, and the share of the stretch that must be: a sentence
/// read three times, a phrase the recogniser looped.
const SAID_AGAIN_RUN: usize = 5;
const SAID_AGAIN_SHARE: f64 = 0.6;

/// Whether `a[lo..hi]` is said again in the rest of `a`: most of its letters
/// stand there too, in runs of [`SAID_AGAIN_RUN`] or more.
fn said_again(a: &[char], lo: usize, hi: usize) -> bool {
    let letters =
        |part: &[char]| -> Vec<char> { part.iter().copied().filter(|c| !is_space(*c)).collect() };
    let gone = letters(&a[lo..hi]);
    // A gap between the two sides, so no run crosses the place of the stretch.
    let mut rest = letters(&a[..lo]);
    rest.push('\n');
    rest.extend(letters(&a[hi..]));
    let mut starts: HashMap<&[char], Vec<usize>> = HashMap::new();
    for (at, run) in rest.windows(SAID_AGAIN_RUN).enumerate() {
        starts.entry(run).or_default().push(at);
    }
    let (mut at, mut shared) = (0, 0);
    while at + SAID_AGAIN_RUN <= gone.len() {
        let longest = starts
            .get(&gone[at..at + SAID_AGAIN_RUN])
            .into_iter()
            .flatten()
            .map(|&from| {
                gone[at..]
                    .iter()
                    .zip(&rest[from..])
                    .take_while(|(x, y)| x == y)
                    .count()
            })
            .max()
            .unwrap_or(0);
        shared += longest;
        at += longest.max(1);
    }
    shared as f64 >= SAID_AGAIN_SHARE * gone.len() as f64
}

/// Whether the edit leaves out a stretch of Thai speech: [`DROPPED_MIN_CHARS`]
/// of its letters or more are gone, no more than a letter or two is written
/// in their place, and the stretch is not said again elsewhere in the text.
fn drops_speech(a: &[char], b: &[char], run: &Edit) -> bool {
    let thai = |c: char| is_thai(c) && c != 'ๆ';
    let (Some(&lo), Some(&hi)) = (run.a.first(), run.a.last()) else {
        return false;
    };
    let count = |of: &[usize], text: &[char]| of.iter().filter(|&&k| thai(text[k])).count();
    let written = count(&run.written, b);
    // Letters of the stretch the edit kept: those of `b` it did not write.
    let kept = count(&run.b, b) - written;
    written <= THAI_EDIT_MAX_CHARS
        && count(&run.a, a) >= kept + DROPPED_MIN_CHARS
        && !run.b.iter().any(|&k| b[k].is_ascii_alphanumeric())
        && !run.a.iter().any(|&k| a[k].is_ascii_alphanumeric())
        && !said_again(a, lo, hi + 1)
}

/// How far apart a loanword's two spellings may sound and still be one word.
const SAME_WORD_MOST: f64 = 0.3;

/// `text` with every stretch that is the reference's word in the other script
/// written the reference's way: Thai letters where the reference has the
/// same word in Latin letters, or Latin where it has Thai, the two sounding
/// alike. For a score that takes a loanword in either script as right.
pub fn in_script_of(reference: &str, text: &str) -> String {
    let a: Vec<char> = reference.chars().collect();
    let b: Vec<char> = text.chars().collect();
    let runs = align(&a, &b);
    let thai = |s: &str| s.chars().any(is_thai);
    let latin = |s: &str| s.chars().any(|c| c.is_ascii_alphabetic());
    let theirs: Vec<bool> = runs
        .iter()
        .map(|(eq, run)| {
            let old: String = run.a.iter().map(|&k| a[k]).collect();
            let new: String = run.b.iter().map(|&k| b[k]).collect();
            let other_script = (thai(&old) && !latin(&old) && latin(&new) && !thai(&new))
                || (latin(&old) && !thai(&old) && thai(&new) && !latin(&new));
            !eq && other_script && crate::sound::same_word(&old, &new, SAME_WORD_MOST)
        })
        .collect();
    rebuild(&a, &b, &runs, &theirs).0
}

/// Whether the edit writes a translation of the Thai it replaces
/// ([`crate::sound::translated`]).
fn translates(old: &[char], new: &[char]) -> bool {
    old.iter().copied().any(is_thai) && {
        let (old, new): (String, String) = (old.iter().collect(), new.iter().collect());
        crate::sound::translated(&old, &new)
    }
}

/// Where the cleanup model wrote Latin letters over Thai ones: the Thai, the
/// Latin, how far apart the two sound ([`crate::sound::sound_apart`]) and
/// whether the Latin translates the Thai ([`crate::sound::translated`]).
/// Thai-spelled English written in English sounds the same; Thai speech
/// translated does not.
pub fn latin_over_thai(dict_text: &str, cand: &str) -> Vec<(String, String, f64, bool)> {
    let a: Vec<char> = dict_text.chars().collect();
    let b: Vec<char> = cand.chars().collect();
    align(&a, &b)
        .iter()
        .filter(|(eq, _)| !eq)
        .filter_map(|(_, run)| {
            let old: String = run.a.iter().map(|&k| a[k]).collect();
            let new: String = run.b.iter().map(|&k| b[k]).collect();
            let over = old.chars().any(is_thai) && new.chars().any(|c| c.is_ascii_alphabetic());
            over.then(|| {
                let far = crate::sound::sound_apart(&old, &new);
                let translated = crate::sound::translated(&old, &new);
                (old, new, far, translated)
            })
        })
        .collect()
}

/// Revert what the cleanup model did to Thai speech beyond its job, which is
/// writing Thai-spelled English in English:
///
/// - a Thai rewrite changing more than [`THAI_EDIT_MAX_CHARS`] letters that
///   is not a re-spelling of the same word: a misheard name turned into other
///   words (on FLEURS Thai มาเทอรี่ → มาเจอรีวิว, "came to meet" + "review";
///   เกรทยามาส, Great Yarmouth, → กระท่อม, "cottage"), a number changed;
/// - Latin written over a span spelled with Pali letters, a Thai word or name
///   romanized (ศาสนคริสต์ → Christian, ณัฐพงศ์ → Nattapong);
/// - Latin that does not sound like the Thai it is written over: Thai speech
///   translated (ตอบอีเมลลูกค้า → reply email customer; a short dictation in
///   plain Thai came out in English);
/// - a stretch of [`DROPPED_MIN_CHARS`] Thai letters or more left out that is
///   not said again elsewhere: the model skipped from one occurrence of a word
///   to the next, or stopped before the closing words.
///
/// Other deletions are kept (they remove repeated or hallucinated ASR text),
/// as are one- or two-letter spelling repairs, re-spellings of the same word,
/// and edits that write a term from `vocab` (other Latin words written with
/// the term must still sound like the Thai). Returns the text and the edits
/// reverted.
pub fn keep_thai_speech(dict_text: &str, cand: &str, vocab: &[String]) -> (String, usize) {
    let a: Vec<char> = dict_text.chars().collect();
    let b: Vec<char> = cand.chars().collect();
    let mut listed = vec![false; b.len()];
    let low: Vec<char> = b.iter().map(char::to_ascii_lowercase).collect();
    for term in vocab.iter().map(|t| strip(t)) {
        let term: Vec<char> = term.chars().map(|c| c.to_ascii_lowercase()).collect();
        mark_whole(&low, &term, &mut listed);
    }
    let spans = token_spans(dict_text);
    let runs = align(&a, &b);
    let mut revert: Vec<bool> = runs
        .iter()
        .map(|(eq, run)| {
            if *eq {
                return false;
            }
            let new: Vec<char> = run.b.iter().map(|&k| b[k]).collect();
            let old: Vec<char> = run.a.iter().map(|&k| a[k]).collect();
            if run.b.iter().any(|&k| listed[k]) {
                // The term licenses its own letters, not other Latin words
                // written with it over the same Thai (บิวท์ใหม่ขึ้น → build new up).
                let beside = run
                    .b
                    .iter()
                    .any(|&k| !listed[k] && b[k].is_ascii_alphabetic());
                return beside && translates(&old, &new);
            }
            if new.iter().any(char::is_ascii_alphabetic) {
                return spelled_thai(&old) || translates(&old, &new);
            }
            if drops_speech(&a, &b, run) {
                return true;
            }
            // ๆ (mai yamok) only abbreviates a repeated word (ต่างต่าง → ต่างๆ).
            if old.iter().any(char::is_ascii_alphabetic)
                || !run.written.iter().any(|&k| is_thai(b[k]) && b[k] != 'ๆ')
                || run.cost <= THAI_EDIT_MAX_CHARS
            {
                return false;
            }
            !respells(&a, &spans, run, &new)
        })
        .collect();
    // Small Thai edits and deletions next to a reverted rewrite are part of it.
    let thai_only = |run: &Edit| {
        !run.a.iter().any(|&k| a[k].is_ascii_alphabetic())
            && !run
                .b
                .iter()
                .any(|&k| b[k].is_ascii_alphabetic() || listed[k])
    };
    let close = |run: &Edit| run.a.len() <= THAI_EDIT_GAP && !run.a.iter().any(|&k| is_space(a[k]));
    for i in 0..runs.len() {
        if !revert[i] {
            continue;
        }
        for step in [-2isize, 2] {
            let mut k = i as isize + step;
            while k >= 0
                && (k as usize) < runs.len()
                && close(&runs[(k - step / 2) as usize].1)
                && thai_only(&runs[k as usize].1)
            {
                revert[k as usize] = true;
                k += step;
            }
        }
    }
    rebuild(&a, &b, &runs, &revert)
}

/// Whether an edit only re-spells the dict-text words it touches: with the
/// edit applied they keep their royin sound skeleton (สาด → สัตว์, ย่า → หญ้า)
/// or differ only in silent letters (พัน → พันธุ์), or the Thai-script
/// vocabulary matcher takes them for the same word spelled another way
/// (เมลเบิล / เมลเบิร์น).
fn respells(a: &[char], spans: &[(usize, usize, String)], run: &Edit, new: &[char]) -> bool {
    let (lo, hi) = match (run.a.first(), run.a.last()) {
        (Some(&lo), Some(&hi)) => (lo, hi + 1),
        _ => (run.at, run.at),
    };
    // The words the edit touches and one more on each side, so a one-word
    // window does not make a two-letter re-spelling look like a rewrite.
    let first = spans.iter().position(|s| s.1 > lo).unwrap_or(spans.len());
    let last = spans.iter().rposition(|s| s.0 < hi).unwrap_or(0);
    let start = spans
        .get(first.saturating_sub(1))
        .map_or(lo, |s| s.0.min(lo));
    let end = spans
        .get(last + 1)
        .or(spans.get(last))
        .map_or(hi, |s| s.1.max(hi));
    let words: String = a[start..end].iter().collect();
    let edited: String = a[start..lo]
        .iter()
        .chain(new.iter().filter(|c| !is_space(**c)))
        .chain(&a[hi..end])
        .collect();
    if edited.chars().any(|c| c.is_ascii_alphanumeric()) {
        return false;
    }
    let sound = thai_fold(&words);
    (!sound.is_empty() && sound == thai_fold(&edited))
        || unsilenced(&words) == unsilenced(&edited)
        || correct_with_thai_vocab(&words, &[edited]).1 > 0
}

/// Thai text without the letters thanthakhat (์) silences: the consonant it
/// sits on and a vowel mark on that consonant, as in the vocabulary matcher's
/// spelling key.
fn unsilenced(text: &str) -> Vec<char> {
    let mut out: Vec<char> = Vec::with_capacity(text.len());
    for c in text.chars() {
        if c == '\u{e4c}' {
            while out
                .last()
                .is_some_and(|p| matches!(p, '\u{e34}'..='\u{e39}'))
            {
                out.pop();
            }
            out.pop();
        } else {
            out.push(c);
        }
    }
    out
}

#[cfg(test)]
mod protect_tests {
    use super::protect_listed_terms;
    fn r(dict: &str, cand: &str, vocab: &[&str]) -> (String, usize) {
        let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
        protect_listed_terms(dict, cand, &vocab)
    }
    #[test]
    fn listed_thai_terms_keep_their_spelling() {
        let (t, n) = r("เปิดยูทูบดู log", "เปิด YouTube ดู log", &["ยูทูบ"]);
        assert_eq!((t.as_str(), n), ("เปิดยูทูบดู log", 1));
        let (t, n) = r("คุณธีรศิลป์ยิงเข้า", "คุณทีรศิลป์ยิงเข้า", &["ธีรศิลป์", "Grafana"]);
        assert_eq!((t.as_str(), n), ("คุณธีรศิลป์ยิงเข้า", 1));
    }
    #[test]
    fn other_edits_are_kept() {
        // Restorations, spelling repairs and deletions away from listed terms.
        let cand = "restart server แล้วไปเมลเบิร์น";
        assert_eq!(r("รีสตาร์ทเซิร์ฟเวอร์แล้วไปเมลเบิ้ลครับ", cand, &["ยูทูบ"]).0, cand);
        let (t, n) = r(
            "เปิดยูทูบแล้ว restart เซิร์ฟเวอร์",
            "เปิดยูทูบแล้ว restart server",
            &["ยูทูบ"],
        );
        assert_eq!((t.as_str(), n), ("เปิดยูทูบแล้ว restart server", 0));
        assert_eq!(r("เปิดยูทูบดู", "เปิด YouTube ดู", &[]).0, "เปิด YouTube ดู");
    }
}

#[cfg(test)]
mod thai_speech_tests {
    use super::keep_thai_speech;
    fn k(dict: &str, cand: &str, vocab: &[&str]) -> (String, usize) {
        let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
        keep_thai_speech(dict, cand, &vocab)
    }

    #[test]
    fn rewritten_thai_speech_is_put_back() {
        // FLEURS Thai: a misheard surname turned into มาเจอ ("came to meet")
        // and รีวิว ("review"); both edits are one rewrite of the name.
        let dict = "เมื่อวานนี้มาเทอรี่ได้สาบาน";
        let (t, n) = k(dict, "เมื่อวานนี้มาเจอรีวิวได้สาบาน", &[]);
        assert_eq!((t.as_str(), n), (dict, 2));
        // A number the model changed, and a word it replaced with another.
        let dict = "ส่งไฟล์มาเจ็ดร้อยหกสิบหน้า";
        assert_eq!(k(dict, "ส่งไฟล์มาเจ็ดสิบหกหน้า", &[]).0, dict);
        // FLEURS Thai: a garbled place name and a garbled word replaced by
        // other Thai words.
        let dict = "รักษาในโรงพยาบาลในเกรทยามาส";
        assert_eq!(k(dict, "รักษาในโรงพยาบาลในกระท่อม", &[]).0, dict);
        let dict = "ในหมู่นักสะสมสแตมบางคน";
        assert_eq!(k(dict, "ในหมู่นักสะสมตามคน", &[]).0, dict);
    }

    #[test]
    fn romanized_thai_names_are_put_back() {
        let dict = "นัดคุณณัฐพงศ์ไว้บ่ายสอง";
        let (t, n) = k(dict, "นัดคุณ Nattapong ไว้บ่ายสอง", &[]);
        assert_eq!((t.as_str(), n), (dict, 1));
        // FLEURS Thai: ศาสนคริสต์ written as "Christian".
        assert_eq!(
            k("ในช่วงก่อนศาสนคริสต์", "ในช่วงก่อน Christian", &[]).0,
            "ในช่วงก่อนศาสนคริสต์"
        );
        // A listed Latin spelling is what the user asked for.
        let cand = "นัดคุณ Nattapong ไว้บ่ายสอง";
        assert_eq!(k(dict, cand, &["Nattapong"]), (cand.to_string(), 0));
        // …but only the whole term: a listed NAT is not Nattapong.
        assert_eq!(k(dict, cand, &["NAT"]), (dict.to_string(), 1));
        // A name and a loanword in one sentence: only the name goes back.
        let dict = "ณัฐพงศ์บอกว่าพรุ่งนี้ไปออฟฟิศ";
        assert_eq!(
            k(dict, "Nattapong บอกว่าพรุ่งนี้ไป office", &[]).0,
            "ณัฐพงศ์บอกว่าพรุ่งนี้ไป office"
        );
    }

    #[test]
    fn translated_thai_speech_is_put_back() {
        // A short dictation in plain Thai that came out in English.
        for (dict, cand) in [
            ("ตอบอีเมลหัวหน้า", "reply email boss"),
            ("ซื้อตั๋วเพิ่ม", "buy more tickets"),
            ("ห้องประชุมไม่ว่าง", "meeting room not available"),
        ] {
            assert_eq!(k(dict, cand, &[]), (dict.to_string(), 1), "{dict}");
        }
        // Thai-spelled English beside it is still written in English.
        assert_eq!(
            k(
                "เปิดพูลรีเควสแล้วส่งของให้ลูกค้า",
                "เปิด pull request แล้ว send goods to customer",
                &[]
            )
            .0,
            "เปิด pull request แล้วส่งของให้ลูกค้า"
        );
    }

    #[test]
    fn a_listed_term_does_not_carry_a_translation_beside_it() {
        // The listed word is right, the two words after it were translated.
        let vocab = ["build"];
        assert_eq!(
            k("บิวท์ใหม่ขึ้นแล้วนะครับ", "build new up แล้วนะครับ", &vocab).0,
            "บิวท์ใหม่ขึ้นแล้วนะครับ"
        );
        // On its own, or beside Thai-spelled English, the listed word is written.
        for (dict, cand) in [
            ("บิวท์ใหม่ขึ้นแล้วนะครับ", "build ใหม่ขึ้นแล้วนะครับ"),
            ("บิวท์เซิร์ฟเวอร์ใหม่", "build server ใหม่"),
        ] {
            assert_eq!(k(dict, cand, &vocab), (cand.to_string(), 0), "{dict}");
        }
    }

    #[test]
    fn restorations_repairs_and_deletions_are_kept() {
        for (dict, cand) in [
            // Thai-spelled English restored, including a listed brand.
            ("รีสตาร์ทเซิร์ฟเวอร์แล้วเช็คล็อก", "restart server แล้วเช็ค log"),
            ("ส่งเอกสารให้ทีมแอนโทรปิก", "ส่งเอกสารให้ทีม Anthropic"),
            // A loanword whose Thai spelling has a Pali letter (ศ).
            ("ไปออฟฟิศแล้วเช็คล็อก", "ไป office แล้วเช็ค log"),
            ("ซื้อไอศกรีมให้ทีม", "ซื้อ ice cream ให้ทีม"),
            // FLEURS Thai: spelling repairs of a letter or two, homophone
            // re-spellings and a repeated word removed.
            ("ปกครองโดยชาวฝรั่งเจส", "ปกครองโดยชาวฝรั่งเศส"),
            ("ทำงานร่วมกับผู้รุกรัน", "ทำงานร่วมกับผู้รุกราน"),
            ("จนกระทั่งมีการลบลูกภาพ", "จนกระทั่งมีการลบรูปภาพ"),
            ("เพื่อดูชมสาดป่าในทุ่งย่าสวรรค์", "เพื่อดูชมสัตว์ป่าในทุ่งหญ้าสวรรค์"),
            ("สิ่งปลูกสร้างต่างต่าง", "สิ่งปลูกสร้างต่าง"),
            ("มโนภาพของเทพต่างต่าง", "มโนภาพของเทพต่างๆ"),
            ("รู้จักพันไม้ในป่า", "รู้จักพันธุ์ไม้ในป่า"),
            ("ไปเมลเบิลกันครับ", "ไปเมลเบิร์นกันครับ"),
        ] {
            assert_eq!(k(dict, cand, &[]), (cand.to_string(), 0), "{dict}");
        }
        // A listed Thai spelling the model wrote.
        let cand = "ขอบคุณคุณเกริกไกรมาก";
        assert_eq!(
            k("ขอบคุณคุณเกลือไกลมาก", cand, &["เกริกไกร"]),
            (cand.to_string(), 0)
        );
    }

    #[test]
    fn speech_the_model_left_out_is_put_back() {
        // The closing words.
        let dict = "รายงานฉบับนี้ต้องส่งภายในวันศุกร์ ฝากแจ้งทุกคนในทีมด้วยนะครับ";
        let (t, n) = k(dict, "รายงานฉบับนี้ต้องส่งภายในวันศุกร์", &[]);
        assert_eq!((t.as_str(), n), (dict, 1));
        // From one ระบบ to the next: the phrase between them.
        let dict = "เราใช้ระบบสำรองข้อมูลรายวัน ระบบแจ้งเตือนอัตโนมัติ และระบบตรวจสอบสิทธิ์";
        let cand = "เราใช้ระบบแจ้งเตือนอัตโนมัติ และระบบตรวจสอบสิทธิ์";
        assert_eq!(k(dict, cand, &[]).0, dict);
        // The restoration beside it is still kept.
        let dict = "เปิดเซิร์ฟเวอร์สำรองไว้ก่อน แล้วค่อยย้ายฐานข้อมูลของลูกค้าทั้งหมดคืนนี้";
        assert_eq!(
            k(dict, "เปิด server สำรองไว้ก่อน", &[]).0,
            "เปิด server สำรองไว้ก่อน แล้วค่อยย้ายฐานข้อมูลของลูกค้าทั้งหมดคืนนี้"
        );
    }

    #[test]
    fn what_is_said_again_or_short_stays_out() {
        for (dict, cand) in [
            // A sentence the recogniser wrote three times.
            (
                "ขอบคุณที่มาร่วมประชุมวันนี้ครับ ขอบคุณที่มาร่วมประชุมวันนี้ครับ ขอบคุณที่มาร่วมประชุมวันนี้ครับ",
                "ขอบคุณที่มาร่วมประชุมวันนี้ครับ",
            ),
            // A start said again with a word changed.
            (
                "พรุ่งนี้เราจะไปดูหน้างาน พรุ่งนี้เราจะไปดูหน้างานที่ระยองกันนะ",
                "พรุ่งนี้เราจะไปดูหน้างานที่ระยองกันนะ",
            ),
            // Fewer than ten letters: a stutter, a garbled word.
            ("เดี๋ยวผมส่งให้ ส่งให้พรุ่งนี้เช้าครับ", "เดี๋ยวผมส่งให้พรุ่งนี้เช้าครับ"),
            ("ประชุมเลื่อนไปคั่วหล่มวันจันทร์", "ประชุมเลื่อนไปวันจันทร์"),
            // Number words written as digits are not left out.
            ("ยอดขายเดือนนี้หนึ่งล้านสองแสนห้าหมื่นบาท", "ยอดขายเดือนนี้ 1250000 บาท"),
        ] {
            assert_eq!(k(dict, cand, &[]), (cand.to_string(), 0), "{dict}");
        }
    }
}
