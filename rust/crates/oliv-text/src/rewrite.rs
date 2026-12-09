//! Smart mode with the model trained for it: the transcript is rewritten into
//! the text the speaker meant, before the standard cleanup.
//!
//! The model proposes; this module decides. The answer is laid over the
//! transcript word by word and every difference must be one of four kinds,
//! each with its reason in the words themselves:
//!
//! - words left out: a hesitation sound, a phrase started over, or words taken
//!   back by a phrase that says so (`เอ้ย`, `ไม่ใช่`, `ขอโทษ`), with something
//!   said in their place;
//! - a term written the way the vocabulary writes it, where the words it
//!   replaces sound like it;
//! - a word said twice written with `ๆ`;
//! - items the speaker counted out (`ข้อหนึ่ง … ข้อสอง …`) set on numbered
//!   lines, the counting words gone.
//!
//! Anything else the answer did stays as the transcript has it. The result is
//! built from the transcript and the vocabulary, never from the answer, so a
//! word nobody said cannot appear.

use crate::flow::{Smart, letters};
use crate::llm::{Llm, LlmError};
use crate::pyu::is_thai;
use crate::sound::{Heard, apart, sound_apart, vowel_apart};
use crate::tokenize::word_tokenize;

const INSTRUCTION: &str = "เขียนข้อความถอดเสียงนี้ใหม่ให้เป็นข้อความที่ผู้พูดตั้งใจจะพิมพ์";

/// Hesitation sounds, as [`letters`] writes them, longest first.
const SOUNDS: [&str; 12] = [
    "เอ่อม",
    "เอิ่ม",
    "เอ่อ",
    "เอ้อ",
    "เออ",
    "อ่า",
    "อ่ะ",
    "อืม",
    "อือ",
    "uhm",
    "um",
    "uh",
];
/// Phrases that say nothing wherever they stand, longest first.
const PHRASES: [&str; 4] = ["แบบประมาณว่า", "คือแบบว่า", "ประมาณว่า", "แบบว่า"];
/// Words that are filler beside a hesitation sound, or beside other words
/// that went.
const BESIDE_SOUNDS: [&str; 4] = ["คือแบบ", "แบบ", "คือ", "ก็"];
/// What says nothing where the transcript opens, besides [`PHRASES`].
const OPENERS: [&str; 1] = ["คือแบบ"];
/// Words that only lead to the next counted item: they go with its counting
/// words (`และเรื่องสุดท้าย`).
const BEFORE_COUNTED: [&str; 5] = ["แล้วก็", "และ", "แล้ว", "ส่วน", "กับ"];
/// Phrases that take back what was just said, longest first.
const TAKE_BACK: [&str; 24] = [
    "จริงจริงแล้ว",
    "จริงๆแล้ว",
    "เปลี่ยนเป็น",
    "scratchthat",
    "ไม่เอาดีกว่า",
    "ขอโทษครับ",
    "ขอโทษที",
    "เดี๋ยวนะ",
    "หมายถึง",
    "เอาใหม่",
    "ไม่ใช่สิ",
    "ไม่ใช่",
    "พูดผิด",
    "ขอโทษ",
    "ไม่เอา",
    "ขอแก้",
    "nowait",
    "ไม่สิ",
    "เอ้ย",
    "เอ๊ย",
    "เฮ้ย",
    "เอ๊ะ",
    "imean",
    "sorry",
];
/// What a counted item is called: `ข้อ`หนึ่ง, `อย่างที่`สอง.
const COUNTED: [&str; 18] = [
    "ขั้นตอนที่",
    "ประเด็นที่",
    "ประการที่",
    "อันดับที่",
    "เรื่องที่",
    "อย่างที่",
    "ขั้นตอน",
    "ประเด็น",
    "ประการ",
    "ข้อที่",
    "ขั้นที่",
    "ทางที่",
    "อันที่",
    "เรื่อง",
    "อย่าง",
    "ขั้น",
    "ข้อ",
    "ทาง",
];
const NUMBERS: [&str; 10] = [
    "หนึ่ง",
    "สอง",
    "สาม",
    "สี่",
    "ห้า",
    "หก",
    "เจ็ด",
    "แปด",
    "เก้า",
    "สิบ",
];
/// What a number is said with besides [`NUMBERS`].
const NUMBER_PARTS: [&str; 9] = ["ร้อย", "พัน", "หมื่น", "แสน", "ล้าน", "เอ็ด", "ยี่", "จุด", "ศูนย์"];
/// Words that open a later item without a number.
const NEXT: [&str; 3] = ["ต่อมา", "จากนั้น", "ถัดมา"];
const LAST: &str = "สุดท้าย";

/// The longest transcript the rewrite takes on, in letters.
const LONGEST: usize = 1200;
/// The most letters one correction may take back, and the most of the whole
/// transcript that may go.
const TAKEN_BACK_MOST: usize = 70;
const GONE_MOST: f64 = 0.6;
/// How far apart the sound of a term and of the words it replaces may be.
/// The model's answer is checked with vowels heard too ([`vowel_apart`]):
/// ordinary words with a term's consonants are not the term (ทุกคืน and
/// `token`). The terms shown to the model are picked by consonants alone
/// ([`near`]), as in the lists it was trained with.
const SOUND_MOST: f64 = 0.3;
/// The most transcript words one term may replace.
const TERM_WORDS_MOST: usize = 6;
/// The longest run of words left out that is judged part by part.
const PARTS_MOST: usize = 48;

/// What the trained model is asked: the instruction, the vocabulary line when
/// there is one, and the transcript. The model was trained on exactly this.
pub fn content(transcript: &str, vocabulary: &[String]) -> String {
    let mut content = String::from(INSTRUCTION);
    if !vocabulary.is_empty() {
        content.push_str("\nศัพท์: ");
        content.push_str(&vocabulary.join(", "));
    }
    content.push_str("\nถอดเสียง: ");
    content.push_str(transcript);
    content
}

fn chars(text: &str) -> usize {
    text.chars().count()
}

/// `text` without the hesitation sounds at its start.
fn after_sounds(text: &str) -> &str {
    let mut text = text;
    while let Some(rest) = SOUNDS.iter().find_map(|s| text.strip_prefix(s)) {
        text = rest;
    }
    text
}

fn without_sounds(text: &str) -> &str {
    let mut text = after_sounds(text);
    while let Some(rest) = SOUNDS.iter().find_map(|s| text.strip_suffix(s)) {
        text = rest;
    }
    text
}

/// Hesitation sounds, filler phrases and the filler words beside them, and
/// nothing else; `any`: the words beside need no sound or phrase with them.
fn only_sounds(text: &str, any: bool) -> bool {
    if text.is_empty() {
        return any;
    }
    let rest = |list: &[&str], any: bool| {
        list.iter()
            .filter_map(|f| text.strip_prefix(f))
            .any(|rest| only_sounds(rest, any))
    };
    rest(&SOUNDS, true) || rest(&PHRASES, true) || rest(&BESIDE_SOUNDS, any)
}

/// [`OPENERS`], filler phrases and hesitation sounds, and nothing else.
fn only_openers(text: &str) -> bool {
    let mut rest = text;
    while let Some(after) = PHRASES
        .iter()
        .chain(OPENERS.iter())
        .chain(SOUNDS.iter())
        .find_map(|o| rest.strip_prefix(o))
    {
        rest = after;
    }
    rest.is_empty() && !text.is_empty()
}

fn starts_over(said: &str) -> bool {
    chars(said) >= 2 && said != "ที่" && !said.chars().all(|c| c.is_numeric() || c == 'ๆ' || c == '.')
}

/// `gone` is one or more starts of what follows it: `ผม ผมอยากจะ` before
/// `ผมอยากจะถาม`.
fn started_over(gone: &str, after: &str) -> bool {
    let gone = after_sounds(gone);
    gone.is_empty()
        || gone
            .char_indices()
            .skip(1)
            .map(|(at, _)| at)
            .chain([gone.len()])
            .any(|at| {
                let (start, rest) = gone.split_at(at);
                starts_over(start)
                    && format!("{}{after}", after_sounds(rest)).starts_with(start)
                    && started_over(rest, after)
            })
}

/// A number or a part of one: digits, or number words and nothing else
/// (`สิบสอง`, `ร้อย`; not `พันธุ์`).
fn is_number(word: &str) -> bool {
    if word.is_empty() {
        return false;
    }
    if word.chars().all(|c| c.is_numeric() || c == '.') {
        return true;
    }
    let mut rest = word;
    while let Some(after) = NUMBERS
        .iter()
        .chain(NUMBER_PARTS.iter())
        .find_map(|n| rest.strip_prefix(n))
    {
        rest = after;
    }
    rest.is_empty()
}

/// Why the stretch `gone` may be left out, given the words that follow it:
/// from which of its words on. `None`: the words stay. `opens`: the stretch
/// is the first thing said. `beside`: the words right after it went too.
fn reason(
    gone: &[String],
    after: &[String],
    opens: bool,
    beside: bool,
) -> Option<(usize, &'static str)> {
    let (all, following) = (gone.concat(), after.concat());
    if only_sounds(&all, beside) || (opens && only_openers(&all)) {
        return Some((0, "filler"));
    }
    let said = without_sounds(&all);
    if !said.is_empty() && started_over(said, &following) {
        // One Thai word said twice may be the word doubled (`เร็ว เร็ว`): the
        // answer writes that with ๆ, so a word simply gone was a start.
        return Some((0, "saidTwice"));
    }
    let at = TAKE_BACK
        .iter()
        .flat_map(|cue| all.match_indices(cue))
        .map(|(at, _)| at)
        .filter(|at| !without_sounds(&all[..*at]).is_empty())
        .min()?;
    let replacement = after.first()?;
    // The words wholly before the phrase that takes them back.
    let before = gone
        .iter()
        .scan(0, |end, word| {
            *end += word.len();
            Some(*end)
        })
        .take_while(|end| *end <= at)
        .count();
    // What is said in their place tells where they begin: at the word it
    // begins with, said before; a number put right goes whole (`สี่สิบคน เอ้ย
    // สี่ร้อยคน` is not `สี่สี่ร้อยคน`).
    let number = is_number(replacement);
    let from = (0..before)
        .rev()
        .find(|k| gone[*k] == *replacement || (number && is_number(&gone[*k])))
        .map(|k| {
            let first = (0..=k).rev().take_while(|k| is_number(&gone[*k])).last();
            first.filter(|_| number).unwrap_or(k)
        })
        .unwrap_or(0);
    let taken_back: usize = gone[from..].iter().map(|w| chars(w)).sum();
    (taken_back <= TAKEN_BACK_MOST).then_some((from, "tookBack"))
}

/// Which of the words `gone`, left out by the answer, may be: the longest
/// ending of them that has a reason goes, and what stands before it is asked
/// again, so a hesitation goes even when the word before it has to stay.
fn left_out(gone: &[String], after: &[String], opens: bool) -> Vec<bool> {
    let mut goes = vec![false; gone.len()];
    if gone.len() > PARTS_MOST {
        if let Some((from, _)) = reason(gone, after, opens, false) {
            goes[from..].fill(true);
        }
        return goes;
    }
    let mut after = after.to_vec();
    let mut end = gone.len();
    // The words right after `end` went: a `คือ` before them is filler too.
    let mut beside = false;
    while end > 0 {
        let from = (0..end).find_map(|start| {
            reason(&gone[start..end], &after, opens && start == 0, beside)
                .map(|(from, _)| start + from)
        });
        match from {
            Some(from) => {
                goes[from..end].fill(true);
                (end, beside) = (from, true);
            }
            None => {
                end -= 1;
                after.insert(0, gone[end].clone());
                beside = false;
            }
        }
    }
    goes
}

/// Whether `phrase` (letters) counts out item `number` of `of`.
fn counts(phrase: &str, number: usize, of: usize) -> bool {
    let after_name = |rest: &str| {
        let numbered = number >= 1
            && number <= NUMBERS.len()
            && (rest == NUMBERS[number - 1] || rest == number.to_string());
        numbered || (number == 1 && rest == "แรก") || (number == of && rest == LAST)
    };
    if COUNTED
        .iter()
        .filter_map(|name| phrase.strip_prefix(name))
        .any(after_name)
    {
        return true;
    }
    let bare = number >= 1
        && number <= NUMBERS.len()
        && (phrase == NUMBERS[number - 1] || phrase == number.to_string());
    bare || (number > 1 && NEXT.contains(&phrase)) || (number == of && number > 1 && phrase == LAST)
}

/// Whether the words `said` may be the term: they sound like it, vowels too.
fn sounds_like(said: &str, term: &str) -> bool {
    vowel_apart(said, term) <= SOUND_MOST
}

/// One step of laying the answer over the transcript.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Step {
    Keep,
    Gone,
    /// The word is the one before it again, and the answer wrote `ๆ`.
    Twice,
    /// This many words stand for the vocabulary term of this index.
    Term(usize, usize),
    /// The same, and with them the first letters (this many) of the next
    /// word, whose other letters the answer goes on with: the recogniser ran
    /// the term into that word (`รีแอคครับ` read as `รี แอ คค รับ`).
    TermCut(usize, usize, usize),
    /// A letter of the answer the transcript does not have.
    Extra,
}

const NEVER: u32 = u32::MAX / 2;
const GONE_FIRST: u32 = 3;
const GONE_MORE: u32 = 1;
const TWICE: u32 = 1;
const TERM: u32 = 3;
const EXTRA: u32 = 4;

/// The cheapest way to read `answer` as the transcript's `words` with words
/// left out, terms written in, `ๆ` for a word said again, and letters of its
/// own. Of equally cheap readings the one that leaves out the earlier words.
/// Each step comes with the place in the answer it was taken at.
fn lay(words: &[Vec<char>], answer: &[char], terms: &[Vec<char>]) -> Vec<(Step, usize)> {
    let (n, m) = (words.len(), answer.len());
    let at = |i: usize, j: usize, after_gone: usize| (i * (m + 1) + j) * 2 + after_gone;
    let mut best = vec![NEVER; (n + 1) * (m + 1) * 2];
    // Which terms the answer holds at each place.
    let mut terms_at: Vec<Vec<usize>> = vec![Vec::new(); m + 1];
    for (t, term) in terms.iter().enumerate() {
        if term.is_empty() {
            continue;
        }
        for (j, here) in terms_at.iter_mut().enumerate() {
            if answer[j..].starts_with(term) {
                here.push(t);
            }
        }
    }
    let options = |best: &[u32], i: usize, j: usize, after_gone: usize| -> Vec<(u32, Step)> {
        let mut options = Vec::with_capacity(4);
        if i < n {
            let gone = if after_gone == 1 {
                GONE_MORE
            } else {
                GONE_FIRST
            };
            options.push((best[at(i + 1, j, 1)].saturating_add(gone), Step::Gone));
            for &t in &terms_at[j] {
                let term = &terms[t];
                let after_term = j + term.len();
                let mut letters = 0;
                for k in 1..=TERM_WORDS_MOST.min(n - i) {
                    letters += words[i + k - 1].len();
                    if letters > 3 * term.len() + 6 {
                        break;
                    }
                    // Written already, if in another case or spacing: the
                    // vocabulary's spelling costs nothing.
                    let same =
                        letters == term.len() && words[i..i + k].iter().flatten().eq(term.iter());
                    let cost = if same { 0 } else { TERM + k as u32 };
                    options.push((
                        best[at(i + k, after_term, 0)].saturating_add(cost),
                        Step::Term(t, k),
                    ));
                    let Some(next) = words.get(i + k) else {
                        continue;
                    };
                    for cut in 1..next.len() {
                        let rest = &next[cut..];
                        if answer[after_term..].starts_with(rest) {
                            let cost = best[at(i + k + 1, after_term + rest.len(), 0)]
                                .saturating_add(TERM + k as u32 + 1);
                            options.push((cost, Step::TermCut(t, k, cut)));
                        }
                    }
                }
            }
            if answer[j..].starts_with(&words[i]) {
                options.push((best[at(i + 1, j + words[i].len(), 0)], Step::Keep));
            }
            if j < m && answer[j] == 'ๆ' && i > 0 && words[i] == words[i - 1] {
                options.push((best[at(i + 1, j + 1, 0)].saturating_add(TWICE), Step::Twice));
            }
        }
        if j < m {
            options.push((
                best[at(i, j + 1, after_gone)].saturating_add(EXTRA),
                Step::Extra,
            ));
        }
        options
    };
    best[at(n, m, 0)] = 0;
    best[at(n, m, 1)] = 0;
    for i in (0..=n).rev() {
        for j in (0..=m).rev() {
            if i == n && j == m {
                continue;
            }
            for after_gone in 0..2 {
                let cheapest = options(&best, i, j, after_gone)
                    .iter()
                    .map(|(cost, _)| *cost)
                    .min()
                    .unwrap_or(NEVER);
                best[at(i, j, after_gone)] = cheapest;
            }
        }
    }
    let (mut i, mut j, mut after_gone) = (0, 0, 0);
    let mut steps = Vec::new();
    while i < n || j < m {
        let want = best[at(i, j, after_gone)];
        let Some((_, step)) = options(&best, i, j, after_gone)
            .into_iter()
            .find(|(cost, _)| *cost == want)
        else {
            break;
        };
        steps.push((step, j));
        match step {
            Step::Keep => (i, j, after_gone) = (i + 1, j + words[i].len(), 0),
            Step::Gone => (i, after_gone) = (i + 1, 1),
            Step::Twice => (i, j, after_gone) = (i + 1, j + 1, 0),
            Step::Term(t, k) => (i, j, after_gone) = (i + k, j + terms[t].len(), 0),
            Step::TermCut(t, k, cut) => {
                j += terms[t].len() + words[i + k].len() - cut;
                (i, after_gone) = (i + k + 1, 0);
            }
            Step::Extra => j += 1,
        }
    }
    steps
}

/// Where a line of the answer begins in its letters, and the number the line
/// was given (`2. ` -> 2), if any.
type Line = (usize, Option<usize>);

/// The answer as letters, each line after the first, and the first line's
/// number.
fn read(answer: &str) -> (Vec<char>, Vec<Line>, Option<usize>) {
    let mut all = Vec::new();
    let mut lines = Vec::new();
    let mut first = None;
    for (n, line) in answer.lines().filter(|l| !l.trim().is_empty()).enumerate() {
        let line = line.trim();
        let digits = line.chars().take_while(char::is_ascii_digit).count();
        let rest = &line[digits..];
        let number = (digits > 0 && digits <= 2 && rest.starts_with(". "))
            .then(|| line[..digits].parse::<usize>().ok())
            .flatten();
        let body = if number.is_some() { &rest[2..] } else { line };
        if n == 0 {
            first = number;
        } else {
            lines.push((all.len(), number));
        }
        all.extend(letters(body).chars());
    }
    (all, lines, first)
}

/// The transcript with what the answer did to it, where it had a reason.
/// `vocabulary`: the terms the model was shown.
pub fn settle(transcript: &str, answer: &str, vocabulary: &[String]) -> Smart {
    let kept = |flag| Smart {
        text: transcript.to_string(),
        flag,
    };
    let proposed = answer_of(answer);
    let (answer, lines, first) = read(proposed);
    if answer.is_empty() {
        return kept("empty->standard");
    }
    let pieces = word_tokenize(transcript, true);
    let said: Vec<String> = pieces
        .iter()
        .filter(|p| !p.trim().is_empty())
        .map(|p| letters(p))
        .collect();
    let words: Vec<Vec<char>> = said.iter().map(|w| w.chars().collect()).collect();
    let total: usize = words.iter().map(Vec::len).sum();
    let terms: Vec<Vec<char>> = vocabulary
        .iter()
        .map(|t| letters(t).chars().collect())
        .collect();
    let steps = lay(&words, &answer, &terms);

    // What each word of the transcript becomes.
    #[derive(Clone, Debug, PartialEq)]
    enum Fate {
        Stays,
        Goes,
        Twice,
        /// The first of the words a term stands for, and the term.
        Term(usize),
        /// A later word of those.
        InTerm,
        /// The word's first letters (this many) end the term before it; its
        /// other letters stay.
        Tail(usize),
    }
    let n = words.len();
    // The words as the transcript wrote them, case kept.
    let written: Vec<&String> = pieces.iter().filter(|p| !p.trim().is_empty()).collect();
    let mut fate = vec![Fate::Stays; n];
    // The place in the answer each word was met at.
    let mut met = vec![0; n + 1];
    let (mut i, mut extras) = (0, 0);
    for (step, j) in &steps {
        match step {
            Step::Keep => (met[i], i) = (*j, i + 1),
            Step::Gone => (met[i], fate[i], i) = (*j, Fate::Goes, i + 1),
            Step::Twice => (met[i], fate[i], i) = (*j, Fate::Twice, i + 1),
            Step::Term(t, k) | Step::TermCut(t, k, _) => {
                met[i..i + k].fill(*j);
                fate[i] = Fate::Term(*t);
                fate[i + 1..i + k].fill(Fate::InTerm);
                i += k;
                if let Step::TermCut(_, _, cut) = step {
                    (met[i], fate[i], i) = (*j, Fate::Tail(*cut), i + 1);
                }
            }
            Step::Extra => extras += 1,
        }
    }
    met[n] = answer.len();
    if i != n {
        return kept("rewrote->standard");
    }
    let mut refused = usize::from(extras > 0);
    let mut changed = 0;

    // Terms: the words must sound like the term.
    let mut k = 0;
    while k < n {
        let Fate::Term(t) = fate[k] else {
            k += 1;
            continue;
        };
        let term = &vocabulary[t];
        let end = (k + 1..n).find(|&e| fate[e] != Fate::InTerm).unwrap_or(n);
        if let Some(Fate::Tail(cut)) = fate.get(end).cloned() {
            let mut original = original_words(&pieces, k, end);
            original.extend(written[end].chars().take(cut));
            if sounds_like(&original, term) {
                changed += 1;
            } else {
                fate[k..=end].fill(Fate::Stays);
                refused += 1;
            }
            k = end + 1;
            continue;
        }
        // Of these words, the ones that sound most like the term: the answer
        // may have taken a word too many with it (`คิวมา` for `queue`). The
        // others it left out.
        // Closest first; of equally close ones the longer, then the earlier.
        let mut fits: Vec<(f64, f64, usize, usize)> = Vec::new();
        for from in k..end {
            for to in from + 1..=end {
                let original = original_words(&pieces, from, to);
                let far = vowel_apart(&original, term);
                if far <= SOUND_MOST {
                    fits.push((far, apart(&original, term, true), from, to));
                }
            }
        }
        fits.sort_by(|a, b| {
            (a.0, a.1)
                .partial_cmp(&(b.0, b.1))
                .unwrap_or(std::cmp::Ordering::Equal)
                .then((b.3 - b.2).cmp(&(a.3 - a.2)))
        });
        // Two stretches of one length that fit alike: there is no telling.
        let unsure = fits.len() >= 2
            && (fits[0].0, fits[0].1, fits[0].3 - fits[0].2)
                == (fits[1].0, fits[1].1, fits[1].3 - fits[1].2);
        fate[k..end].fill(Fate::Stays);
        match fits.first().filter(|_| !unsure) {
            Some(&(_, _, from, to)) => {
                let original = original_words(&pieces, from, to);
                // Written already in another case or spacing: the vocabulary's
                // spelling only where the answer wrote it so.
                let respelt = letters(&original) == letters(term);
                if original == *term || (respelt && !proposed.contains(term.as_str())) {
                    // Nothing to do.
                } else {
                    fate[k..end].fill(Fate::Goes);
                    fate[from] = Fate::Term(t);
                    fate[from + 1..to].fill(Fate::InTerm);
                    changed += 1;
                }
            }
            None => refused += 1,
        }
        k = end;
    }

    // Lines: each begins where words that count the item out were left out.
    // `breaks[w]`: a line with this number begins before word `w`.
    let mut breaks: Vec<Option<usize>> = vec![None; n + 1];
    // The counting words of each line.
    let mut counted: Vec<(usize, usize)> = Vec::new();
    let items: Vec<(usize, Option<usize>)> = first
        .map(|number| (0, Some(number)))
        .into_iter()
        .chain(lines.iter().copied())
        .collect();
    let mut list = items.len() >= 2;
    for (k, (place, number)) in items.iter().enumerate() {
        if !list {
            break;
        }
        list = *number == Some(k + 1);
        // The item's first word, and the words gone just before it.
        let word = (0..n).find(|&w| met[w] >= *place && fate[w] != Fate::Goes);
        let found = word.filter(|_| list).and_then(|word| {
            let start = (0..word)
                .rev()
                .take_while(|&w| fate[w] == Fate::Goes)
                .last()
                .unwrap_or(word);
            // The first of the gone words that count this item out, as many
            // as do (`ข้อ สอง`, not `สอง`), hesitation sounds beside them
            // aside. What is gone after them is the item's own start, taken
            // back (`ข้อสอง ปิดมือถือ เอ้ย ปิดเสียงมือถือ`).
            let (from, to) = (start..word).find_map(|from| {
                (from + 1..=word)
                    .rev()
                    .find(|&to| {
                        let phrase = said[from..to].concat();
                        counts(without_sounds(&phrase), k + 1, items.len())
                    })
                    .map(|to| (from, to))
            })?;
            // A word that only leads to them goes with them.
            let led = (start..from)
                .find(|&lead| BEFORE_COUNTED.contains(&without_sounds(&said[lead..from].concat())));
            Some((led.unwrap_or(from), to))
        });
        match found {
            Some((from, to)) => {
                counted.push((from, to));
                breaks[to] = Some(k + 1);
            }
            None => list = false,
        }
    }
    if !list {
        if !lines.is_empty() {
            refused += 1;
        }
        counted.clear();
        breaks.fill(None);
    }
    let is_counted = |w: usize| counted.iter().any(|(a, b)| (*a..*b).contains(&w));

    // Words left out: each needs a reason.
    let mut letters_gone = 0;
    let mut i = 0;
    while i < n {
        if fate[i] != Fate::Goes || is_counted(i) {
            i += 1;
            continue;
        }
        let end = (i..n)
            .find(|&k| fate[k] != Fate::Goes || is_counted(k))
            .unwrap_or(n);
        let next = (end..n)
            .find(|&k| fate[k] == Fate::Goes && !is_counted(k))
            .unwrap_or(n);
        // What follows, as it will be read: counting words that go are not it.
        let after: Vec<String> = (end..next)
            .filter(|&k| !is_counted(k))
            .map(|k| said[k].clone())
            .collect();
        let goes = left_out(&said[i..end], &after, i == 0);
        for (k, goes) in goes.iter().enumerate() {
            if *goes {
                letters_gone += words[i + k].len();
            } else {
                fate[i + k] = Fate::Stays;
            }
        }
        refused += usize::from(goes.contains(&false));
        changed += usize::from(goes.contains(&true));
        i = end;
    }
    letters_gone += counted
        .iter()
        .map(|(a, b)| words[*a..*b].iter().map(Vec::len).sum::<usize>())
        .sum::<usize>();
    changed += fate.iter().filter(|f| **f == Fate::Twice).count() + counted.len();
    if changed == 0 {
        return kept(if refused == 0 {
            "same"
        } else {
            "noReason->standard"
        });
    }
    if letters_gone as f64 > GONE_MOST * total as f64 {
        return kept("tooMuch->standard");
    }

    // The text: the transcript's own pieces, the vocabulary's terms, the line numbers.
    let mut text = String::new();
    // `space`: one stood before this word. Where words went, what counts is
    // the space before the first of them (`junction`): `จะขอ ขอเลื่อน` is
    // `จะขอเลื่อน`, `ครับ เอ่อ ส่วน` is `ครับ ส่วน`.
    let (mut space, mut after_gone, mut junction, mut word) = (false, false, false, 0);
    let latin = |c: char| c.is_ascii_alphanumeric();
    for piece in &pieces {
        if piece.trim().is_empty() {
            space = true;
            continue;
        }
        if let Some(number) = breaks[word] {
            while text.ends_with(' ') {
                text.pop();
            }
            if !text.is_empty() {
                text.push('\n');
            }
            text.push_str(&format!("{number}. "));
            (space, after_gone) = (false, false);
        }
        let tail: String;
        let (written, is_term): (&str, bool) = match &fate[word] {
            Fate::Goes => {
                if !after_gone {
                    junction = space;
                }
                (space, after_gone, word) = (false, true, word + 1);
                continue;
            }
            Fate::InTerm => {
                (space, word) = (false, word + 1);
                continue;
            }
            Fate::Twice => {
                text.push('ๆ');
                (space, after_gone, word) = (false, false, word + 1);
                continue;
            }
            Fate::Tail(cut) => {
                tail = piece.chars().skip(*cut).collect();
                space = false;
                (&tail, false)
            }
            Fate::Term(t) => (&vocabulary[*t], true),
            Fate::Stays => (piece, false),
        };
        // A term in Latin letters stands apart from Thai beside it.
        let apart = is_term
            && text.chars().last().is_some_and(|c| !c.is_whitespace())
            && written.chars().next().is_some_and(latin);
        let after_term = text.chars().last().is_some_and(latin)
            && written.chars().next().is_some_and(is_thai)
            && term_ended(&text, vocabulary);
        let lead = if after_gone { junction } else { space };
        if !text.is_empty() && !text.ends_with(['\n', ' ']) && (lead || apart || after_term) {
            text.push(' ');
        }
        text.push_str(written);
        (space, after_gone, word) = (false, false, word + 1);
    }
    Smart {
        text,
        flag: if refused == 0 { "ok" } else { "partly" },
    }
}

/// Whether `text` ends in one of the vocabulary's terms (so a space follows it).
fn term_ended(text: &str, vocabulary: &[String]) -> bool {
    vocabulary.iter().any(|t| text.ends_with(t.as_str()))
}

/// The transcript's words `from..to` as written, with the spaces between them.
fn original_words(pieces: &[String], from: usize, to: usize) -> String {
    let mut out = String::new();
    let mut word = 0;
    for piece in pieces {
        let blank = piece.trim().is_empty();
        if (from..to).contains(&word) && !(blank && out.is_empty()) {
            out.push_str(piece);
        }
        if !blank {
            word += 1;
        }
    }
    out.trim().to_string()
}

/// The most terms the model is shown.
const SHORTLIST_MOST: usize = 40;

/// How close a vocabulary term comes to some words of the transcript.
#[derive(Clone, Copy, Debug)]
pub struct Near {
    /// The term's place in the vocabulary.
    pub term: usize,
    /// The transcript writes the term already, in another case or spacing.
    pub written: bool,
    /// The closest stretch of ordinary Thai words (0 the same sound, 1 nothing
    /// alike; `f64::MAX` none).
    pub ordinary: f64,
    /// The closest stretch holding a word Thai does not have: the recogniser
    /// wrote a sound there, not a word.
    pub unknown: f64,
}

/// [`Near`] for every term of `vocabulary`.
pub fn near(transcript: &str, vocabulary: &[String]) -> Vec<Near> {
    let words: Vec<String> = word_tokenize(transcript, false);
    let ordinary: Vec<bool> = words
        .iter()
        .map(|w| w.chars().all(is_thai) && crate::data::is_thai_word(w))
        .collect();
    // Every run of words a term may stand for, with its sound worked out once.
    struct Window {
        said: String,
        letters: String,
        heard: Heard,
        ordinary: bool,
    }
    let mut windows: Vec<Window> = Vec::new();
    for from in 0..words.len() {
        let mut said = String::new();
        for (k, word) in words.iter().enumerate().skip(from).take(TERM_WORDS_MOST) {
            if !said.is_empty() {
                said.push(' ');
            }
            said.push_str(word);
            windows.push(Window {
                letters: letters(&said),
                heard: Heard::new(&said),
                ordinary: ordinary[from..=k].iter().all(|o| *o),
                said: said.clone(),
            });
        }
    }
    let mut all = Vec::with_capacity(vocabulary.len());
    for (t, term) in vocabulary.iter().enumerate() {
        let wanted = letters(term);
        let mut near = Near {
            term: t,
            written: false,
            ordinary: f64::MAX,
            unknown: f64::MAX,
        };
        if wanted.is_empty() {
            all.push(near);
            continue;
        }
        let (heard, longest) = (Heard::new(term), 3 * chars(&wanted) + 6);
        for window in windows.iter().filter(|w| chars(&w.letters) <= longest) {
            if window.letters == wanted {
                // Written already: shown only when the spelling differs.
                near.written |= window.said != *term;
                continue;
            }
            let far = window.heard.apart(&heard, false);
            if window.ordinary {
                near.ordinary = near.ordinary.min(far);
            } else {
                near.unknown = near.unknown.min(far);
            }
        }
        all.push(near);
    }
    all
}

/// The terms of `vocabulary` that some words of the transcript may be: they
/// sound alike, or the transcript writes the term already in another case or
/// spacing. The model is shown these and no others, closest first.
pub fn shortlist(transcript: &str, vocabulary: &[String]) -> Vec<String> {
    let mut found: Vec<(f64, &String)> = Vec::new();
    for near in near(transcript, vocabulary) {
        // Ordinary Thai words are a term only when they sound just like it.
        let ordinary = if near.ordinary > 0.0 { f64::MAX } else { 0.0 };
        let written = if near.written { 0.0 } else { f64::MAX };
        let closest = near.unknown.min(ordinary).min(written);
        if closest <= SOUND_MOST {
            found.push((closest, &vocabulary[near.term]));
        }
    }
    found.sort_by(|a, b| a.0.total_cmp(&b.0));
    found
        .into_iter()
        .take(SHORTLIST_MOST)
        .map(|(_, term)| term.clone())
        .collect()
}

/// How far apart two spellings sound (for measurements).
pub fn sound_distance(said: &str, term: &str) -> f64 {
    sound_apart(said, term)
}

/// Whether the transcript holds anything the rewrite could act on: a
/// hesitation or take-back phrase, a phrase said twice, items counted out, or
/// a word that sounds like one of `vocabulary`'s terms. Otherwise the model is
/// not asked.
pub fn worth_asking(transcript: &str, vocabulary: &[String]) -> bool {
    if !vocabulary.is_empty() {
        return true;
    }
    let all = letters(transcript);
    if SOUNDS
        .iter()
        .chain(TAKE_BACK.iter())
        .chain(PHRASES.iter())
        .any(|c| all.contains(c))
    {
        return true;
    }
    if crate::flow::cue(transcript).is_some() {
        return true;
    }
    // Two items counted out in a row.
    let counted = |n: usize| {
        COUNTED
            .iter()
            .any(|name| all.contains(&format!("{name}{}", NUMBERS[n])))
    };
    let first = COUNTED
        .iter()
        .any(|name| all.contains(&format!("{name}แรก")));
    let bare = all
        .find(NUMBERS[0])
        .is_some_and(|a| all[a..].contains(NUMBERS[1]));
    ((counted(0) || first) && counted(1)) || bare || NEXT.iter().any(|w| all.contains(w))
}

/// The model's own letters only: the turn markers and what follows are not
/// part of the answer.
fn answer_of(generation: &str) -> &str {
    let mut text = generation;
    for stop in ["<turn|>", "<end_of_turn>", "<eos>", "<|turn>", "<pad>"] {
        if let Some(at) = text.find(stop) {
            text = &text[..at];
        }
    }
    text.trim()
}

/// Smart mode on a transcript, by the trained model. `None`: there is no
/// trained model here (the caller falls back to the older Smart mode).
pub fn apply(transcript: &str, vocabulary: &[String], llm: &dyn Llm) -> Option<Smart> {
    let kept = |flag| {
        Some(Smart {
            text: transcript.to_string(),
            flag,
        })
    };
    if !llm.has_rewrite() {
        return None;
    }
    if transcript.contains('\n') {
        return kept("lines");
    }
    let total = chars(&letters(transcript));
    if total > LONGEST {
        return kept("long");
    }
    if !worth_asking(transcript, vocabulary) {
        return kept("none");
    }
    let max_tokens = ((transcript.chars().count() * 2) / 3 + 64).clamp(200, 1024) as u32;
    let generation: Result<_, LlmError> = llm.rewrite(&content(transcript, vocabulary), max_tokens);
    match generation {
        Ok(g) if !g.finished => kept("unfinished->standard"),
        Ok(g) => Some(settle(transcript, &g.text, vocabulary)),
        Err(_) => kept("error->standard"),
    }
}

/// `20 เปอร์เซ็นต์` as `20%`, and a single digit said in words (`แปดเปอร์เซ็นต์`)
/// as `8%`: how a percentage is typed.
pub fn percent(text: &str) -> String {
    const WORD: &str = "เปอร์เซ็นต์";
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find(WORD) {
        let before = &rest[..at];
        let trimmed = before.trim_end_matches(' ');
        let digits = trimmed
            .chars()
            .rev()
            .take_while(|c| c.is_ascii_digit() || *c == '.' || *c == ',')
            .count();
        let word = NUMBERS[..9]
            .iter()
            .chain(["ศูนย์"].iter())
            .position(|n| trimmed.ends_with(n));
        let after = &rest[at + WORD.len()..];
        if digits > 0 && trimmed.chars().last().is_some_and(|c| c.is_ascii_digit()) {
            out.push_str(trimmed);
            out.push('%');
        } else if let Some(n) = word.filter(|_| before.len() == trimmed.len()) {
            let name = if n == 9 {
                "ศูนย์"
            } else {
                NUMBERS[n]
            };
            let head = &trimmed[..trimmed.len() - name.len()];
            // `สิบแปดเปอร์เซ็นต์` is eighteen: only a digit that stands alone.
            let alone = !NUMBERS.iter().any(|m| head.ends_with(m))
                && !["สิบ", "ร้อย", "พัน", "หมื่น", "แสน", "ล้าน", "จุด", "เอ็ด", "ยี่"]
                    .iter()
                    .any(|m| head.ends_with(m));
            if alone {
                out.push_str(head);
                if head.chars().last().is_some_and(|c| !c.is_whitespace()) {
                    out.push(' ');
                }
                out.push_str(&(if n == 9 { 0 } else { n + 1 }).to_string());
                out.push('%');
            } else {
                out.push_str(before);
                out.push_str(WORD);
                rest = after;
                continue;
            }
        } else {
            out.push_str(before);
            out.push_str(WORD);
            rest = after;
            continue;
        }
        if after.chars().next().is_some_and(|c| !c.is_whitespace()) {
            out.push(' ');
        }
        rest = after;
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vocabulary(terms: &[&str]) -> Vec<String> {
        terms.iter().map(|t| t.to_string()).collect()
    }

    fn settled(transcript: &str, answer: &str, terms: &[&str]) -> (String, &'static str) {
        let smart = settle(transcript, answer, &vocabulary(terms));
        (smart.text, smart.flag)
    }

    #[test]
    fn a_hesitation_and_a_start_go() {
        assert_eq!(
            settled(
                "เอ่อคือผมอยากจะขอ ขอเลื่อนประชุมออกไปก่อนได้ไหมครับ",
                "ผมอยากจะขอเลื่อนประชุมออกไปก่อนได้ไหมครับ",
                &[]
            ),
            ("ผมอยากจะขอเลื่อนประชุมออกไปก่อนได้ไหมครับ".to_string(), "ok")
        );
    }

    #[test]
    fn words_taken_back_go_with_the_phrase_that_took_them_back() {
        for (said, answer, meant) in [
            (
                "ประชุมเลื่อนไปเป็นวันอังคาร เอ้ย วันพุธตอนสิบโมงนะครับ",
                "ประชุมเลื่อนไปเป็นวันพุธตอนสิบโมงนะครับ",
                "ประชุมเลื่อนไปเป็นวันพุธตอนสิบโมงนะครับ",
            ),
            (
                "ฝากบอกน้องให้ส่งไฟล์ให้พี่ต้น เอ่อ ขอโทษส่งให้คุณแก้วแทนนะ",
                "ฝากบอกน้องให้ส่งไฟล์ให้คุณแก้วแทนนะ",
                "ฝากบอกน้องให้ส่งไฟล์ให้คุณแก้วแทนนะ",
            ),
            (
                "กำหนดส่งคือสิ้นเดือนนี้ เออ หมายถึงสิ้นเดือนหน้านะครับ",
                "กำหนดส่งคือสิ้นเดือนหน้านะครับ",
                "กำหนดส่งคือสิ้นเดือนหน้านะครับ",
            ),
        ] {
            assert_eq!(
                settled(said, answer, &[]),
                (meant.to_string(), "ok"),
                "{said}"
            );
        }
    }

    #[test]
    fn words_left_out_for_no_reason_stay() {
        // The answer dropped real words: they are put back.
        let (text, flag) = settled(
            "ลองดูไฟล์นี้กับไฟล์เมื่อวานก่อนนะครับ จะได้ไม่พลาด",
            "ลองดูไฟล์เมื่อวานก่อนนะครับ จะได้ไม่พลาด",
            &[],
        );
        assert_eq!(text, "ลองดูไฟล์นี้กับไฟล์เมื่อวานก่อนนะครับ จะได้ไม่พลาด");
        assert_eq!(flag, "noReason->standard");
    }

    #[test]
    fn a_word_nobody_said_never_appears() {
        let (text, _) = settled(
            "รายได้เดือนนี้สูงกว่าเป้ามาก เอ่อ ดีใจครับ",
            "รายได้เดือนนี้สูงกว่าเป้าหมายมาก ดีใจครับ",
            &[],
        );
        assert_eq!(text, "รายได้เดือนนี้สูงกว่าเป้ามาก ดีใจครับ");
    }

    #[test]
    fn a_term_is_written_as_the_vocabulary_writes_it() {
        assert_eq!(
            settled(
                "เดี๋ยวผมเปิด pool request ให้นะครับ ช่วยรีวิวแล้วเข้าเมนได้เลย",
                "เดี๋ยวผมเปิด pull request ให้นะครับ ช่วย review แล้วเข้า main ได้เลย",
                &["pull request", "review", "main"]
            ),
            (
                "เดี๋ยวผมเปิด pull request ให้นะครับ ช่วย review แล้วเข้า main ได้เลย".to_string(),
                "ok"
            )
        );
    }

    #[test]
    fn a_term_that_does_not_sound_like_the_words_is_refused() {
        // `ที่เก็บไฟล์` is not `Colab`, whatever the answer says.
        let (text, flag) = settled(
            "สำรองข้อมูลขึ้นที่เก็บไฟล์ทุกคืน เอ่อ ตอนตีสอง",
            "สำรองข้อมูลขึ้น Colab ทุกคืน ตอนตีสอง",
            &["Colab"],
        );
        assert_eq!(text, "สำรองข้อมูลขึ้นที่เก็บไฟล์ทุกคืน ตอนตีสอง");
        assert_eq!(flag, "partly");
    }

    #[test]
    fn items_counted_out_become_numbered_lines() {
        assert_eq!(
            settled(
                "วันนี้มีงานสามอย่างครับ หนึ่ง ตอบอีเมลลูกค้า สอง เตรียมสไลด์ สาม โทรหาฝ่ายบัญชี",
                "วันนี้มีงานสามอย่างครับ\n1. ตอบอีเมลลูกค้า\n2. เตรียมสไลด์\n3. โทรหาฝ่ายบัญชี",
                &[]
            ),
            (
                "วันนี้มีงานสามอย่างครับ\n1. ตอบอีเมลลูกค้า\n2. เตรียมสไลด์\n3. โทรหาฝ่ายบัญชี".to_string(),
                "ok"
            )
        );
        assert_eq!(
            settled(
                "วิธีทำนะครับ ขั้นแรกต้มน้ำให้เดือด ต่อมาใส่เส้น สุดท้ายปรุงรส",
                "วิธีทำนะครับ\n1. ต้มน้ำให้เดือด\n2. ใส่เส้น\n3. ปรุงรส",
                &[]
            )
            .0,
            "วิธีทำนะครับ\n1. ต้มน้ำให้เดือด\n2. ใส่เส้น\n3. ปรุงรส"
        );
    }

    #[test]
    fn the_whole_of_the_counting_words_goes() {
        assert_eq!(
            settled(
                "ที่ต้องแก้มีสามข้อครับ ข้อหนึ่ง สีปุ่ม ข้อสอง ขนาดตัวอักษร ข้อสาม รูปหน้าแรก",
                "ที่ต้องแก้มีสามข้อครับ\n1. สีปุ่ม\n2. ขนาดตัวอักษร\n3. รูปหน้าแรก",
                &[]
            ),
            (
                "ที่ต้องแก้มีสามข้อครับ\n1. สีปุ่ม\n2. ขนาดตัวอักษร\n3. รูปหน้าแรก".to_string(),
                "ok"
            )
        );
        assert_eq!(
            settled(
                "เตรียมของนะครับ อย่างแรกเสื้อกันฝน อย่างที่สองไฟฉาย อย่างสุดท้ายยากันยุง",
                "เตรียมของนะครับ\n1. เสื้อกันฝน\n2. ไฟฉาย\n3. ยากันยุง",
                &[]
            )
            .0,
            "เตรียมของนะครับ\n1. เสื้อกันฝน\n2. ไฟฉาย\n3. ยากันยุง"
        );
    }

    #[test]
    fn a_hesitation_or_a_correction_inside_an_item_does_not_undo_the_list() {
        assert_eq!(
            settled(
                "ต้องซื้อสามอย่าง หนึ่งปากกา สองเออ สมุด สามแฟ้ม",
                "ต้องซื้อสามอย่าง\n1. ปากกา\n2. สมุด\n3. แฟ้ม",
                &[]
            )
            .0,
            "ต้องซื้อสามอย่าง\n1. ปากกา\n2. สมุด\n3. แฟ้ม"
        );
        assert_eq!(
            settled(
                "ข้อตกลงมีสองข้อ ข้อหนึ่ง ส่งงานวันศุกร์ ข้อสอง จ่ายเงินสด เอ้ย จ่ายเงินโอน",
                "ข้อตกลงมีสองข้อ\n1. ส่งงานวันศุกร์\n2. จ่ายเงินโอน",
                &[]
            )
            .0,
            "ข้อตกลงมีสองข้อ\n1. ส่งงานวันศุกร์\n2. จ่ายเงินโอน"
        );
    }

    #[test]
    fn a_number_put_right_goes_whole() {
        for (said, answer) in [
            ("งานนี้มีคนมาห้าสิบคน เอ้ยห้าร้อยคนครับ", "งานนี้มีคนมาห้าร้อยคนครับ"),
            (
                "ราคาเหลือสองพันสามร้อย ขอโทษครับ สองพันแปดร้อยบาท",
                "ราคาเหลือสองพันแปดร้อยบาท",
            ),
        ] {
            assert_eq!(
                settled(said, answer, &[]),
                (answer.to_string(), "ok"),
                "{said}"
            );
        }
    }

    #[test]
    fn a_hesitation_goes_though_the_word_beside_it_stays() {
        // The answer also dropped `เขา` and `ด้วย`: those are said, and stay.
        let (text, flag) = settled(
            "แบบว่าหัวหน้าเขาอยากให้ อยากให้ส่งสรุปมาด้วย อืม ก่อนเที่ยง",
            "หัวหน้าอยากให้ส่งสรุปมาก่อนเที่ยง",
            &[],
        );
        assert_eq!(text, "หัวหน้าเขาอยากให้ส่งสรุปมาด้วย ก่อนเที่ยง");
        assert_eq!(flag, "partly");
    }

    #[test]
    fn an_opener_goes_only_where_the_transcript_opens() {
        assert_eq!(
            settled("คือแบบเมื่อคืนไฟดับทั้งซอยเลยครับ", "เมื่อคืนไฟดับทั้งซอยเลยครับ", &[]).0,
            "เมื่อคืนไฟดับทั้งซอยเลยครับ"
        );
        let said = "ห้องนี้คือแบบที่ลูกค้าเลือกครับ";
        assert_eq!(settled(said, "ห้องนี้ที่ลูกค้าเลือกครับ", &[]).0, said);
    }

    #[test]
    fn a_filler_phrase_goes_wherever_it_stands() {
        assert_eq!(
            settled(
                "งานนี้แบบว่าต้องส่งพรุ่งนี้ แล้วก็แบบประมาณว่าต้องตรวจก่อนด้วย",
                "งานนี้ต้องส่งพรุ่งนี้ แล้วก็ต้องตรวจก่อนด้วย",
                &[]
            ),
            ("งานนี้ต้องส่งพรุ่งนี้ แล้วก็ต้องตรวจก่อนด้วย".to_string(), "ok")
        );
        // `คือ` before words that went is filler with them.
        assert_eq!(
            settled(
                "คือเรา เอ่อ เราต้อง เราต้องย้ายของออกก่อนเที่ยงครับ",
                "เราต้องย้ายของออกก่อนเที่ยงครับ",
                &[]
            ),
            ("เราต้องย้ายของออกก่อนเที่ยงครับ".to_string(), "ok")
        );
    }

    #[test]
    fn a_word_that_leads_to_a_counted_item_goes_with_its_counting_words() {
        assert_eq!(
            settled(
                "ฝากสามเรื่องครับ เรื่องแรก จองห้อง เรื่องที่สอง สั่งอาหาร และเรื่องสุดท้าย แจ้งทุกคน",
                "ฝากสามเรื่องครับ\n1. จองห้อง\n2. สั่งอาหาร\n3. แจ้งทุกคน",
                &[]
            ),
            (
                "ฝากสามเรื่องครับ\n1. จองห้อง\n2. สั่งอาหาร\n3. แจ้งทุกคน".to_string(),
                "ok"
            )
        );
    }

    #[test]
    fn what_follows_the_end_of_the_answer_is_not_read() {
        assert_eq!(
            settled(
                "มีสองขั้นครับ ขั้นแรกล้างผัก ต่อมาหั่นเป็นชิ้น",
                "มีสองขั้นครับ\n1. ล้างผัก\n2. หั่นเป็นชิ้น\n<pad><pad>",
                &[]
            )
            .0,
            "มีสองขั้นครับ\n1. ล้างผัก\n2. หั่นเป็นชิ้น"
        );
    }

    #[test]
    fn a_term_run_into_the_next_word_leaves_that_word_whole() {
        assert_eq!(
            settled(
                "หน้าเว็บตัวนี้เขียนด้วยรีแอคครับ",
                "หน้าเว็บตัวนี้เขียนด้วย React ครับ",
                &["React"]
            ),
            ("หน้าเว็บตัวนี้เขียนด้วย React ครับ".to_string(), "ok")
        );
    }

    #[test]
    fn a_term_written_already_takes_the_vocabulary_spelling() {
        assert_eq!(
            settled(
                "ให้ secondEyeช่วยตรวจก่อนเปิด pullRequest ครับ",
                "ให้ second eye ช่วยตรวจก่อนเปิด pull request ครับ",
                &["second eye", "pull request"]
            ),
            (
                "ให้ second eye ช่วยตรวจก่อนเปิด pull request ครับ".to_string(),
                "ok"
            )
        );
        // As the vocabulary writes it already: nothing was done.
        let said = "เปิด pull request ให้แล้วครับ";
        assert_eq!(
            settled(said, said, &["pull request"]),
            (said.to_string(), "same")
        );
        // The answer kept the transcript's capitals: so does the text.
        let said = "ส่ง Report File ให้แล้วครับ";
        assert_eq!(settled(said, said, &["report"]), (said.to_string(), "same"));
    }

    #[test]
    fn of_two_words_that_sound_like_a_term_the_closer_is_it() {
        // `รัน` and `ลิ้น` both sound like `lint` to a Thai ear; `l` says which.
        assert_eq!(
            settled(
                "ให้ระบบรันลิ้นทุกครั้งที่มีโค้ดใหม่",
                "ให้ระบบ lint ทุกครั้งที่มีโค้ดใหม่",
                &["lint"]
            )
            .0,
            "ให้ระบบรัน lint ทุกครั้งที่มีโค้ดใหม่"
        );
    }

    #[test]
    fn a_term_takes_only_the_words_that_sound_like_it() {
        // The answer dropped `มา` along with writing the term: `มา` was said.
        assert_eq!(
            settled(
                "งานเยอะมากต้องเพิ่มคิวมารับก่อน",
                "งานเยอะมากต้องเพิ่ม queue รับก่อน",
                &["queue"]
            )
            .0,
            "งานเยอะมากต้องเพิ่ม queue มารับก่อน"
        );
        assert!(sounds_like("เช็คซ้ำ", "checksum"));
    }

    #[test]
    fn a_term_over_ordinary_words_with_its_consonants_stays_out() {
        // ทุกคืน has the consonants of `token`, not its vowels.
        let said = "ผมออกไปวิ่งทุกคืนก่อนนอน";
        assert_eq!(
            settled(said, "ผมออกไปวิ่ง token ก่อนนอน", &["token"]),
            (said.to_string(), "noReason->standard")
        );
        // The term misheard keeps them.
        assert_eq!(
            settled("ขอโทเคนใหม่หน่อยครับ", "ขอ token ใหม่หน่อยครับ", &["token"]).0,
            "ขอ token ใหม่หน่อยครับ"
        );
    }

    #[test]
    fn lines_the_speaker_did_not_count_out_are_not_made() {
        let said = "ของที่ต้องซื้อมีนม ไข่ แล้วก็ขนมปังครับ";
        let (text, _) = settled(said, "ของที่ต้องซื้อมี\n1. นม\n2. ไข่\n3. ขนมปังครับ", &[]);
        assert_eq!(text, said);
    }

    #[test]
    fn a_word_said_twice_on_purpose_is_written_with_mai_yamok() {
        assert_eq!(
            settled(
                "ช่วยเขียนให้หน่อยครับ เอาแบบสั้น สั้น",
                "ช่วยเขียนให้หน่อยครับ เอาแบบสั้นๆ",
                &[]
            ),
            ("ช่วยเขียนให้หน่อยครับ เอาแบบสั้นๆ".to_string(), "ok")
        );
    }

    #[test]
    fn an_answer_that_is_something_else_changes_nothing() {
        let said = "แอปถอดเสียงบนเครื่องแล้วช่วยเกลาข้อความอีกที";
        for answer in ["TestFlight, prototype, benchmark", "ได้เลยครับ", ""] {
            assert_eq!(settled(said, answer, &["TestFlight"]).0, said, "{answer}");
        }
    }

    #[test]
    fn a_percentage_is_typed_with_its_sign() {
        for (text, typed) in [
            ("สูงกว่าเป้า 20 เปอร์เซ็นต์", "สูงกว่าเป้า 20%"),
            ("ขึ้นจาก 87 เปอร์เซ็นต์เป็น 94.5 เปอร์เซ็นต์", "ขึ้นจาก 87% เป็น 94.5%"),
            ("โตขึ้นแปดเปอร์เซ็นต์ต่อเดือน", "โตขึ้น 8% ต่อเดือน"),
            ("กี่เปอร์เซ็นต์ครับ", "กี่เปอร์เซ็นต์ครับ"),
        ] {
            assert_eq!(percent(text), typed);
        }
    }

    #[test]
    fn the_model_is_asked_only_when_there_is_something_to_do() {
        assert!(!worth_asking("พรุ่งนี้เช้าขอเลื่อนนัดเป็นสิบโมงนะครับ", &[]));
        assert!(worth_asking("เอ่อ พรุ่งนี้เช้าขอเลื่อนนัดนะครับ", &[]));
        assert!(worth_asking("มีสองข้อ ข้อหนึ่งเรื่องเงิน ข้อสองเรื่องเวลา", &[]));
        assert!(worth_asking(
            "เปิดพูลรีเควสให้แล้วครับ",
            &vocabulary(&["pull request"])
        ));
    }

    #[test]
    fn the_model_is_shown_only_the_terms_some_words_sound_like() {
        // `แคปชั่น` sounds like `caption`; nothing here sounds like the others.
        let listed = vocabulary(&["Kubernetes", "thumbnail", "caption"]);
        let transcript = "ทำภาพหน้าปกใหม่แล้วแก้แคปชั่นให้ด้วยนะครับ";
        assert_eq!(shortlist(transcript, &listed), vocabulary(&["caption"]));
        let near = near(transcript, &listed);
        assert!(near[2].ordinary.min(near[2].unknown) <= SOUND_MOST);
        assert!(near[0].ordinary.min(near[0].unknown) > SOUND_MOST);
        assert!(near[1].ordinary.min(near[1].unknown) > SOUND_MOST);
        assert!(near.iter().all(|n| !n.written));
    }
}
