//! Whether the polisher's answer is still what was said. Polishing mends words
//! and leaves some out; it does not answer, obey, or say the opposite.
//! Everything here compares the two texts, so a refused answer costs nothing
//! but the polish: the draft is typed.
use super::x1_cleanup::{letters, needs_tidying};
use oliv_pipeline::{pyu::is_thai, script, sound, thai_format};
use regex::Regex;
use std::ops::Range;
use std::sync::LazyLock;

const TAKES_BACK: &str = concat!(
    "เอ้ย|เอ๊ย|เฮ้ย|ไม่สิ|ไม่ใช่|ไม่เอา|ขอโทษ|พูดผิด|เปลี่ยนเป็น|หมายถึง|เอาใหม่|ขอแก้|เดี๋ยวนะ",
    r"|(?i:\b(?:sorry|i mean|no,? wait|scratch that|actually)\b)",
);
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
    let read = |s: &str| -> Vec<(usize, char)> {
        s.char_indices()
            .filter(|(_, c)| c.is_alphanumeric() || is_thai(*c))
            .map(|(at, c)| (at, c.to_ascii_lowercase()))
            .collect()
    };
    let (a, b) = (read(before), read(after));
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
    found
        .into_iter()
        .rev()
        .map(|(gone, new)| Edit {
            gone: bytes(before, &a, gone),
            new: bytes(after, &b, new),
        })
        .collect()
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
