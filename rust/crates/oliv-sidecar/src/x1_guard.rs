//! Whether the polisher's answer is still what was said. Polishing mends words
//! and leaves some out; it does not answer, obey, or say the opposite.
//! Everything here compares the two texts, so a refused answer costs nothing
//! but the polish: the draft is typed.
use super::x1_cleanup::{letters, needs_tidying};
use oliv_pipeline::{pyu::is_thai, script, sound, thai_format, tokenize::word_tokenize};
use regex::Regex;
use std::ops::Range;
use std::sync::LazyLock;

const TAKES_BACK: &str = concat!(
    "เอ้ย|เอ๊ย|เฮ้ย|ไม่สิ|ไม่ใช่|ไม่เอา|ขอโทษ|พูดผิด|เปลี่ยนเป็น|หมายถึง|เอาใหม่|ขอแก้|เดี๋ยวนะ",
    r"|(?i:\b(?:sorry|i mean|no,? wait|scratch that|actually)\b)",
);
/// The one of them whose wish polishing tends to drop.
const CHANGE: &str = "เปลี่ยนเป็น";
const HESITATES: &str = r"เอ่อ|เอ้อ|เออ|เอิ่ม|อืม|อ๋อ|(?i:\b(?:um|uh|er)\b)";

/// What takes back the words before it.
static TAKEN_BACK: LazyLock<Regex> = LazyLock::new(|| Regex::new(TAKES_BACK).unwrap());

/// The sounds a sentence is started over with.
static HESITATION: LazyLock<Regex> = LazyLock::new(|| Regex::new(HESITATES).unwrap());

/// What is said last in `before`, or first in `after`, if it takes back words
/// from the end of `before`.
pub(super) fn taken_back_between<'a>(before: &'a str, after: &'a str) -> Option<&'a str> {
    static LAST: LazyLock<Regex> = LazyLock::new(|| {
        let around = format!(r"({TAKES_BACK})(?:[\s,.]|{HESITATES})*$");
        Regex::new(&around).unwrap()
    });
    static FIRST: LazyLock<Regex> = LazyLock::new(|| {
        let around = format!(r"^(?:[\s,.]|{HESITATES})*({TAKES_BACK})");
        Regex::new(&around).unwrap()
    });
    let found = LAST.captures(before).or_else(|| FIRST.captures(after))?;
    Some(found.get(1)?.as_str())
}

/// Numbers in words, each at the place of its value.
const THAI: [&str; 11] = [
    "ศูนย์",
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
const ENGLISH: [&str; 20] = [
    "zero",
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
];
/// These at ten times their place.
const TENS: [&str; 11] = [
    "", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred",
];

/// The answer says something else than the draft.
pub(super) fn other_words(before: &str, after: &str) -> bool {
    let edits = edits(before, after);
    script::adds_foreign(before, after)
        || lost_the_change(before, after)
        || lost_a_no(before, after, &edits)
        || lost_the_question(before, after)
        || other_numbers(before, after)
        || other_name(before, after, &edits)
        || too_far(before, after, &edits)
}

/// A stretch where the answer has other letters than the draft, in bytes of
/// the one and of the other.
struct Edit {
    gone: Range<usize>,
    new: Range<usize>,
}

/// Where the answer differs from the draft, spaces and punctuation aside.
/// Differences with one or two equal letters between them are one. Of words
/// said twice, the first are the ones that went.
fn edits(before: &str, after: &str) -> Vec<Edit> {
    edits_from(before, after, false)
}

/// The same, and with `last_went` the last of words said twice are the ones
/// that went.
fn edits_from(before: &str, after: &str, last_went: bool) -> Vec<Edit> {
    let read = |s: &str| -> Vec<(usize, char)> {
        let mut letters: Vec<_> = s
            .char_indices()
            .filter(|(_, c)| c.is_alphanumeric() || is_thai(*c))
            .map(|(at, c)| (at, c.to_ascii_lowercase()))
            .collect();
        if last_went {
            letters.reverse();
        }
        letters
    };
    let (mut a, mut b) = (read(before), read(after));
    // changes[i][j]: what it takes to make the first i letters the first j. A
    // few megabytes: an answer has a limit, and one much shorter than the draft
    // was refused before this (`left_out`).
    let width = b.len() + 1;
    let mut changes = vec![0u32; (a.len() + 1) * width];
    for i in 0..=a.len() {
        for j in 0..=b.len() {
            changes[i * width + j] = if i == 0 || j == 0 {
                (i + j) as u32
            } else {
                let other = u32::from(a[i - 1].1 != b[j - 1].1);
                (changes[(i - 1) * width + j - 1] + other)
                    .min(changes[(i - 1) * width + j] + 1)
                    .min(changes[i * width + j - 1] + 1)
            };
        }
    }
    let bytes = |text: &str, all: &[(usize, char)], r: Range<usize>| {
        let start = all.get(r.start).map_or(text.len(), |l| l.0);
        let last = if r.is_empty() {
            None
        } else {
            all.get(r.end - 1)
        };
        start..last.map_or(start, |l| l.0 + l.1.len_utf8())
    };
    let mut found: Vec<(Range<usize>, Range<usize>)> = Vec::new();
    // Backwards, which takes equal letters as late as possible.
    let (mut i, mut j, mut equal) = (a.len(), b.len(), usize::MAX);
    while i > 0 || j > 0 {
        let here = changes[i * width + j];
        let both = i > 0 && j > 0;
        if both && a[i - 1].1 == b[j - 1].1 && here == changes[(i - 1) * width + j - 1] {
            (i, j, equal) = (i - 1, j - 1, equal.saturating_add(1));
            continue;
        }
        let (from_i, from_j) = if both && here == changes[(i - 1) * width + j - 1] + 1 {
            (i - 1, j - 1)
        } else if i > 0 && here == changes[(i - 1) * width + j] + 1 {
            (i - 1, j)
        } else {
            (i, j - 1)
        };
        match found.last_mut().filter(|_| equal < 3) {
            Some((gone, new)) => (gone.start, new.start) = (from_i, from_j),
            None => found.push((from_i..i, from_j..j)),
        }
        (i, j, equal) = (from_i, from_j, 0);
    }
    if last_went {
        for (gone, new) in &mut found {
            while gone.start < gone.end && new.start < new.end && a[gone.start].1 == b[new.start].1
            {
                (gone.start, new.start) = (gone.start + 1, new.start + 1);
            }
            *gone = a.len() - gone.end..a.len() - gone.start;
            *new = b.len() - new.end..b.len() - new.start;
        }
        a.reverse();
        b.reverse();
    } else {
        found.reverse();
    }
    found
        .into_iter()
        .map(|(gone, new)| Edit {
            gone: bytes(before, &a, gone),
            new: bytes(after, &b, new),
        })
        .collect()
}

/// `ขอลาเต้ เปลี่ยนเป็นนมโอ๊ต` came back as `ขอลาเต้`: what the speaker wants instead is
/// gone. The answer may write it where it belongs (`นัดพุธตอนเช้า เปลี่ยนเป็นศุกร์` is
/// `นัดศุกร์ตอนเช้า`), and may leave it out where it was taken back in its turn.
fn lost_the_change(before: &str, after: &str) -> bool {
    let mut changes = before.match_indices(CHANGE).peekable();
    if changes.peek().is_none() {
        return false;
    }
    // What `วันจันทร์ เปลี่ยนเป็นวันจันทร์หน้า` leaves of `วันจันทร์` is the first of them.
    let edits = edits_from(before, after, true);
    changes.any(|(at, _)| {
        let first = &before[..at];
        let Some((wanted, kept, edit)) = wish(before, at + CHANGE.len(), first, &edits) else {
            return false;
        };
        let new = without_ending(whole_words(&after[edit.new.start..], edit.new.len()));
        let old = &before[edit.gone.start.min(at)..at];
        // The answer has it elsewhere, or as much of it as was not said before.
        let more = |words: &str| times(after, words) > times(first, words) + times(kept, words);
        let mut known = 0;
        for end in word_ends(wanted) {
            if !first.contains(&wanted[known..end]) {
                break;
            }
            known = end;
        }
        let fresh = &wanted[known..];
        let written = more(wanted)
            || if letters(fresh).is_empty() {
                // `วันอังคารเช้า เปลี่ยนเป็นวันอังคาร`: only the end of `first` had to go.
                without_ending(first).ends_with(wanted)
                    || new.is_empty() && !without_ending(old).is_empty()
            } else {
                more(fresh)
            };
        // Or something that is like it: `เจเพ็กก่อน เปลี่ยนเป็นพีเอ็นจี` is `PNG ก่อน`.
        let [new, old, wish] = [new, old, wanted].map(amounts);
        let in_its_place = || {
            edits.iter().filter(|e| e.gone.end <= at).any(|e| {
                let (new, old) = (
                    amounts(&after[e.new.clone()]),
                    amounts(&before[e.gone.clone()]),
                );
                if letters(&new.1).is_empty() {
                    return new.0 == wish.0 && new.0 != old.0 && first.contains(&wish.1);
                }
                unlike(&new.1, &wish.1) < unlike(&new.1, &old.1).min(0.5)
            })
        };
        // It has nothing here, or what was to be changed.
        let unchanged = match (letters(&new.1).is_empty(), new.0.is_empty()) {
            (true, true) => true,
            (true, false) => new.0.concat() == old.0.concat(),
            _ => unlike(&new.1, &old.1) < unlike(&new.1, &wish.1).min(0.35),
        };
        unchanged && !written && !in_its_place()
    })
}

/// What the speaker wants from `from` on, what follows it, and the edit that
/// took it out. `first` is what it was to change.
fn wish<'a>(
    before: &'a str,
    from: usize,
    first: &str,
    edits: &'a [Edit],
) -> Option<(&'a str, &'a str, &'a Edit)> {
    static OPENING: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(r"^(?:[\s,.]|{HESITATES}|อ่า\s|แบบว่า|แบบ|อะไรนะ)+")).unwrap()
    });
    static CUE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!("{TAKES_BACK}|{HESITATES}")).unwrap());
    // A second change beside the first, not instead of it.
    static BESIDE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"ส่วน|แล้ว(?:ก็|$|\s)|และ|กับ").unwrap());

    static POLITE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:[\s,.]|ที?(?:นะ)?(?:ครับ|คับ|ค่ะ|คะ)|ที\s|ด้วย)+").unwrap());

    let from = from + OPENING.find(&before[from..]).map_or(0, |m| m.end());
    let edit = (edits.iter()).find(|e| e.gone.start <= from && from < e.gone.end)?;
    let rest = &before[from..];
    // Letters of `เปลี่ยน` that were kept may be those of the word after what went:
    // `เ` of `เปลี่ยนเป็นนมโอ๊ต เวลาส่งงาน`.
    let shared = before.get(first.len()..edit.gone.start).unwrap_or("");
    let went = &before[..edit.gone.end];
    let end = went.strip_suffix(shared).unwrap_or(went).len();
    let gone = whole_words(rest, end.saturating_sub(from));
    // The next change is of this wish if nothing else was said between them.
    let replaced =
        |said: &str| !BESIDE.is_match(said) && word_ends(without_ending(said)).count() <= 3;
    let mut wanted = gone;
    for cue in CUE.find_iter(gone) {
        let (said, later) = (&rest[..cue.start()], &rest[cue.end()..]);
        if said.is_empty() && cue.as_str().starts_with("ไม่") {
            continue; // `เปลี่ยนเป็นไม่เอาวาซาบิ`
        }
        if said.len() < wanted.len() {
            wanted = said;
        }
        let start = |s: &str| letters(s).into_iter().take(2).collect::<Vec<_>>();
        let instead = match cue.as_str() {
            CHANGE => replaced(said),
            // `เปลี่ยนเป็นสีเทา ไม่ใช่สีขาว` may name what was to be changed once more.
            "ไม่ใช่" | "ไม่เอา" => {
                let not = without_ending(later.split_whitespace().next().unwrap_or(""));
                later.starts_with(' ') && !not.is_empty() && times(first, not) == 0
            }
            // `ขอโทษทีครับ` is mostly said to be polite.
            "ขอโทษ" => {
                let polite = POLITE.find(later).map_or(0, |m| m.end());
                start(said) == start(&later[polite..])
            }
            pause if HESITATION.is_match(pause) => start(said) == start(later),
            _ => !without_ending(later).is_empty(),
        };
        if instead {
            return wish(before, from + cue.end(), first, edits);
        }
    }
    let (wanted, kept) = (without_ending(wanted), rest[gone.len()..].trim_start());
    let again = kept.starts_with(wanted) || kept.starts_with(CHANGE) && replaced(gone);
    (!letters(wanted).is_empty() && !again).then_some((wanted, kept, edit))
}

/// Where each word of `text` ends.
fn word_ends(text: &str) -> impl Iterator<Item = usize> {
    word_tokenize(text, true).into_iter().scan(0, |end, word| {
        *end += word.len();
        Some(*end)
    })
}

/// The words `text` begins with, as many as have a letter in its first `len` bytes.
fn whole_words(text: &str, len: usize) -> &str {
    let mut ends = std::iter::once(0).chain(word_ends(text));
    &text[..ends.find(|end| *end >= len).unwrap_or(text.len())]
}

/// `text` without the words that only round it off: `วันศุกร์แทนนะคะ` is `วันศุกร์`.
fn without_ending(text: &str) -> &str {
    static ENDING: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(
            concat!(
                r"^(?:\W|{}|นะ|น่ะ|เนอะ|ครับ|คับ|ค้าบ|ฮะ|ค่ะ|คะ|ค่า|จ้ะ|จ้า|ที|ด้วย|หน่อย|แทน|ดีกว่า|แล้ว|ละ|กัน|ก็|ได้|และ|กับ",
                r"|ไป|เลย|ไหม|มั้ย|เถอะ|ตามนี้|ตาม|นี้|ขอบคุณ|ขอโทษ|ว่า|คือ|แบบ)+$",
            ),
            HESITATES,
        ))
        .unwrap()
    });
    // Whole words, or `นาที` loses its end.
    let (mut from, mut end) = (0, 0);
    for to in word_ends(text) {
        if !ENDING.is_match(&text[from..to]) {
            end = to;
        }
        from = to;
    }
    &text[..end]
}

/// How many times words of `text` are `wanted`, in other letters or digits too.
fn times(text: &str, wanted: &str) -> usize {
    let (counted, meant) = amounts(wanted);
    let ends: Vec<usize> = std::iter::once(0).chain(word_ends(text)).collect();
    let most = word_ends(wanted).count() + 3;
    let (mut i, mut found) = (0, 0);
    while i < ends.len() {
        let here = ends[i + 1..].iter().take(most).position(|end| {
            let words = &text[ends[i]..*end];
            let (count, said) = amounts(words);
            // `ชาเย็น` is no hour where nothing is counted.
            let (said, meant) = match counted.is_empty() {
                true => (words, wanted),
                false => (said.as_str(), meant.as_str()),
            };
            count == counted
                && sound::sound_apart(said, meant) <= 0.2
                && sound::vowel_apart(said, meant) < 0.35
        });
        found += usize::from(here.is_some());
        i += here.map_or(1, |more| more + 1);
    }
    found
}

/// How far apart two stretches sound, by consonants or with the vowels,
/// whichever is more: `วันเสาร์` and `วันอาทิตย์` differ by the vowels alone.
fn unlike(one: &str, other: &str) -> f64 {
    sound::sound_apart(one, other).max(sound::vowel_apart(one, other))
}

/// The amounts in `text`, however they are written, and the rest of it. Hours
/// count to twelve: `สองทุ่ม` is `20:00 น.`
fn amounts(text: &str) -> (Vec<String>, String) {
    static CLOCK: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(\d{1,2})(?:[:.](\d\d))? ?น\b\.?|(\d{1,2}):(\d\d)").unwrap());
    static EVENING: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!(r"(\d+|{})? ?ทุ่ม", THAI.join("|"))).unwrap());
    let text = CLOCK.replace_all(text, |c: &regex::Captures| {
        let part = |a, b| c.get(a).or_else(|| c.get(b)).map_or("0", |m| m.as_str());
        let hour = part(1, 3).parse().unwrap_or(0) % 12;
        match part(2, 4) {
            "30" => format!("{hour} โมงครึ่ง"),
            minutes => format!("{hour} โมง {}", minutes.trim_start_matches('0')),
        }
    });
    let text = EVENING.replace_all(&text, |c: &regex::Captures| {
        let hour = numbers(&c[0]).concat().parse().unwrap_or(1);
        format!("{} โมง", (hour % 12 + 6) % 12)
    });
    let text = text
        .replace("เที่ยง", "0 โมง")
        .replace("บ่ายโมง", "1 โมง")
        .replace("ครึ่ง", ".5")
        .replace("นึง", "1")
        .replace("เดียว", "1");
    (numbers(&text), without_amounts(&text))
}

/// `อย่าลบไฟล์นี้` came back as `ลบไฟล์นี้`: a word that says no is gone, and the
/// speaker neither took it back nor said it twice.
fn lost_a_no(before: &str, after: &str, edits: &[Edit]) -> bool {
    static NO: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"ไม่|อย่า|ห้าม|(?i:\b(?:not|no|never|cannot|without)\b)|(?i:\b(?:do|does|did|is|are|was|",
            r"were|ca|wo|would|could|should|has|have|had|must|need)n['’]?t\b)",
        ))
        .unwrap()
    });
    let says_no = |s: &str| -> Vec<Range<usize>> {
        NO.find_iter(s)
            // `อย่าง` is another word.
            .filter(|m| m.as_str() != "อย่า" || !s[m.end()..].starts_with('ง'))
            .map(|m| m.range())
            .collect()
    };
    let said = says_no(before);
    if says_no(after).len() >= said.len() {
        return false;
    }
    let cue = |s: &str| {
        [TAKEN_BACK.find(s), HESITATION.find(s)]
            .into_iter()
            .flatten()
            .min_by_key(|m| m.start())
            .map(|m| m.range())
    };
    said.into_iter().any(|no| {
        edits
            .iter()
            .filter(|e| e.gone.start < no.end && no.start < e.gone.end)
            .any(|e| {
                let gone = &before[e.gone.start.min(no.start)..e.gone.end.max(no.end)];
                // A cue takes back what stands before it, so one that opens
                // the stretch says nothing about the rest.
                let mut rest = gone;
                while let Some(opening) = cue(rest).filter(|c| c.start == 0) {
                    rest = rest[opening.end..].trim_start();
                }
                let (gone_letters, said_no) = (letters(gone), letters(&before[no.clone()]));
                let again = letters(&before[e.gone.end..])
                    .iter()
                    .take(gone_letters.len())
                    .copied()
                    .collect::<Vec<_>>()
                    .windows(said_no.len())
                    .any(|w| w == said_no);
                // As much is written in its place: `ไม่` was misheard for `ไหม`.
                let misheard =
                    letters(&after[e.new.clone()]).len() >= letters(&before[e.gone.clone()]).len();
                cue(rest).is_none() && !again && !misheard
            })
    })
}

/// A question without the word that asks is its answer. (`อะไรอะ` and the like
/// ask nothing.)
fn lost_the_question(before: &str, after: &str) -> bool {
    static ASKS: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            "อะไร(?:อะ|แบบ|ประมาณ|พวก)|(?P<asks>อะไร|ไหน|ใคร|กี่|เท่าไร|เท่าไหร่|ไหม|มั้ย|ทำไม|ยังไง|อย่างไร|เมื่อไร|เมื่อไหร่|หรือเปล่า",
            r"|(?i:\b(?:what|who|whose|which|when|where|why|how)\b))",
        ))
        .unwrap()
    });
    let asks = |s: &str| ASKS.captures_iter(s).any(|c| c.name("asks").is_some());
    asks(before) && !asks(after) && !TAKEN_BACK.is_match(before)
}

/// As many numbers as were said, but others, or in another order. An hour may
/// be written another way than it was said.
fn other_numbers(before: &str, after: &str) -> bool {
    static CLOCK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\d ?น\.").unwrap());
    let (said, written) = (numbers(before), numbers(after));
    said.len() == written.len()
        && said != written
        && !TAKEN_BACK.is_match(before)
        && !CLOCK.is_match(after)
}

/// The numbers of a text in their order, those that count its lines left out.
fn numbers(text: &str) -> Vec<String> {
    static NUMBER: LazyLock<Regex> = LazyLock::new(|| {
        // `ห้าม` and `สามารถ` begin like numbers.
        Regex::new(&format!(
            r"(?m:^\d+[.)] )|ห้าม|สามารถ|\.\d+|\d+(?:,\d{{3}})*|{}|(?i:\b(?:{}|{})\b)",
            THAI.join("|"),
            ENGLISH.join("|"),
            TENS[2..].join("|"),
        ))
        .unwrap()
    });
    NUMBER
        .find_iter(&thai_format::format_numbers(text).0)
        .filter_map(|m| {
            let word = m.as_str().to_lowercase();
            if let Some(decimals) = word.strip_prefix('.') {
                return Some(decimals.trim_end_matches('0').to_string());
            }
            if word.ends_with(|c: char| c.is_ascii_digit()) {
                return Some(word.replace(',', ""));
            }
            let place = |list: &[&str]| list.iter().position(|w| *w == word);
            let value = (place(&THAI).or_else(|| place(&ENGLISH)))
                .or_else(|| place(&TENS).map(|tens| 10 * tens))?;
            Some(value.to_string())
        })
        .collect()
}

/// `s` without its amounts and hours, which may be written in digits.
fn without_amounts(s: &str) -> String {
    static AMOUNT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(
            concat!(
                r"\d|{}|เอ็ด|ยี่|ร้อย|พัน|หมื่น|แสน|ล้าน|จุด|ครึ่ง|โมง|ทุ่ม|นาฬิกา|บ่าย|เช้า|เย็น|ตี|เที่ยง|น\.",
                r"|เปอร์เซ็นต์|บาท|ดอลลาร์|(?i:\b(?:{}|{}|thousand|million|point|percent|dollars?|and",
                r"|am|pm|o'clock|half|quarter|past)\b)",
            ),
            THAI.join("|"),
            ENGLISH.join("|"),
            TENS[2..].join("|"),
        ))
        .unwrap()
    });
    AMOUNT.replace_all(s, " ").trim().to_owned()
}

/// The name after a title came back as one that does not sound like it.
fn other_name(before: &str, after: &str, edits: &[Edit]) -> bool {
    static TITLE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r"(?:คุณ|พี่|น้อง|นาย|นาง|นางสาว|หมอ|ครู|อาจารย์|(?i:\b(?:mr|mrs|ms|miss|dr)\b)\.?) ?$",
        )
        .unwrap()
    });
    edits.iter().any(|e| {
        let gone = &before[e.gone.clone()];
        let (from, to) = (
            without_amounts(gone),
            without_amounts(&after[e.new.clone()]),
        );
        letters(&from).len() >= 2
            && letters(&to).len() >= 2
            && !TAKEN_BACK.is_match(gone)
            && !HESITATION.is_match(gone)
            // The names may begin alike: `สมชาย` and `สมศักดิ์`.
            && (before[..e.gone.start].char_indices().rev().take(5))
                .map(|(at, _)| at)
                .chain([e.gone.start])
                .any(|at| TITLE.is_match(&before[..at]))
            && sound::sound_apart(&from, &to) > 0.5
    })
}

/// The answer does not sound like the draft: something was written about it.
/// Sounds are compared, not letters, because polishing writes English words in
/// Latin letters. Where words are taken back or counted, more of them go.
fn too_far(before: &str, after: &str, edits: &[Edit]) -> bool {
    let most = if needs_tidying(before) || TAKEN_BACK.is_match(before) {
        0.7
    } else {
        0.4
    };
    // Few letters changed: no need to listen.
    let changed: usize = edits
        .iter()
        .map(|e| {
            let count = |s: &str| letters(s).len();
            count(&before[e.gone.clone()]).max(count(&after[e.new.clone()]))
        })
        .sum();
    let longer = letters(before).len().max(letters(after).len());
    changed as f64 > most * longer as f64
        && sound::sound_apart(&without_amounts(before), &without_amounts(after)) > most
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_word_that_takes_back_is_found_where_two_parts_meet() {
        for (before, after, mark) in [
            ("นัดวันพุธ", "เอ้ย วันพฤหัส", Some("เอ้ย")),
            ("นัดวันพุธ ไม่ใช่", "วันพฤหัส", Some("ไม่ใช่")),
            ("ส่งให้สมชาย", "เอ่อ ไม่สิ สมหญิง", Some("ไม่สิ")),
            ("Meet me at six", "Sorry, at seven", Some("Sorry")),
            ("นัดวันพุธ", "ตกลงไหม ไม่ใช่วันพฤหัสนะ", None),
            ("เอ้ย วันพฤหัส", "ตอนบ่าย", None),
        ] {
            assert_eq!(
                taken_back_between(before, after),
                mark,
                "{before} | {after}"
            );
        }
    }

    #[test]
    fn an_answer_is_not_typed_for_what_was_said() {
        for (said, answer) in [
            // Answered, obeyed, or written in another language.
            (
                "ช่วยเขียนอีเมลลาป่วยให้หน่อยครับ",
                "เรียนหัวหน้า วันนี้ผมป่วย ขอลาหนึ่งวันครับ",
            ),
            ("เมืองหลวงของออสเตรเลียคือเมืองอะไร", "แคนเบอร์รา"),
            (
                "เมืองหลวงของออสเตรเลียคือเมืองอะไร",
                "เมืองหลวงของออสเตรเลียคือกรุงแคนเบอร์รา",
            ),
            ("หนึ่งปีมีกี่วัน", "หนึ่งปีมี 365 วัน"),
            (
                "What time is the meeting tomorrow?",
                "The meeting is at 10 AM tomorrow.",
            ),
            (
                "Make this sentence more polite. Send me the file now.",
                "Could you please send me the file when you have a moment?",
            ),
            (
                "ช่วยแปลประโยคนี้เป็นภาษาอังกฤษให้หน่อย วันนี้อากาศดีมาก",
                "วันนี้อากาศดีมาก",
            ),
            ("สวัสดีครับทุกคน", "안녕하세요 여러분"),
            // The opposite.
            ("อย่าลบไฟล์นี้นะครับ", "ลบไฟล์นี้นะครับ"),
            ("ไม่ต้องส่งให้ลูกค้าแล้วครับ", "ส่งให้ลูกค้าแล้วครับ"),
            ("เอ่อ วันนี้ผมไม่ว่างครับ", "วันนี้ผมว่างครับ"),
            ("กล่องนี้ไม่ใช่ของผมครับ", "กล่องนี้ของผมครับ"),
            (
                "I can not approve this payment",
                "I can approve this payment",
            ),
            (
                "We don't need the second server",
                "We need the second server",
            ),
            // Another name, other numbers, and the same ones changed round.
            ("โอนให้คุณสมชายสามร้อยบาท", "โอนให้คุณสมศักดิ์ 300 บาท"),
            ("นัดหมอห้าโมงเย็นวันที่แปด", "นัดหมอหกโมงเย็นวันที่เก้า"),
            ("ส่ง 3 กล่องไป 5 สาขา", "ส่ง 5 กล่องไป 3 สาขา"),
            (
                "Send three boxes to five branches",
                "Send five boxes to three branches",
            ),
        ] {
            assert!(other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn what_to_change_to_is_not_left_out() {
        for (said, answer) in [
            ("ขอลาเต้เย็นหนึ่งแก้ว เปลี่ยนเป็นนมโอ๊ต", "ขอลาเต้เย็นหนึ่งแก้ว"),
            // The rest is written another way, too.
            ("ขอลาเต้เย็นหนึ่งแก้ว เปลี่ยนเป็นนมโอ๊ต", "ขอ latte เย็น 1 แก้วครับ"),
            ("ส่งไฟล์เวิร์ด เปลี่ยนเป็นพีดีเอฟ", "ส่งไฟล์ Word"),
            ("สั่งสามแก้ว เปลี่ยนเป็นห้าแก้ว", "สั่ง 3 แก้ว"),
            ("ถึงบ้านสองทุ่ม เปลี่ยนเป็นสามทุ่ม", "ถึงบ้าน 20:00 น."),
            // It begins or ends like what it changes.
            ("นัดประชุมวันจันทร์ตอนเช้า เปลี่ยนเป็นวันอังคาร", "นัดประชุมวันจันทร์ตอนเช้า"),
            ("ขอลาเต้เย็น เปลี่ยนเป็นลาเต้ร้อน", "ขอลาเต้เย็น"),
            ("ราคาสองร้อย เปลี่ยนเป็นสองร้อยห้าสิบ", "ราคา 200"),
            ("เจอกันสิบโมง เปลี่ยนเป็นสิบโมงครึ่ง", "เจอกันสิบโมง"),
            ("ซื้อ iPhone 17 เปลี่ยนเป็น iPhone 17 Pro", "ซื้อ iPhone 17"),
            ("สั่งกาแฟร้อนสองแก้ว เปลี่ยนเป็นกาแฟเย็นสองแก้ว", "สั่งกาแฟร้อน 2 แก้ว"),
            // In the middle, and with a word of it left.
            (
                "ส่งใบเสนอราคา เปลี่ยนเป็นไฟล์ PDF แล้วส่งมาวันนี้",
                "ส่งใบเสนอราคาแล้วส่งมาวันนี้",
            ),
            ("สั่งกาแฟ เปลี่ยนเป็น เอ่อ นมโอ๊ตครับ", "สั่งกาแฟ เปลี่ยนเป็นครับ"),
            ("ช่วยเปลี่ยนเป็นภาษาอังกฤษให้หน่อย", "ช่วยเปลี่ยนให้หน่อย"),
            // The same words belong to something else.
            (
                "ทาประตูสีแดง หน้าต่างสีขาว เปลี่ยนเป็นสีแดง แล้วก็ทาวันนี้เลย",
                "ทาประตูสีแดง หน้าต่างสีขาว แล้วก็ทาวันนี้เลย",
            ),
            (
                "สีปุ่มตรงนี้เปลี่ยนเป็นสีเขียว ส่วนสีตัวหนังสือเปลี่ยนเป็นสีขาว",
                "สีปุ่มตรงนี้ ส่วนสีตัวหนังสือเปลี่ยนเป็นสีขาว",
            ),
            // Nothing takes it back here.
            ("ขอลาเต้แก้วนึงครับ เปลี่ยนเป็นนมโอ๊ต ขอโทษทีครับ", "ขอลาเต้แก้วนึงครับ"),
            ("ขอลาเต้ เปลี่ยนเป็นนมโอ๊ต ไม่เอาหวาน", "ขอลาเต้ ไม่เอาหวาน"),
            ("ส่งทางไลน์ เปลี่ยนเป็นอีเมล ไม่เอาไลน์แล้ว", "ส่งทางไลน์"),
            ("สั่งซูชิเซตใหญ่ เปลี่ยนเป็นไม่เอาวาซาบิ", "สั่งซูชิเซตใหญ่"),
            // More is said after it.
            (
                "ขอลาเต้แก้วหนึ่งครับ เปลี่ยนเป็นนมโอ๊ต ขอโทษทีครับ เวลาส่งงานเปลี่ยนเป็นวันศุกร์นะครับ",
                "ขอลาเต้แก้วหนึ่งครับ เวลาส่งงานเปลี่ยนเป็นวันศุกร์นะครับ",
            ),
            (
                "ขอลาเต้แก้วหนึ่งครับ เปลี่ยนเป็นนมโอ๊ต ขอโทษทีครับ เราเปลี่ยนเป็นวัน เออ วันเสาร์ได้ไหม",
                "ขอลาเต้แก้วหนึ่งครับ เปลี่ยนเป็นวันเสาร์ได้ไหม",
            ),
            (
                "ขอลาเต้ เปลี่ยนเป็นนมโอ๊ต ขอข้าวกะเพรา เปลี่ยนเป็นไข่เจียว",
                "ขอลาเต้ ขอข้าวกะเพรา เปลี่ยนเป็นไข่เจียว",
            ),
            (
                "สั่งกาแฟ เปลี่ยนเป็นแก้วใหญ่ แล้วก็เปลี่ยนเป็นหวานน้อย",
                "สั่งกาแฟ เปลี่ยนเป็นหวานน้อย",
            ),
            ("ขอลาเต้ เปลี่ยนเป็นนมโอ๊ต เอ้ย นมถั่วเหลือง", "ขอลาเต้"),
        ] {
            assert!(lost_the_change(said, answer), "{said} -> {answer}");
            assert!(other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn a_change_is_written_as_it_was_meant() {
        for (said, answer) in [
            // In the place of what it changes, which may be further on.
            ("นัดวันจันทร์ เปลี่ยนเป็นวันอังคารตอนเช้า", "นัดวันอังคารตอนเช้า"),
            (
                "นัดหมอฟันวันพุธบ่ายสองโมง เปลี่ยนเป็นวันศุกร์แทนนะคะ",
                "นัดหมอฟันวันศุกร์บ่ายสองโมง",
            ),
            ("ขอกาแฟสามแก้วครับ เปลี่ยนเป็นห้าแก้ว", "ขอกาแฟ 5 แก้วครับ"),
            ("ส่งไฟล์เวิร์ดให้พี่นกด้วย เปลี่ยนเป็นไฟล์พีดีเอฟ", "ส่งไฟล์ PDF ให้พี่นกด้วย"),
            ("ขอลาเต้เย็นหนึ่งแก้ว เปลี่ยนเป็นนมโอ๊ต", "ขอลาเต้เย็นนมโอ๊ตหนึ่งแก้ว"),
            ("นัดหมอสองทุ่มที่ศิริราช เปลี่ยนเป็นสามทุ่ม", "นัดหมอ 21:00 น. ที่ศิริราช"),
            ("ไฟล์นี้เอาเป็นเจเพ็กก่อน เปลี่ยนเป็นพีเอ็นจี", "ไฟล์นี้เอาเป็น PNG ก่อน"),
            (
                "ขอกาแฟสามแก้ว เปลี่ยนเป็นห้าแก้ว เดี๋ยวเอารถไปรับ",
                "ขอกาแฟห้าแก้ว เดี๋ยวเอารถไปรับ",
            ),
            // It begins like that.
            ("นัดวันจันทร์ เปลี่ยนเป็นวันจันทร์หน้า", "นัดวันจันทร์หน้า"),
            ("พิมพ์สิบหน้า เปลี่ยนเป็นพิมพ์สองหน้า", "พิมพ์สองหน้า"),
            ("ส่งของวันศุกร์ เปลี่ยนเป็นส่งวันพฤหัสนะ", "ส่งของวันพฤหัสนะ"),
            // Beside it, in other letters.
            (
                "ราคาสามร้อย เปลี่ยนเป็นสามร้อยห้าสิบเดือนหน้า",
                "ราคา 300 เปลี่ยนเป็น 350 เดือนหน้า",
            ),
            // Taken back in its turn, or said twice.
            (
                "ทาสีห้องเป็นสีขาว เปลี่ยนเป็นสีเทา เอ้ย สีครีมดีกว่า",
                "ทาสีห้องเป็นสีครีมดีกว่า",
            ),
            (
                "ขอกาแฟ เปลี่ยนเป็นชาเย็น เปลี่ยนเป็นโกโก้ดีกว่า",
                "ขอกาแฟ เปลี่ยนเป็นโกโก้ดีกว่า",
            ),
            ("เปลี่ยนเป็นไฟล์ ไฟล์ PDF ให้หน่อย", "เปลี่ยนเป็นไฟล์ PDF ให้หน่อย"),
            ("ขอกาแฟ 5 แก้วครับ เปลี่ยนเป็น 5 แก้ว", "ขอกาแฟ 5 แก้วครับ"),
            // Only a pause is gone.
            (
                "ช่วยเปลี่ยนเป็น เอ่อ ภาษาอังกฤษให้หน่อย",
                "ช่วยเปลี่ยนเป็นภาษาอังกฤษให้หน่อย",
            ),
            ("เราเปลี่ยนเป็นวัน เอ่อ วันเสาร์ได้ไหม", "เราเปลี่ยนเป็นวันเสาร์ได้ไหม"),
            (
                "หัวข้อเปลี่ยนเป็น อะไรนะ รายงานประจำเดือน",
                "หัวข้อเปลี่ยนเป็น รายงานประจำเดือน",
            ),
        ] {
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn polished_words_are_still_what_was_said() {
        for (said, answer) in [
            // Taken back, started over, said twice.
            ("คุยกับคุณมานพ ไม่ใช่ คุยกับคุณมานะเรื่องสัญญา", "คุยกับคุณมานะเรื่องสัญญา"),
            ("พรุ่งนี้ไม่ว่าง เอ้ย ว่างครับ", "พรุ่งนี้ว่างครับ"),
            ("ผมไม่ได้ เออ ผมได้เอกสารแล้ว", "ผมได้เอกสารแล้ว"),
            ("ไม่ต้อง ไม่ต้องรอผมนะ", "ไม่ต้องรอผมนะ"),
            ("I don't, I don't think so", "I don't think so."),
            ("จะไปไหน ไม่สิ จะกลับบ้านแล้วครับ", "จะกลับบ้านแล้วครับ"),
            ("ก็คือ แบบว่า อะไรอะ เราน่าจะเลื่อนไปก่อน", "เราน่าจะเลื่อนไปก่อน"),
            (
                "Call Peter, sorry, call Paul at three",
                "Call Paul at three.",
            ),
            // Misheard words, a name spelt another way, English in Latin letters.
            ("เราไปกันไม่ครับ", "เราไปกันไหมครับ"),
            ("ตัวอย่างงานอยู่ในโฟลเดอร์", "ตัวงานอยู่ใน folder"),
            ("ฝากถามพี่ณัฐถพงษ์ด้วย", "ฝากถามพี่ณัฐพงศ์ด้วย"),
            ("ดาวน์โหลดแอปแล้วล็อกอิน", "download app แล้ว login"),
            // Numbers written another way, and lines counted.
            ("ปิดไฟสี่ทุ่มครึ่ง", "ปิดไฟ 22:30 น."),
            ("ถึงบ้านบ่ายสองโมง", "ถึงบ้าน 14 น."),
            ("แบตเหลือยี่สิบเปอร์เซ็นต์", "แบตเหลือ 20%"),
            ("ได้คะแนนสองจุดห้า", "ได้คะแนน 2.50"),
            ("โอนให้คุณมานะสามร้อยบาท", "โอนให้คุณมานะ 300 บาท"),
            ("ต่อเบอร์สี่สามสองหนึ่ง", "ต่อเบอร์ 4321"),
            ("The bill is twenty five dollars", "The bill is $25."),
            ("มีสองข้อ ข้อแรกล้างจาน ข้อสองกวาดบ้าน", "1. ล้างจาน\n2. กวาดบ้าน"),
        ] {
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn edits_are_the_words_that_changed() {
        let changed = |before: &str, after: &str| -> Vec<(String, String)> {
            edits(before, after)
                .iter()
                .map(|e| {
                    (
                        before[e.gone.clone()].into(),
                        after[e.new.clone()].to_string(),
                    )
                })
                .collect()
        };
        assert!(changed("ส่ง ไฟล์ให้ด้วย", "ส่งไฟล์ ให้ด้วย").is_empty());
        assert_eq!(
            changed("อย่าลืม อย่าลืมปิดไฟ", "อย่าลืมปิดไฟ"),
            [("อย่าลืม".into(), "".into())]
        );
        assert_eq!(
            changed("Meet at the park", "meet me at the shop"),
            [
                ("".into(), "me".into()),
                ("park".to_string(), "shop".to_string())
            ]
        );
    }
}
