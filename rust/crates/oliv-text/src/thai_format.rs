//! `sidecar/thai_format.py`: reduplication (`มากมาก` -> `มากๆ`) then spoken
//! numbers -> Arabic digits, on the final cleaned text.

use std::collections::HashSet;

use num_bigint::BigInt;

use crate::data::is_thai_word;
use crate::fillers::between_fillers;
use crate::pyu::{has_thai, is_thai};
use crate::tokenize::word_tokenize;
use crate::wordtonum::words_to_num;

const STOPLIST: [&str; 8] = ["ไม่", "ก็", "ที่", "จะ", "นะ", "ค่ะ", "ครับ", "คะ"];
/// The speaker, said twice, is a sentence started over: `เรา เราต้องไป`.
pub(crate) const SPEAKER: [&str; 4] = ["ผม", "เรา", "ฉัน", "ดิฉัน"];
/// "Each": `สามงวด งวดละ` is two words, the count's and this one's.
const EACH: &str = "ละ";
/// "The first": `สองข้อ ข้อแรก` is the count's word and the first item's, as
/// is any word said again after a number.
const FIRST: &str = "แรก";
const NUMERAL_WORDS: [&str; 18] = [
    "ศูนย์",
    "หนึ่ง",
    "สอง",
    "ยี่",
    "สาม",
    "สี่",
    "ห้า",
    "หก",
    "เจ็ด",
    "แปด",
    "เก้า",
    "เอ็ด",
    "สิบ",
    "ร้อย",
    "พัน",
    "หมื่น",
    "แสน",
    "ล้าน",
];
const DOT: &str = "จุด";
const AT: &str = "ที่";
const IS: &str = "เป็น";
/// What a decimal is counted in: `สองจุดแปดล้าน` is 2.8 ล้าน.
const SCALES: [&str; 4] = ["พัน", "หมื่น", "แสน", "ล้าน"];
/// A number word that can stand alone as an amount in words.
const ROUND: [&str; 6] = ["สิบ", "ร้อย", "พัน", "หมื่น", "แสน", "ล้าน"];
/// A round number after these is not a count: `หลายร้อย`, `ครึ่งล้าน`, `หลักแสน`.
const VAGUE: [&str; 7] = ["หลาย", "กี่", "ครึ่ง", "ค่อน", "หลัก", "ระดับ", "เรือน"];
/// After these only a round number alone is vague: `เป็นล้าน`, but not
/// `เป็นร้อยยี่สิบ`.
const VAGUE_ALONE: [&str; 2] = ["เป็น", "นับ"];
/// Before a round word these make a name of it: `บางแสน`, `นายร้อย`, `กองพัน`.
const NAMED: [&str; 5] = ["บาง", "นาย", "กอง", "พี่", "ขุน"];
/// Names that hold a whole number: the number and the word after it.
const NAMES: [(&str, &str); 4] = [
    ("สามร้อย", "ยอด"),
    ("สามพัน", "โบก"),
    ("สิบสอง", "ปันนา"),
    ("สิบแปด", "มงกุฎ"),
];
/// What is counted. A round word alone (`ร้อย`, `แสน`) is as often a name, a
/// verb or "very" as it is a number, so it is one only before these. `สิบ` is
/// hardly anything else (see `TEN_NAMED`).
const UNITS: [&str; 98] = [
    "บาท",
    "สตางค์",
    "เหรียญ",
    "ดอลลาร์",
    "ดอลลาร์สหรัฐ",
    "ยูโร",
    "ปอนด์",
    "หยวน",
    "เยน",
    "วอน",
    "ปี",
    "ปีก่อน",
    "เดือน",
    "สัปดาห์",
    "อาทิตย์",
    "วัน",
    "คืน",
    "ชั่วโมง",
    "นาที",
    "วินาที",
    "โมง",
    "ทุ่ม",
    "นาฬิกา",
    "ขวบ",
    "เปอร์เซ็นต์",
    "เปอร์เซนต์",
    "percent",
    "Percent",
    "%",
    "องศา",
    "นิ้ว",
    "ฟุต",
    "เมตร",
    "เซนติเมตร",
    "มิลลิเมตร",
    "กิโลเมตร",
    "ไมล์",
    "กิโล",
    "โล",
    "กิโลกรัม",
    "กรัม",
    "มิลลิกรัม",
    "ไมโครกรัม",
    "ตัน",
    "ลิตร",
    "มิลลิลิตร",
    "ไร่",
    "ตารางเมตร",
    "ตารางวา",
    "วัตต์",
    "กิโลวัตต์",
    "พิกเซล",
    "กว่า",
    "คน",
    "ท่าน",
    "ราย",
    "รายการ",
    "ศพ",
    "ตัว",
    "ใบ",
    "อัน",
    "ชิ้น",
    "ครั้ง",
    "เท่า",
    "เรื่อง",
    "ข้อ",
    "คัน",
    "ลำ",
    "หลัง",
    "ห้อง",
    "ชั้น",
    "ต้น",
    "ลูก",
    "ดอก",
    "เม็ด",
    "เล่ม",
    "หน้า",
    "แผ่น",
    "กล่อง",
    "ขวด",
    "แก้ว",
    "ถุง",
    "ชุด",
    "คู่",
    "แห่ง",
    "ประเทศ",
    "จังหวัด",
    "คะแนน",
    "แต้ม",
    "คำ",
    "รอบ",
    "นัด",
    "เส้น",
    "สาย",
    "วิว",
    "หน่วย",
    "ชนิด",
    "ประเภท",
];
/// `พัน` is also "to wrap" and `ร้อย` "to thread", and these are what is
/// wrapped or threaded: `ผ้าพันตัว`, `พันสองรอบ`, `ร้อยเส้น`.
const WRAPPED: [&str; 8] = ["ตัว", "รอบ", "เส้น", "สาย", "ชั้น", "ดอก", "เม็ด", "ต้น"];
/// `สองถึงสามล้าน`: the word after the second number may count the first one too.
const RANGE: [&str; 7] = ["ถึง", "จนถึง", "หรือ", "หรือว่า", "ไป", "-", "–"];
/// `สองล้านครึ่ง` is not two million.
const HALF: &str = "ครึ่ง";
const OVER: &str = "กว่า";
/// Words counted after a number that the tokenizer joins to its last digit:
/// it reads `ตึกสิบสองชั้น` as `สิบ` and `สองชั้น`.
const COUNTED: [&str; 9] = ["ชั้น", "เท่าตัว", "เท่า", "หน้า", "แต้ม", "สาย", "บาน", "บท", "วา"];
/// Far more often the province than 101.
const ROI_ET: &str = "ร้อยเอ็ด";
/// A last digit said after one of these stands for the next place down:
/// `สองแสนแปด` is 280,000 in speech, not 200,008.
const SHORT: [(&str, u32); 4] = [
    ("พัน", 100),
    ("หมื่น", 1_000),
    ("แสน", 10_000),
    ("ล้าน", 100_000),
];
/// After these the digit is read as it stands: `ปีสองพันแปด` is 2008.
const AS_READ: [&str; 13] = [
    "ปี",
    "ค.ศ.",
    "พ.ศ.",
    "คศ",
    "พศ",
    "เลขที่",
    "หมายเลข",
    "รหัส",
    "รุ่น",
    "ห้อง",
    "พอร์ต",
    "port",
    "มาตรา",
];
/// Like `AS_READ`, for a number under a thousand: `ชั้นสิบ`, `เบอร์สองร้อยห้า`.
const PLACE: [&str; 8] = ["ข้อ", "ชั้น", "หน้า", "เบอร์", "อันดับ", "ตอน", "บท", "คลื่น"];
/// Before these `สิบ` is a rank, a name or a saying: `สิบเวร`, `ผู้ชนะสิบทิศ`.
const TEN_NAMED: [&str; 7] = ["โท", "เอก", "ตรี", "เวร", "ตำรวจ", "ทิศ", "ปาก"];
/// The speaker takes back what was just said, so the numbers of the answer
/// need not be the numbers of the speech.
const TAKEN_BACK: [&str; 9] = [
    "เอ้ย",
    "เอ๊ย",
    "เอ๊ะ",
    "อุ๊ย",
    "ไม่ใช่",
    "ไม่ใช้",
    "ไม่สิ",
    "หมายถึง",
    "เปลี่ยนเป็น",
];
const MAI_YAMOK: &str = "ๆ";
const MAX_NUM_RUN: usize = 40;

fn num(tok: &str) -> Option<BigInt> {
    words_to_num(tok).ok()
}

fn numeral_value(tok: &str) -> Option<BigInt> {
    if tok.is_empty()
        || !tok
            .chars()
            .all(|c| NUMERAL_WORDS.iter().any(|w| w.contains(c)))
    {
        return None;
    }
    num(tok)
}

fn is_unit_digit(v: &Option<BigInt>) -> bool {
    v.as_ref()
        .is_some_and(|i| *i >= BigInt::from(0) && *i <= BigInt::from(9))
}

fn render_decimal_segment(seg: &[&str]) -> Option<String> {
    let vals: Vec<Option<BigInt>> = seg.iter().map(|t| num(t)).collect();
    if vals.iter().all(is_unit_digit) {
        return Some(vals.into_iter().map(|v| v.unwrap().to_string()).collect());
    }
    num(&seg.concat()).map(|c| c.to_string())
}

/// Words said on both sides of a filler (`ผม เอ่อ ผม`): the speaker
/// hesitating, so not a word to shorten to `ผมๆ` once the filler is removed.
pub fn words_across_fillers(text: &str) -> HashSet<String> {
    let mut words = HashSet::new();
    let mut before: Option<String> = None;
    for (i, piece) in between_fillers(text).iter().enumerate() {
        let mut tokens = word_tokenize(piece, false);
        if i > 0 && before.is_some() && tokens.first() == before.as_ref() {
            words.extend(before.take());
        }
        if let Some(last) = tokens.pop() {
            before = Some(last);
        }
    }
    words
}

/// `dictated`: the words said on both sides of a filler, when the text is a
/// dictation. There, a word the speaker started over is not shortened.
fn collapse_reduplication(
    tokens: Vec<String>,
    dictated: Option<&HashSet<String>>,
) -> (Vec<String>, usize) {
    let n = tokens.len();
    let mut out = Vec::with_capacity(n);
    let mut changes = 0;
    let mut i = 0;
    while i < n {
        let tok = &tokens[i];
        let mut j = i + 1;
        while j < n && tokens[j] == *tok {
            j += 1;
        }
        let started_over = dictated.is_some_and(|across_fillers| {
            SPEAKER.contains(&tok.as_str())
                || across_fillers.contains(tok)
                || tokens
                    .get(j)
                    .is_some_and(|next| next == EACH || next == FIRST)
                || i.checked_sub(1).is_some_and(|k| {
                    num(&tokens[k]).is_some() || tokens[k].chars().all(|c| c.is_ascii_digit())
                })
        });
        if j - i >= 2
            && is_thai_word(tok)
            && !STOPLIST.contains(&tok.as_str())
            && !started_over
            && num(tok).is_none()
        {
            if j < n && tokens[j] == MAI_YAMOK {
                out.push(tok.clone());
            } else {
                out.push(format!("{tok}{MAI_YAMOK}"));
            }
            changes += 1;
        } else {
            out.extend_from_slice(&tokens[i..j]);
        }
        i = j;
    }
    (out, changes)
}

/// A letter or digit a written number must not touch: `ราคา 500 บาท`.
fn is_word_char(c: char) -> bool {
    is_thai(c) || c.is_alphanumeric()
}

/// Writes `digits` with a space between them and a word on either side.
fn write_number(out: &mut Vec<String>, digits: String, next: Option<&String>) {
    let before = out.last().and_then(|t| t.chars().next_back());
    let after = next.and_then(|t| t.chars().next());
    if before.is_some_and(is_word_char) {
        out.push(" ".into());
    }
    out.push(digits);
    if after.is_some_and(is_word_char) {
        out.push(" ".into());
    }
}

/// Gives a number its first word back: the tokenizer knows `ที่สาม` and
/// `เป็นหนึ่ง` as words, so it reads `วันที่สามสิบเอ็ด` as `ที่สาม` and `สิบเอ็ด`.
fn split_first(tokens: Vec<String>) -> Vec<String> {
    let numeral = |t: Option<&String>| t.is_some_and(|t| numeral_value(t).is_some());
    let mut out = Vec::with_capacity(tokens.len() + 1);
    for (i, tok) in tokens.iter().enumerate() {
        let next = tokens.get(i + 1);
        let goes_on =
            numeral(next) || (next.is_some_and(|t| t == DOT) && numeral(tokens.get(i + 2)));
        let counts = next.is_some_and(|t| numeral(Some(t)) && round_start(t));
        let (word, digit) = match (tok.strip_prefix(AT), tok.strip_prefix(IS)) {
            (Some(digit), _) if goes_on => (AT, digit),
            (_, Some(digit)) if counts => (IS, digit),
            _ => ("", ""),
        };
        if numeral_value(digit).is_some() {
            out.push(word.to_string());
            out.push(digit.to_string());
        } else {
            out.push(tok.clone());
        }
    }
    out
}

/// Gives a number its last digit back: `สิบ` and `สองชั้น` to `สิบ`, `สอง` and
/// `ชั้น`. Only after a word a digit can follow, so `บ้านสองชั้น` stays whole.
fn split_counted(tokens: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = Vec::with_capacity(tokens.len() + 1);
    for tok in tokens {
        let goes_on = out.last().is_some_and(|t| {
            numeral_value(t).is_some() && ROUND.iter().any(|round| t.ends_with(round))
        });
        let digit = COUNTED
            .iter()
            .find_map(|unit| tok.strip_suffix(unit))
            .filter(|digit| goes_on && is_unit_digit(&numeral_value(digit)));
        match digit {
            Some(digit) => {
                out.push(digit.to_string());
                out.push(tok[digit.len()..].to_string());
            }
            None => out.push(tok),
        }
    }
    out
}

fn round_start(text: &str) -> bool {
    ROUND.iter().any(|w| text.starts_with(w))
}

fn round_end(text: &str) -> Option<&'static str> {
    ROUND.into_iter().find(|w| text.ends_with(w))
}

/// Only round words: `ร้อย`, `พันล้าน`.
fn round_alone(mut text: &str) -> bool {
    while let Some(rest) = ROUND.iter().find_map(|w| text.strip_prefix(w)) {
        if rest.is_empty() {
            return true;
        }
        text = rest;
    }
    false
}

/// `หมื่นห้า` as `หมื่น` and 5: a number that ends in a digit said right after a
/// hundred or more. `เอ็ด` is only said when the number is read out in full.
fn short_way(text: &str) -> Option<(&str, u32)> {
    let digit = (1..NUMERAL_WORDS.len()).find(|&i| {
        NUMERAL_WORDS[i] != "เอ็ด"
            && !round_alone(NUMERAL_WORDS[i])
            && text.ends_with(NUMERAL_WORDS[i])
    })?;
    let whole = text.strip_suffix(NUMERAL_WORDS[digit])?;
    let digit = num(NUMERAL_WORDS[digit])?.try_into().ok()?;
    round_end(whole)
        .is_some_and(|w| w != "สิบ")
        .then_some((whole, digit))
}

/// A run of number words in a dictation, `tokens[start..end]`.
struct Run {
    start: usize,
    end: usize,
    text: String,
    decimal: bool,
}

/// The number runs of a dictation. A decimal leaves the word it is counted in
/// out: `สองจุดแปดล้าน` is 2.8 ล้าน.
fn runs(tokens: &[String]) -> Vec<Run> {
    let is_num: Vec<bool> = tokens.iter().map(|t| numeral_value(t).is_some()).collect();
    let mut runs = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        if !is_num[i] {
            i += 1;
            continue;
        }
        let (start, mut dot) = (i, None);
        i += 1;
        while i < tokens.len() {
            if tokens[i] == DOT && is_num.get(i + 1) == Some(&true) {
                dot = Some(i);
            } else if !is_num[i] {
                break;
            }
            i += 1;
        }
        let mut end = i;
        if let Some(dot) = dot {
            let scale = (dot + 2..end).find(|&k| {
                let scale = tokens[k..end].concat();
                round_alone(&scale) && SCALES.iter().any(|w| scale.ends_with(w))
            });
            end = scale.unwrap_or(end);
        }
        runs.push(Run {
            start,
            end,
            text: tokens[start..end].concat(),
            decimal: dot.is_some(),
        });
    }
    runs
}

fn is_space(token: &str) -> bool {
    token.trim().is_empty()
}

fn ends_in_digit(token: &str) -> bool {
    token.ends_with(|c: char| c.is_ascii_digit())
}

/// Whether two numbers said one after the other can be one amount, or one can
/// be counted in the last word of the other: `สองพัน ห้าร้อย`, `สองถึงสามล้าน`.
fn belong_together(a: &Run, b: &Run, between: &[String]) -> bool {
    let mut words = between.iter().filter(|t| !is_space(t));
    let word = words.next();
    if words.next().is_some() || word.is_some_and(|w| !RANGE.contains(&w.as_str())) {
        return false;
    }
    if word.is_none() && num(&format!("{}{}", a.text, b.text)).is_some() {
        return true;
    }
    round_end(&b.text).is_some_and(|w| {
        !a.text.ends_with(w)
            && if a.decimal {
                SCALES.contains(&w)
            } else {
                // `สองสามถึงสี่หมื่น`: the first is two numbers itself.
                num(&a.text).is_none() || num(&format!("{}{w}", a.text)).is_some()
            }
    })
}

/// The digits of a run said in a dictation, or `None` when it is not surely one
/// number: a wrong amount is worse than one left in words.
fn digits_of(tokens: &[String], run: &Run) -> Option<String> {
    let text = run.text.as_str();
    if run.end - run.start > MAX_NUM_RUN {
        return None;
    }
    let mut left = tokens[..run.start].iter().rev().filter(|t| !is_space(t));
    let (before, earlier) = (left.next(), left.next());
    let after = tokens[run.end..].iter().find(|t| !is_space(t));
    let before_in = |words: &[&str]| before.is_some_and(|t| words.contains(&t.as_str()));
    let after_in = |words: &[&str]| after.is_some_and(|t| words.contains(&t.as_str()));

    // Part of it is written in digits already: `1 ล้านสองแสน`, `สองล้าน 5 แสน`,
    // `5 ถึงหกหมื่น`.
    let digits_near = |t: Option<&String>| t.is_some_and(|t| ends_in_digit(t));
    let counts_digits = |t: &String| {
        ends_in_digit(t)
            && round_end(text).is_some_and(|w| w == "ล้าน" || t.len() == 1 || t.contains('.'))
    };
    if digits_near(before)
        || before_in(&[DOT])
        || (before_in(&RANGE) && earlier.is_some_and(counts_digits))
        || (round_end(text).is_some()
            && after.is_some_and(|t| t.starts_with(|c: char| c.is_ascii_digit())))
    {
        return None;
    }
    // The tokenizer gave its first or last word to the word beside it.
    let numeral_in = |found: &dyn Fn(&str) -> bool| NUMERAL_WORDS[1..].iter().any(|w| found(w));
    if (round_start(text)
        && run
            .start
            .checked_sub(1)
            .is_some_and(|k| numeral_in(&|w| !round_alone(w) && tokens[k].ends_with(w))))
        || tokens.get(run.end).is_some_and(|next| {
            !run.decimal
                && numeral_in(&|w| next.starts_with(w) && num(&format!("{text}{w}")).is_some())
        })
    {
        return None;
    }
    let rest = tokens[run.end..].iter().take(3).map(String::as_str);
    let rest = rest.collect::<String>();
    if after_in(&[HALF])
        || NAMES
            .iter()
            .any(|(number, name)| text.ends_with(number) && rest.starts_with(name))
    {
        return None;
    }
    if run.decimal {
        return decimal(&tokens[run.start..run.end]);
    }

    let value = num(text).filter(|v| *v >= BigInt::from(10))?;
    // `ล้านสองล้าน` is one to two million. Only `ล้านล้าน` is one number.
    if text.replacen("ล้านล้าน", "ล้าน", 1).matches("ล้าน").count() > 1
    {
        return None;
    }
    // `พันห้าล้าน` is said for 1,005 and for 1,500 million.
    if text
        .rsplit_once("ล้าน")
        .is_some_and(|(millions, _)| short_way(millions).is_some())
    {
        return None;
    }
    // `ระดับสิบเจ็ดนิ้ว` is exact.
    if round_start(text) && (round_alone(text) || !text.starts_with("สิบ")) {
        let number_before = |t: &String| ends_in_digit(t) || numeral_value(t).is_some();
        if before_in(&VAGUE)
            || before.is_some_and(|t| t.ends_with(MAI_YAMOK))
            || (before_in(&[OVER]) && earlier.is_some_and(number_before))
        {
            return None;
        }
    }
    let read_out = before_in(&AS_READ);
    if round_alone(text) || text == ROI_ET {
        if before_in(&NAMED) || before_in(&VAGUE_ALONE) {
            return None;
        }
        let number = match text {
            "สิบ" => !after_in(&TEN_NAMED),
            "ร้อย" | "พัน" if after_in(&WRAPPED) => false,
            "ร้อย" | ROI_ET if read_out || before_in(&PLACE) => true,
            _ => after_in(&UNITS),
        };
        return number.then(|| value.to_string());
    }
    let Some((whole, digit)) = short_way(text).filter(|_| !read_out) else {
        return Some(value.to_string());
    };
    let Some((_, place)) = SHORT.iter().find(|(scale, _)| whole.ends_with(scale)) else {
        // `สองร้อยห้า` is said for 205 and for 250.
        return before_in(&PLACE).then(|| value.to_string());
    };
    // `ล้านหนึ่ง` is one million, `ล้านแปด` any number of things, `สิบล้านห้า`
    // 10.5 or 15 million, and `สามพันห้าบาท` 3,005 or 3,500.
    let whole_value = num(whole)?;
    if (round_alone(whole) && (digit == 1 || text == "ล้านแปด"))
        || whole_value >= BigInt::from(10_000_000)
        || after_in(&UNITS)
    {
        return None;
    }
    Some((whole_value + digit * place).to_string())
}

/// `สองจุดแปด` as `2.8`.
fn decimal(run: &[String]) -> Option<String> {
    let parts: Vec<Vec<&str>> = run
        .split(|t| t == DOT)
        .map(|part| part.iter().map(String::as_str).collect())
        .collect();
    let (whole, rest) = parts.split_first()?;
    let (last, middle) = rest.split_last()?;
    // `หนึ่งจุดหกหนึ่งจุดเจ็ด` is 1.6 and 1.7.
    if middle.iter().any(|part| part.len() > 1) {
        return None;
    }
    // `หนึ่งล้านจุดห้า` is one and a half million.
    if whole
        .last()
        .is_some_and(|t| SCALES.iter().any(|w| t.ends_with(w)))
    {
        return None;
    }
    let mut written = num(&whole.concat())?.to_string();
    for part in middle.iter().chain([last]) {
        // `สองจุดห้าล้านสามแสน` and `หนึ่งจุดห้าร้อย` are not decimals.
        if part
            .iter()
            .any(|t| ROUND[1..].iter().any(|w| t.contains(w)))
        {
            return None;
        }
        written.push('.');
        written.push_str(&render_decimal_segment(part)?);
    }
    Some(written)
}

/// The number runs of a dictation, each with its digits when it is surely one
/// number.
fn numbers(tokens: &[String]) -> Vec<(Run, Option<String>)> {
    let runs = runs(tokens);
    let mut in_words = vec![false; runs.len()];
    for (i, pair) in runs.windows(2).enumerate() {
        if belong_together(&pair[0], &pair[1], &tokens[pair[0].end..pair[1].start]) {
            in_words[i] = true;
            in_words[i + 1] = true;
        }
    }
    runs.into_iter()
        .zip(in_words)
        .map(|(run, in_words)| {
            let digits = digits_of(tokens, &run).filter(|_| !in_words);
            (run, digits)
        })
        .collect()
}

fn dictated_tokens(tokens: Vec<String>) -> Vec<String> {
    split_counted(split_first(tokens))
}

/// `convert_numbers` for a dictation. The digits stand apart from the words
/// beside them, and what is not surely one number stays as it was said.
fn convert_dictated(tokens: Vec<String>) -> (Vec<String>, usize) {
    let tokens = dictated_tokens(tokens);
    let mut out = Vec::with_capacity(tokens.len());
    let mut changes = 0;
    let mut at = 0;
    for (run, digits) in numbers(&tokens) {
        out.extend_from_slice(&tokens[at..run.start]);
        match digits {
            Some(digits) => {
                write_number(&mut out, digits, tokens.get(run.end));
                changes += 1;
            }
            None => out.extend_from_slice(&tokens[run.start..run.end]),
        }
        at = run.end;
    }
    out.extend_from_slice(&tokens[at..]);
    (out, changes)
}

/// The original's: text that is not a dictation is written as it always was.
fn convert_numbers(tokens: Vec<String>) -> (Vec<String>, usize) {
    let n = tokens.len();
    let is_num: Vec<bool> = tokens.iter().map(|t| numeral_value(t).is_some()).collect();
    let is_dot: Vec<bool> = tokens.iter().map(|t| t == DOT).collect();
    let mut out = Vec::with_capacity(n);
    let mut changes = 0;
    let mut i = 0;
    while i < n {
        if !is_num[i] {
            out.push(tokens[i].clone());
            i += 1;
            continue;
        }
        let mut end = i + 1;
        while end < n {
            if is_num[end] || (is_dot[end] && end + 1 < n && is_num[end + 1]) {
                end += 1;
            } else {
                break;
            }
        }
        let run = &tokens[i..end];
        if end - i > MAX_NUM_RUN {
            out.extend_from_slice(run);
            i = end;
            continue;
        }
        if is_dot[i..end].iter().any(|&d| d) {
            let mut segments: Vec<Vec<&str>> = vec![Vec::new()];
            for k in i..end {
                if is_dot[k] {
                    segments.push(Vec::new());
                } else {
                    segments.last_mut().unwrap().push(&tokens[k]);
                }
            }
            let int_val = num(&segments[0].concat());
            let rendered: Option<Vec<String>> = int_val.as_ref().and_then(|_| {
                segments[1..]
                    .iter()
                    .map(|fs| render_decimal_segment(fs))
                    .collect()
            });
            match (int_val, rendered) {
                (Some(iv), Some(r)) => {
                    out.push(
                        std::iter::once(iv.to_string())
                            .chain(r)
                            .collect::<Vec<_>>()
                            .join("."),
                    );
                    changes += 1;
                }
                _ => out.extend_from_slice(run),
            }
        } else {
            match num(&run.concat()) {
                Some(v) if v >= BigInt::from(10) => {
                    out.push(v.to_string());
                    changes += 1;
                }
                _ => out.extend_from_slice(run),
            }
        }
        i = end;
    }
    (out, changes)
}

/// `dictated`: the words said on both sides of a filler, when the text is a
/// dictation (see `format_dictation`).
fn format(text: &str, dictated: Option<&HashSet<String>>) -> (String, usize) {
    if text.is_empty() || !has_thai(text) {
        return (text.to_string(), 0);
    }
    let tokens = word_tokenize(text, true);
    let (tokens, n_redup) = collapse_reduplication(tokens, dictated);
    let (tokens, n_num) = if dictated.is_some() {
        convert_dictated(tokens)
    } else {
        convert_numbers(tokens)
    };
    (tokens.concat(), n_redup + n_num)
}

/// `apply_thai_format(text)` -> `(formatted_text, n_changes)`.
pub fn apply_thai_format(text: &str) -> (String, usize) {
    format(text, None)
}

/// `apply_thai_format` for a dictation. A word the speaker started over is
/// left as it was said: one in `across_fillers` (see `words_across_fillers`),
/// the speaker's own pronoun, or a word before `ละ`. A number written as
/// digits stands apart from the words beside it.
pub fn format_dictation(text: &str, across_fillers: &HashSet<String>) -> (String, usize) {
    format(text, Some(across_fillers))
}

/// Only the spoken numbers of a dictation, written as `format_dictation` writes
/// them. Nothing else in the text changes.
pub fn format_numbers(text: &str) -> (String, usize) {
    if text.is_empty() || !has_thai(text) {
        return (text.to_string(), 0);
    }
    let (tokens, n) = convert_dictated(word_tokenize(text, true));
    (tokens.concat(), n)
}

/// A whole number of three digits or more in `text`: where it stands and its
/// digits. Not a decimal, a time, a phone number or part of a name (`x100`).
fn whole_numbers(text: &str) -> Vec<Amount> {
    let part = |c: char| c.is_ascii_digit() || matches!(c, '.' | ',' | ':' | '/' | '-');
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(start) = text[at..]
        .find(|c: char| c.is_ascii_digit())
        .map(|i| at + i)
    {
        let end = text[start..]
            .find(|c| !part(c))
            .map_or(text.len(), |i| start + i);
        at = end;
        let token = text[start..end].trim_end_matches(|c: char| !c.is_ascii_digit());
        let next = text[start + token.len()..].chars().next();
        let before = text[..start].chars().next_back();
        let touches = |c: Option<char>| c.is_some_and(|c| c.is_ascii_alphabetic() || part(c));
        let digits = token.replace(',', "");
        let groups = token.split(',').skip(1).all(|g| g.len() == 3);
        if !touches(before)
            && !next.is_some_and(|c| c.is_ascii_alphabetic())
            && digits.len() >= 3
            && !digits.starts_with('0')
            && digits.chars().all(|c| c.is_ascii_digit())
            && groups
        {
            found.push((start..start + token.len(), digits));
        }
    }
    found
}

/// Whether two numbers are one slip apart: a digit wrong, missing or too many,
/// or two digits swapped. Others are two numbers, not one that was miswritten.
fn one_slip(a: &str, b: &str) -> bool {
    let start = a.bytes().zip(b.bytes()).take_while(|(x, y)| x == y).count();
    let (a, b) = (&a[start..], &b[start..]);
    let end = a
        .bytes()
        .rev()
        .zip(b.bytes().rev())
        .take_while(|(x, y)| x == y)
        .count();
    let (a, b) = (&a[..a.len() - end], &b[..b.len() - end]);
    (a.len() <= 1 && b.len() <= 1) || (a.len() == 2 && b.bytes().rev().eq(a.bytes()))
}

/// Where a number stands in a text, and its digits.
type Amount = (std::ops::Range<usize>, String);

/// The amounts of a dictation, written or in words: `whole_numbers` and the runs
/// that `format_numbers` writes, where they stand in `text`. A number read out
/// digit by digit (`หนึ่งสองสามสี่`) is one too.
fn amounts(text: &str) -> Vec<Amount> {
    let mut found = whole_numbers(text);
    let tokens = dictated_tokens(word_tokenize(text, true));
    let length = |tokens: &[String]| tokens.iter().map(String::len).sum::<usize>();
    for (run, digits) in numbers(&tokens) {
        let words = &tokens[run.start..run.end];
        let read_out = || {
            let digits =
                render_decimal_segment(&words.iter().map(String::as_str).collect::<Vec<_>>())?;
            (words.len() >= 4 && digits.len() == words.len()).then_some(digits)
        };
        let digits = digits.or_else(read_out);
        if let Some(digits) =
            digits.filter(|d| d.len() >= 3 && !d.starts_with('0') && !d.contains('.'))
        {
            let start = length(&tokens[..run.start]);
            found.push((start..start + length(words), digits));
        }
    }
    found.sort_by_key(|(at, _)| at.start);
    found
}

fn with_commas(digits: &str) -> String {
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// Puts back the numbers of the speech when a cleanup model wrote other ones:
/// `เจ็ดหมื่นสองพันสี่สิบบาท` came back as `72,440 บาท`, `สามร้อย` as `สี่ร้อย`.
/// Only when the two texts hold as many numbers, each like the one said in its
/// place, and the speaker took nothing back. `None` when nothing changes.
///
/// Numbers of two digits are left alone: there the model, which can hear the
/// recording, is as often right.
pub fn keep_numbers(said: &str, written: &str) -> Option<String> {
    if TAKEN_BACK.iter().any(|cue| said.contains(cue)) {
        return None;
    }
    let spoken = amounts(said);
    let numbers = amounts(written);
    // `345 ล้าน` for `345000000`: the same amount, counted in a word.
    let scaled = |text: &str, at: &std::ops::Range<usize>| round_start(text[at.end..].trim_start());
    let wrong = |((from, digits), (at, now)): &(&Amount, &Amount)| {
        digits != now && !scaled(said, from) && !scaled(written, at)
    };
    let sorted = |v: &[Amount]| {
        let mut v: Vec<String> = v.iter().map(|(_, digits)| digits.clone()).collect();
        v.sort();
        v
    };
    if spoken.len() != numbers.len()
        || sorted(&spoken) == sorted(&numbers)
        || spoken
            .iter()
            .zip(&numbers)
            .filter(wrong)
            .any(|((_, said), (_, now))| !one_slip(said, now))
    {
        return None;
    }
    let mut out = written.to_string();
    for ((from, digits), (at, _)) in spoken.iter().zip(&numbers).filter(wrong).rev() {
        let now = &written[at.clone()];
        let kept = if now.contains(',') {
            with_commas(digits)
        } else if !has_thai(now) {
            digits.clone()
        } else if has_thai(&said[from.clone()]) {
            said[from.clone()].to_string()
        } else {
            continue;
        };
        out.replace_range(at.clone(), &kept);
    }
    (out != written).then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dictated(text: &str) -> String {
        format_dictation(text, &HashSet::new()).0
    }

    #[test]
    fn a_number_after_at_is_read_whole() {
        assert_eq!(
            dictated("งานเลี้ยงจัดวันที่สามสิบเอ็ดมีนาคม"),
            "งานเลี้ยงจัดวันที่ 31 มีนาคม"
        );
        assert_eq!(dictated("ห้องพักอยู่ชั้นที่สี่สิบ"), "ห้องพักอยู่ชั้นที่ 40");
        assert_eq!(dictated("ตั๋วราคาอยู่ที่สองร้อยบาท"), "ตั๋วราคาอยู่ที่ 200 บาท");
        // An ordinal on its own is a word.
        assert_eq!(dictated("เขาเข้าเส้นชัยเป็นคนที่สาม"), "เขาเข้าเส้นชัยเป็นคนที่สาม");
    }

    #[test]
    fn a_number_keeps_the_digit_joined_to_the_word_it_counts() {
        assert_eq!(dictated("ตึกสิบสองชั้น"), "ตึก 12 ชั้น");
        assert_eq!(dictated("นัดที่ห้องสิบสองชั้นสิบห้าครับ"), "นัดที่ห้อง 12 ชั้น 15 ครับ");
        assert_eq!(dictated("ยอดขายโตสิบสองเท่า"), "ยอดขายโต 12 เท่า");
        assert_eq!(dictated("บ้านสองชั้น"), "บ้านสองชั้น");
        assert_eq!(dictated("ราคาแพงกว่าสองเท่า"), "ราคาแพงกว่าสองเท่า");
    }

    #[test]
    fn a_number_said_the_short_way_is_its_amount() {
        for (said, written) in [
            ("ผู้ชมมีสองแสนแปด", "ผู้ชมมี 280000"),
            ("ค่าทัวร์ห้าหมื่นแปดครับ", "ค่าทัวร์ 58000 ครับ"),
            ("เครื่องทำได้พันสองต่อวินาที", "เครื่องทำได้ 1200 ต่อวินาที"),
            ("เงินเดือนสามพันห้า", "เงินเดือน 3500"),
            ("ขายได้หนึ่งแสนสองหมื่นห้า", "ขายได้ 125000"),
            ("บ้านราคาสองล้านห้า", "บ้านราคา 2500000"),
            // Read out in full, or a year.
            ("แสนเอ็ด", "100001"),
            ("เปิดเมื่อปีสองพันแปด", "เปิดเมื่อปี 2008"),
            // Said for 3,005 and for 3,500.
            ("ราคาสามพันห้าบาท", "ราคาสามพันห้าบาท"),
        ] {
            assert_eq!(dictated(said), written);
        }
    }

    #[test]
    fn a_digit_after_a_hundred_can_be_ten_times_more() {
        // Said for 205 and for 250.
        assert_eq!(dictated("ค่าส่งสองร้อยห้าบาท"), "ค่าส่งสองร้อยห้าบาท");
        assert_eq!(dictated("สองพันสองร้อยห้า"), "สองพันสองร้อยห้า");
        assert_eq!(dictated("ห้องสองร้อยห้า"), "ห้อง 205");
        assert_eq!(dictated("ตามมาตราพันเก้า"), "ตามมาตรา 1009");
        // Any unit after the short way, not only `บาท`.
        assert_eq!(dictated("มีคนมาสองพันห้าคน"), "มีคนมาสองพันห้าคน");
        assert_eq!(dictated("ขอยืมล้านหนึ่ง"), "ขอยืมล้านหนึ่ง");
        assert_eq!(dictated("เหตุผลล้านแปด"), "เหตุผลล้านแปด");
    }

    #[test]
    fn a_number_partly_in_digits_stays_as_it_is() {
        for said in [
            "ราคา 2 หมื่นห้า",
            "งบ 1 ล้านสองแสนบาท",
            "ราคา 10 ล้านห้าแสน",
            "เงินเดือน 3 หมื่นห้าพันบาท",
            "ขายได้ 2.5 ล้านสามแสน",
            "จ่ายไป 5 พันสองร้อย",
            "งบสองล้าน 5 แสน",
            "จ่ายไปสองพัน 500 บาท",
            "ราคา 5 ถึงหกหมื่น",
        ] {
            assert_eq!(dictated(said), said);
        }
    }

    #[test]
    fn a_number_that_can_be_two_stays_in_words() {
        for said in [
            "ล้านสองล้าน",
            "สองล้านสามล้าน",
            "ห้าสิบห้าสิบ",
            "ราคาสองถึงสามล้านบาท",
            "คนดูสิบถึงยี่สิบล้าน",
            "ราคาห้า-หกหมื่น",
            "ราคาห้า หกหมื่นบาท",
            "หนึ่งจุดห้าถึงสองล้าน",
            "หนึ่งล้าน สองแสนบาท",
            "ยอดขายพันห้าล้าน",
            "ราคาสองล้านครึ่ง",
            "สองจุดห้าล้านสามแสน",
            "หนึ่งล้านจุดห้า",
        ] {
            assert_eq!(dictated(said), said);
        }
        for (said, written) in [
            ("สองร้อยถึงสามร้อยบาท", "200 ถึง 300 บาท"),
            ("สองล้านถึงสามล้าน", "2000000 ถึง 3000000"),
            ("สิบเอ็ด สิบสอง สิบสาม", "11 12 13"),
            ("ราคาสามสิบกว่าล้านบาท", "ราคา 30 กว่าล้านบาท"),
            ("กำไรสองจุดห้าพันล้านบาท", "กำไร 2.5 พันล้านบาท"),
            ("ยอดกลายเป็นหนึ่งพันห้าร้อย", "ยอดกลายเป็น 1500"),
        ] {
            assert_eq!(dictated(said), written);
        }
    }

    #[test]
    fn a_name_or_a_saying_is_not_a_number() {
        for said in [
            // Places.
            "ไปเที่ยวบางแสน",
            "ตำบลหมื่นไวย",
            "ตำบลแสนสุข",
            "เขาสามร้อยยอด",
            "เที่ยวสามพันโบก",
            "สิบสองปันนา",
            "อาณาจักรล้านนา",
            // Ranks and people.
            "ร้อยตำรวจโทสมชาย",
            "ร้อยตรีสมชาย",
            "พันเอกสมชาย",
            "นายร้อยคนนั้น",
            "สิบเวรหน้าประตู",
            "กองพันทหารราบ",
            "หมื่นหาญ",
            "คุณพันธุ์ทิพย์",
            // Sayings, "very", and the verbs.
            "ปัญหาร้อยแปด",
            "ร้อยแปดพันเก้า",
            "สิบแปดมงกุฎ",
            "ร้อยวันพันปี",
            "แสนยานุภาพ",
            "อาหารแสนอร่อย",
            "ผ้าพันตัว",
            "สายไฟพันกัน",
            "ร้อยเรียงเรื่องราว",
        ] {
            assert_eq!(dictated(said), said);
        }
    }

    #[test]
    fn a_vague_amount_stays_in_words() {
        for said in [
            "ลงทุนครึ่งล้าน",
            "กำไรหลักล้าน",
            "รายได้ระดับร้อยล้าน",
            "คนหลายร้อยล้านคน",
            "คนเป็นพันล้าน",
            "หนึ่งในล้าน",
        ] {
            assert_eq!(dictated(said), said);
        }
        for (said, written) in [
            ("น้ำหนักเป็นร้อยยี่สิบ", "น้ำหนักเป็น 120"),
            ("จอหลักสิบเจ็ดนิ้ว", "จอหลัก 17 นิ้ว"),
            ("รายได้กว่าล้านบาท", "รายได้กว่า 1000000 บาท"),
            ("ใช้เงินพันล้านบาท", "ใช้เงิน 1000000000 บาท"),
            ("นัดวันที่สิบ", "นัดวันที่ 10"),
            ("รอสิบนาที", "รอ 10 นาที"),
        ] {
            assert_eq!(dictated(said), written);
        }
    }

    #[test]
    fn numbers_of_the_speech_are_kept() {
        for (said, written, kept) in [
            (
                "ค่าซ่อมเจ็ดหมื่นสองพันสี่สิบบาท",
                "ค่าซ่อม 72,440 บาท",
                "ค่าซ่อม 72,040 บาท",
            ),
            ("สมาชิกสี่พันห้าสิบเจ็ดคน", "สมาชิก 457 คน", "สมาชิก 4057 คน"),
            ("เปิดพอร์ตเก้าพันเก้าสิบ", "เปิด port 9990", "เปิด port 9090"),
            (
                "ค่าน้ำสามร้อยแปดสิบแปดบาท ค่าไฟสี่พันแปดร้อยแปดสิบบาท",
                "ค่าน้ำ 388 บาท ค่าไฟ 4,800 บาท",
                "ค่าน้ำ 388 บาท ค่าไฟ 4,880 บาท",
            ),
            // In words, and read out digit by digit.
            ("ค่าส่งสามร้อยบาท", "ค่าส่งสี่ร้อยบาท", "ค่าส่งสามร้อยบาท"),
            ("รหัสเจ็ดสองสามสี่", "รหัส 7243", "รหัส 7234"),
        ] {
            assert_eq!(keep_numbers(said, written).as_deref(), Some(kept));
        }
        for (said, written) in [
            ("ค่าเช่าหกหมื่นสองพันบาท", "ค่าเช่า 62,000 บาท"),
            ("ค่าส่งสามร้อยบาท", "ค่าส่ง 300 บาท"),
            // Taken back while speaking.
            ("มัดจำสองหมื่น เอ้ย สามหมื่นหกพันบาท", "มัดจำ 36,000 บาท"),
            ("มัดจำสองหมื่น แล้วเพิ่มเป็นสามหมื่นหกพันบาท", "มัดจำ 36,000 บาท"),
            // The same amount, counted in a word.
            ("ผู้ชมถึงสองร้อยสิบหกล้านคน", "ผู้ชมถึง 216 ล้านคน"),
            // The same numbers the other way round, and another number.
            ("จ่ายพันบาทกับสองพันบาท", "จ่าย 2,000 บาทกับ 1,000 บาท"),
            ("ราคาสี่ร้อยบาท", "ราคา 25,900 บาท"),
            // Not surely one number.
            ("ราคา 2 หมื่นห้า", "ราคา 25,000"),
            // Not whole numbers, or of two digits.
            ("เริ่มเก้าโมงครึ่ง", "เริ่ม 09:30 น."),
            ("ใช้ไมค์เอ็มหนึ่งร้อย", "ใช้ไมค์ M100"),
            ("ห้องสิบสอง", "ห้อง 21"),
        ] {
            assert_eq!(keep_numbers(said, written), None, "{said}");
        }
    }

    #[test]
    fn roi_et_the_province_is_not_a_number() {
        assert_eq!(dictated("เขาอยู่จังหวัดร้อยเอ็ด"), "เขาอยู่จังหวัดร้อยเอ็ด");
        assert_eq!(dictated("พรุ่งนี้ไปร้อยเอ็ดครับ"), "พรุ่งนี้ไปร้อยเอ็ดครับ");
        assert_eq!(dictated("ราคาร้อยเอ็ดบาท"), "ราคา 101 บาท");
    }

    #[test]
    fn a_decimal_keeps_the_word_it_is_counted_in() {
        assert_eq!(
            dictated("ยอดบริจาคอยู่ที่สองจุดแปดล้านบาท"),
            "ยอดบริจาคอยู่ที่ 2.8 ล้านบาท"
        );
        assert_eq!(dictated("ขายได้หนึ่งจุดสี่ห้าล้านชิ้น"), "ขายได้ 1.45 ล้านชิ้น");
        assert_eq!(dictated("ผู้ชมสิบสองจุดห้าล้านคน"), "ผู้ชม 12.5 ล้านคน");
        assert_eq!(dictated("ค่าแรงสองจุดห้าแสนบาท"), "ค่าแรง 2.5 แสนบาท");
        assert_eq!(dictated("เร็วขึ้นสองจุดห้าเท่า"), "เร็วขึ้น 2.5 เท่า");
        assert_eq!(dictated("ประมาณสองล้านห้าแสนบาท"), "ประมาณ 2500000 บาท");
    }

    #[test]
    fn a_round_number_can_be_an_amount_in_words() {
        // Already written by the recogniser: the count's word is not a number.
        assert_eq!(dictated("เงินรางวัลรวม 3 ล้านบาท"), "เงินรางวัลรวม 3 ล้านบาท");
        assert_eq!(dictated("ค่าก่อสร้าง 1.45 ล้านบาท"), "ค่าก่อสร้าง 1.45 ล้านบาท");
        assert_eq!(dictated("มีคนมาหลายร้อยคน"), "มีคนมาหลายร้อยคน");
        assert_eq!(dictated("เสียหายเป็นล้าน"), "เสียหายเป็นล้าน");
        assert_eq!(dictated("เชิญแขกมาร้อยคน"), "เชิญแขกมา 100 คน");
        assert_eq!(dictated("รับประกันร้อยเปอร์เซ็นต์"), "รับประกัน 100 เปอร์เซ็นต์");
    }

    #[test]
    fn text_that_is_not_a_dictation_is_formatted_as_before() {
        assert_eq!(apply_thai_format("วันที่สามสิบเอ็ด").0, "วันที่สาม11");
        assert_eq!(apply_thai_format("สองจุดห้าแสน").0, "2.500000");
    }
}
