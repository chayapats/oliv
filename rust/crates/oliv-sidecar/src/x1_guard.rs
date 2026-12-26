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
    "เอ้ย|เอ๊ย|เฮ้ย|อุ๊ย|ไม่สิ|ไม่ใช่|ไม่เอา|ขอโทษ|โทษที|(?:พูด|บอก|จำ)ผิด|เปลี่ยนเป็น|หมายถึง|เอาใหม่|ขอแก้|แก้เป็น|เดี๋ยวนะ",
    r"|เปลี่ยนใจ(?:แล้ว)?(?:\s|เอา|เป็น|$)|(?i:\b(?:sorry|i mean|no,? wait|scratch that|actually)\b)",
);
/// The one of them whose wish polishing tends to drop most (see `changes`).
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

/// Where the speaker says that something else is wanted from here on:
/// `เปลี่ยนเป็น`, `เปลี่ยนใจ เอาเป็น`, `ไม่ใช่สิ`. (`จะเปลี่ยนใจไหม` says nothing of the kind.)
pub(super) fn changes(text: &str) -> Vec<Range<usize>> {
    const SAYS_SO: &str = "สิ";
    static ASKS: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"เปลี่ยนเป็น|เปลี่ยนใจ(?:แล้ว)?(?:\s|เอา|เป็น|$)|ไม่(?:ใช่)?สิ").unwrap()
    });
    ASKS.find_iter(text)
        // `ไม่ใช่สิ่งที่` and `ไม่สิ้นสุด` are other words.
        .filter(|m| {
            !m.as_str().ends_with(SAYS_SO)
                || word_ends(beginning(&text[m.end() - SAYS_SO.len()..])).next()
                    == Some(SAYS_SO.len())
        })
        .map(|m| m.range())
        .collect()
}

/// The same, and the words that say so now and then: `เอ้ย`, `หมายถึง`, `I mean`.
pub(super) fn corrections(text: &str) -> Vec<Range<usize>> {
    static ASKS: LazyLock<Regex> = LazyLock::new(|| {
        let polite = r"(?:ที)?(?:นะ)?(?:ครับ|คับ|ค่ะ|คะ)";
        // `ไม่ใช่สีขาว` says what is not wanted, `ไม่ใช่ สีขาว` what is. `ไปขอโทษลูกค้า` takes
        // nothing back.
        let all = TAKES_BACK
            // `ไม่สิ` is one of `changes`, and `ไม่สิ้นสุด` is not.
            .replace("ไม่สิ|", "")
            .replace("ไม่ใช่|ไม่เอา", r"(?:ไม่ใช่|ไม่เอา)(?:ครับ|คับ|ค่ะ)?\s")
            .replace("ขอโทษ|", &format!(r"ขอโทษ(?:{polite}|\s)|"));
        Regex::new(&format!(r"\sเอาเป็น|(?:{all})(?:{polite})?")).unwrap()
    });
    let mut found = changes(text);
    let sure = found.clone();
    let others = ASKS.find_iter(text).map(|m| m.range());
    found.extend(others.filter(|o| sure.iter().all(|c| o.end <= c.start || c.end <= o.start)));
    found.sort_by_key(|c| c.start);
    found
}

/// `กินหมูกระทะวันศุกร์ เปลี่ยนใจ เอาเป็นหมูกระทะ`: the polisher put what is wanted where it
/// belongs, and left the words that ask for it. The answer without them.
pub(super) fn without_the_request(before: &str, after: &str) -> Option<String> {
    static ASKS: LazyLock<Regex> = LazyLock::new(|| Regex::new("ไหม|มั้ย|หรือ").unwrap());
    if corrections(before).is_empty() {
        return None;
    }
    let mut text = after.to_owned();
    while let Some(request) = corrections(&text).into_iter().find_map(|change| {
        let from = text.len() - without_opening(&text[change.end..]).len();
        let (wish, wanted) = first_words(&text[from..])
            .map(|wish| (wish, without_ending(wish)))
            .into_iter()
            .find(|(_, wanted)| {
                letters(wanted).len() > 3 && put_there(before, &text, change.start, from, wanted)
            })?;
        // `เปลี่ยนเป็นห้องใหญ่ได้ไหมครับ` still asks.
        let all = !ASKS.is_match(&wish[wanted.len()..]);
        Some(change.start..from + if all { wish.len() } else { wanted.len() })
    }) {
        let (first, rest) = (&text[..request.start], &text[request.end..]);
        text = format!("{} {}", first.trim_end(), rest.trim_start());
        text.truncate(text.trim_end().len());
    }
    (text.len() < after.len()).then_some(text)
}

/// The answer has `wanted`, which was asked for at `asks`, before `at` too, where the draft has
/// something else. Twice `หนึ่งพันห้าร้อย` is twice the same, also where the answer has `1,500`.
fn put_there(before: &str, after: &str, at: usize, asks: usize, wanted: &str) -> bool {
    let first = &after[..at];
    if !first.contains(wanted) || said(after, wanted) <= said(before, wanted) {
        return false;
    }
    let edits = edits(before, after);
    let stood = |from: usize| stood(before, after, &edits, from..from + wanted.len());
    let asked = stood(asks).unwrap_or(wanted);
    let mut places = first
        .match_indices(wanted)
        .filter_map(|(from, _)| stood(from));
    places.any(|there| !same(there, asked))
}

/// What the draft has where the answer has other letters in `range`.
fn stood<'a>(before: &'a str, after: &str, edits: &[Edit], range: Range<usize>) -> Option<&'a str> {
    let mut here = (edits.iter()).filter(|e| e.new.start < range.end && range.start < e.new.end);
    let one = here.next()?;
    let last = here.next_back().unwrap_or(one);
    // The letters beside what was changed stand in the draft too.
    let count = |r: Range<usize>| {
        let letters = after.get(r).unwrap_or("").chars();
        letters.filter(|c| counts(*c)).count()
    };
    let place = |text: &str| -> Vec<usize> {
        let letters = text.char_indices().filter(|(_, c)| counts(*c));
        letters.map(|(at, _)| at).collect()
    };
    let start = match count(range.start..one.new.start) {
        0 => one.gone.start,
        n => {
            let places = place(&before[..one.gone.start]);
            places.len().checked_sub(n).map_or(0, |n| places[n])
        }
    };
    let rest = &before[last.gone.end..];
    let end = place(rest)
        .get(count(last.new.end..range.end))
        .map_or(rest.len(), |at| *at);
    let there = before[start..last.gone.end + end].trim();
    // And those of the words beside it that were compared with these.
    let [lead, tail] = [one.new.start..range.start, range.end..last.new.end]
        .map(|beside| after.get(beside).unwrap_or("").trim());
    let there = there.strip_prefix(lead).unwrap_or(there);
    let there = there.strip_suffix(tail).unwrap_or(there).trim();
    (!there.is_empty()).then_some(there)
}

/// The two say the same, but for a slip of the recogniser: `ณัฐถพงษ์` and `ณัฐพงศ์`, and not
/// `วันพุธ` and `วันพฤหัส`, which sound alike with the word they begin with.
fn same(one: &str, other: &str) -> bool {
    let [a, b] = [one, other].map(letters);
    let holds =
        |long: &[char], short: &[char]| long.windows(short.len().max(1)).any(|w| w == short);
    if a.is_empty() || b.is_empty() || holds(&a, &b) || holds(&b, &a) {
        return true;
    }
    let [mut a, mut b] = [one, other].map(|s| word_tokenize(s.trim(), true));
    while !a.is_empty() && a.first() == b.first() {
        a.remove(0);
        b.remove(0);
    }
    while a.last().is_some() && a.last() == b.last() {
        a.pop();
        b.pop();
    }
    numbers(one) == numbers(other) && unlike(&a.concat(), &b.concat()) <= 0.2
}

/// What is compared: spaces and punctuation are not.
fn counts(c: char) -> bool {
    c.is_alphanumeric() || is_thai(c)
}

/// As much of `text` as it takes to know its first words.
fn beginning(text: &str) -> &str {
    &text[..text.char_indices().nth(40).map_or(text.len(), |c| c.0)]
}

/// How often `words` stand in `text`. `ปิด` is not said in `เปิด`, nor `500` in `1,500`.
fn said(text: &str, words: &str) -> usize {
    (text.match_indices(words))
        .filter(|(at, _)| {
            let next = words.chars().next();
            let mut last = text[..*at].chars().rev();
            match last.next() {
                Some('เ' | 'แ' | 'โ' | 'ใ' | 'ไ') => false,
                Some(',' | '.') => !(digit(last.next()) && digit(next)),
                last => !(latin(last) && latin(next)),
            }
        })
        .count()
}

fn digit(c: Option<char>) -> bool {
    c.is_some_and(|c| c.is_ascii_digit())
}

fn latin(c: Option<char>) -> bool {
    c.is_some_and(|c| c.is_ascii_alphanumeric())
}

/// `text` to its first space, and to the space after a number if that comes first. English
/// words and numbers have spaces around them: `ส่ง invoice`, `ห้อง 305 นะครับ`.
fn first_words(text: &str) -> [&str; 2] {
    [false, true].map(|number| {
        let mut spaces = text.match_indices(char::is_whitespace);
        let end = spaces.find(|(at, space)| {
            let last = text[..*at].chars().last();
            (!latin(last) || number && digit(last))
                && !latin(text[at + space.len()..].chars().next())
        });
        &text[..end.map_or(text.len(), |(at, _)| at)]
    })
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
        || wants_the_other(before, after)
        || lost_the_question(before, after)
        || other_numbers(before, after)
        || other_name(before, after, &edits)
        || too_far(before, after, &edits)
}

/// A stretch where the answer has other letters than the draft, in bytes of
/// the one and of the other.
#[derive(Clone)]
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
            .filter(|(_, c)| counts(*c))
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
    let changes = corrections(before);
    if changes.is_empty() {
        return false;
    }
    // What `วันจันทร์ เปลี่ยนเป็นวันจันทร์หน้า` leaves of `วันจันทร์` is the first of them.
    let edits = edits_from(before, after, true);
    changes.into_iter().any(|Range { start: at, end }| {
        let first = &before[..at];
        let went = (edits.iter()).find(|e| e.gone.start < at && at < e.gone.end);
        if went.is_some_and(|e| {
            lost_the_time(before, after, e.gone.start, at..end)
                || lost_the_rest(before, after, e.gone.start, at..end)
                || e.new.is_empty() && lost_a_clause(before, e.gone.start, at..end)
        }) || lost_beside(before, after, &edits, at..end)
            || kept_both(before, after, at..end)
        {
            return true;
        }
        let Some((wanted, kept, edit)) = wish(before, end, first, &edits) else {
            return false;
        };
        let asked = &before[end..];
        let gone = whole_words(asked, edit.gone.end.saturating_sub(end));
        let change = before[at..].starts_with(CHANGE);
        let rest = &asked[gone.len()..];
        if !change && starts_over(first, without_opening(gone), rest) {
            return false;
        }
        let new = without_ending(whole_words(&after[edit.new.start..], edit.new.len()));
        let old = &before[edit.gone.start.min(at)..at];
        // The answer has it elsewhere, or as much of it as was not said before.
        let more = |words: &str| times(after, words) > times(first, words) + times(kept, words);
        let mut known = 0;
        for end in word_ends(wanted) {
            if said(first, &wanted[known..end]) == 0 {
                break;
            }
            known = end;
        }
        let fresh = without_opening(&wanted[known..]);
        // The wish as far as it went, or to the end of the word it stops in.
        let next = match rest.strip_prefix(' ') {
            // `send it to Mary`: a space between English words ends no wish.
            Some(next) if latin(gone.chars().last()) && latin(next.chars().next()) => next,
            _ => rest,
        };
        let to = asked.len() - next.find(' ').map_or(0, |at| next.len() - at);
        let whole = asked[..to].trim();
        let opening = asked.len() - without_opening(asked).len();
        // `หกหมื่น อะไรประมาณนี้` is `หกหมื่น`.
        let piece = asked[opening..]
            .find(' ')
            .map_or(asked.len(), |at| opening + at);
        let little = asked.get(piece..gone.len()).unwrap_or("");
        let piece = match without_ending(&without_wordy(little)).is_empty() {
            true => piece,
            false => gone.len(),
        };
        let says = |to: usize| (asked.get(opening..to)).is_some_and(|w| says_it(first, w, after));
        let written = more(wanted)
            || !change && (says(gone.len()) || says(to) || says(piece))
            // `พี่หน่อย` is a name, and `หน่อย` often rounds off a wish.
            || letters(whole).len() > 2
                && !kept.contains(whole)
                && said(after, whole) > said(first, whole)
            || if letters(fresh).is_empty() {
                // `วันอังคารเช้า เปลี่ยนเป็นวันอังคาร`: only the end of `first` had to go.
                ends_in(&after[..edit.new.start], wanted)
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
                    // `สามศูนย์ห้า` is `305`.
                    let [new, old, asked] = [&new.0, &old.0, &wish.0].map(|n| n.concat());
                    return new == asked && new != old && first.contains(&wish.1);
                }
                // `ไปรับลูก ไม่สิ แม่ไปรับ` is `แม่ไปรับลูก`.
                let part = new.1.trim();
                if !change && letters(part).len() > 2 && wish.1.contains(part) {
                    return !first.contains(part);
                }
                unlike(&new.1, &wish.1) < unlike(&new.1, &old.1).min(0.5)
            })
        };
        // It has nothing here, or what was to be changed.
        let unchanged = match (letters(&new.1).is_empty(), new.0.is_empty()) {
            (true, true) => true,
            // A number nobody said counts the lines.
            (true, false) => {
                let [new, old, wanted] = [&new.0, &old.0, &wish.0].map(|n| n.concat());
                // `fifty, sorry, sixty thousand` is not `50,000`.
                let tens = |n: &str| n.trim_end_matches('0').to_owned();
                new == old
                    || !old.is_empty() && new != wanted && tens(&new) == tens(&old)
                    || wish.0.is_empty()
                    || !letters(&wish.1).is_empty() && !first.contains(wish.1.trim())
            }
            _ => {
                unlike(&new.1, &old.1) < unlike(&new.1, &wish.1).min(0.35)
                    || letters(&new.1).len() > 4
                        && first.contains(new.1.trim())
                        && !wish.1.contains(new.1.trim())
            }
        };
        unchanged && !written && !in_its_place()
    })
}

/// The last words of `text` are `wanted`, and not a part of others: `ไม่อนุมัติ`, `ปลดล็อก` and
/// `สิบห้า` do not end in `อนุมัติ`, `ล็อก` and `ห้า`.
fn ends_in(text: &str, wanted: &str) -> bool {
    let text = without_ending(text);
    let Some(rest) = text.strip_suffix(wanted) else {
        return false;
    };
    let apart = [numbers(rest), numbers(wanted)].concat();
    said(text, wanted) > said(rest, wanted)
        && (rest.is_empty() || word_ends(text).any(|end| end == rest.len()))
        && numbers(text) == apart
        && !["ไม่", "อย่า", "ห้าม"].iter().any(|no| rest.ends_with(no))
}

/// `ว่าส่งแล้ว ไม่สิ ยังไม่ได้ส่ง บอกว่าจะส่ง`: what is asked for is said in the words after
/// `gone`, whose last ones take up the sentence again.
fn starts_over(first: &str, gone: &str, kept: &str) -> bool {
    let Some((_, last)) = gone.trim().rsplit_once(' ') else {
        return false;
    };
    let word = &last[..word_ends(last).next().unwrap_or(0)];
    let goes_on = !gone.ends_with(' ') && !kept.is_empty() && !kept.starts_with(' ');
    goes_on && !word.is_empty() && first.contains(word)
}

/// `ก่อนวันพุธ เอ้ย ภายในวันศุกร์` came back as `ก่อนวันศุกร์`: what is asked for (`wanted`, to
/// the next space) is there, but for words before it that say little or were said already.
fn says_it(first: &str, wanted: &str, after: &str) -> bool {
    static SMALL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?:\s|ที่|ไป|มา|ใน|ภายใน|ขอ|เป็น|วัน|ให้|กับ|มัน|คือ|จะ|เอา|ของ|ตอน|เลื่อน|เพิ่ม|ลด|ปรับ",
            r"|the|to|a|at|it|that|make|let|'s|do|say)+$",
        ))
        .unwrap()
    });
    let [first, all, after] = [first, wanted.trim(), after].map(str::to_lowercase);
    let wanted = without_ending(&all);
    let more = |words: &str| {
        letters(words).len() > 2 && said(&after, words) > said(&first, words)
            || word_ends(words).count() < 5
                && !numbers(words).is_empty()
                && times(&after, words) > times(&first, words)
    };
    // `พี่หน่อย` is a name.
    if more(&all) {
        return true;
    }
    let mut from = 0;
    for to in word_ends(wanted) {
        if more(&wanted[from..]) {
            return true;
        }
        let word = &wanted[from..to];
        if !SMALL.is_match(word) && times(&first, word) == 0 {
            return false;
        }
        from = to;
    }
    false
}

/// What is said beside a thing begins with these: where, for whom, as what, which way.
const BESIDE: [&[&str]; 4] = [
    &[
        "ที่",
        "ใน",
        "บน",
        "ใต้",
        "ตรง",
        "ฝั่ง",
        "แถว",
        "ข้าง",
        "ใกล้",
        "at",
        "in",
        "on",
    ],
    &["ให้", "กับ", "to", "for", "with"],
    &["เป็น", "as"],
    &["ไป"],
];

/// With these a whole clause is said anew.
const CLAUSE: [&str; 9] = ["จะ", "ไป", "มา", "ให้", "ก็", "เรา", "ผม", "ฉัน", "I"];

/// Which of them `word` is.
fn beside(word: &str) -> Option<usize> {
    // `กันที่` counts as one word.
    let word = word.trim_start_matches("กัน").to_lowercase();
    BESIDE.iter().position(|k| k.contains(&word.as_str()))
}

/// `ให้คุณสมพรที่ชั้นเก้า เอ้ย คุณสมศรี` without the floor: it went (from `went` on) with the
/// name that was changed at `change`, and no other was said.
fn lost_the_rest(before: &str, after: &str, went: usize, change: Range<usize>) -> bool {
    /// How.
    const BY: &str = "โดย";
    // `ส่งให้เพื่อนโดยรถไฟ เอ้ย เครื่องบิน` changes the last of these only.
    if let Some(at) = before[went..change.start].find(BY) {
        return letters(&before[went..went + at]).len() > 5 && !after.contains(BY);
    }
    let instead = without_opening(&before[change.end..]);
    let asked = word_tokenize(instead, true);
    let Some(head) = asked.first().filter(|w| letters(w).len() > 1) else {
        return false;
    };
    if lost_the_amount(&before[went..change.start], instead, after) {
        return true;
    }
    let clause = CLAUSE.contains(&head.as_str());
    // One thing is put for another where both begin alike: with a word, like `คุณ`, or with as
    // much as `ยาแก้` of `ยาแก้ไอ`. `ไปวิ่ง` and `ไปว่ายน้ำ` are two things to do.
    let first = &before[..went];
    let least = match clause {
        true => asked.iter().take(2).map(String::len).sum(),
        false => 0,
    };
    let alike = (first.char_indices().rev().take(12)).any(|(at, _)| {
        let same = &first[at..];
        letters(same).len() > 2 && same.len() >= least && instead.starts_with(same)
    });
    // `แท็กซี่ไปสนามบิน เปลี่ยนเป็นรถคันใหญ่` changes the taxi, whatever it is called.
    let named = [CHANGE, "แก้เป็น"]
        .iter()
        .any(|c| before[change.start..].starts_with(c));
    let from = if alike || named && !clause {
        went
    } else {
        let from = first.rfind(' ').map_or(0, |at| at + 1);
        let said = before[from..change.start].rfind(head.as_str());
        match said.map(|at| from + at + head.len()) {
            Some(end) if end + 9 >= went && !clause => end,
            _ => return false,
        }
    };
    let old = word_tokenize(&before[from..change.start], true);
    // `ไข่เจียวแทนไข่ดาว` changes what was not named, and the dish stays.
    static INSTEAD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\S+?แทน(\S+)").unwrap());
    let other = INSTEAD.captures(instead).is_some_and(|c| {
        let of = without_ending(&c[1]);
        // `แทนจะได้ดูสะอาดขึ้น` says why.
        let why = CLAUSE.iter().any(|w| of.starts_with(w));
        letters(of).len() > 2 && !why && !before[..change.start].contains(of)
    });
    if named && other && letters(&before[from..change.start]).len() > 5 {
        return true;
    }
    // As much as was said before may be said again.
    let again = &asked[..asked.len().min(old.len().max(4) + 4)];
    let count = |s: &str, kind| {
        let words = word_tokenize(s, true);
        words.iter().filter(|w| beside(w) == kind).count()
    };
    old.windows(2).skip(1).any(|w| {
        beside(&w[0]).is_some()
            && count(after, beside(&w[0])) < count(before, beside(&w[0]))
            // `ข้าวผัดกับไข่ดาว` is one order.
            && (alike || w[0] != "กับ")
            && again.iter().all(|word| beside(word) != beside(&w[0]))
            && !after.contains(&w.concat())
    })
}

/// `น้ำส้มสองขวด เปลี่ยนเป็นน้ำแอปเปิ้ล` without the two: `old` is what went.
fn lost_the_amount(old: &str, instead: &str, after: &str) -> bool {
    /// These count hours and money, which are changed for other things.
    const COUNTS: [&str; 6] = ["โมง", "ทุ่ม", "นาที", "น", "บาท", "เปอร์เซ็นต์"];
    let counted: Vec<_> = word_tokenize(old, true)
        .windows(2)
        .filter(|w| a_number(&w[0]) && !a_number(&w[1]) && letters(&w[1]).len() > 1)
        .filter(|w| !COUNTS.contains(&w[1].as_str()))
        .flat_map(|w| numbers(&w[0]))
        .collect();
    let written = numbers(after);
    // `ไหว้พระเก้าวัด เปลี่ยนใจ พาไปทะเล` is something else to do.
    let clause =
        (word_tokenize(instead, true).iter().take(4)).any(|w| ["ไป", "มา"].contains(&w.as_str()));
    !counted.is_empty()
        && !clause
        && amounts(beginning(instead)).0.iter().all(|n| n.is_empty())
        && counted.iter().all(|n| !written.contains(n))
}

/// `text` without the phrases polishing leaves out, where nothing is missing.
fn without_wordy(text: &str) -> String {
    static WORDY: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(
            concat!(
                r"{}|อ่า|ใน(?:ส่วน|เรื่อง)(?:ของ)?|ให้(?:หน่อย|ที)|(?:พี่|น้อง|คุณ)?เขา|(?:ก็)?คือ(?:ว่า)?|แบบ(?:ว่า|นี้|นั้น)?",
                r"|(?:ที่|เท่าที่|อย่างที่)(?:ผม|ฉัน|เรา|หนู)?(?:พูด|บอก|ว่า|คุย|จำได้|รู้กัน)\S*",
                r"|(?:อะไร)?(?:ประมาณ|ทำนอง)(?:ว่า|นี้|นั้น)|(?:นิด|แป๊บ|สักครู่)(?:หนึ่ง|นึง)?|รบกวน(?:หน่อย|ด้วย|ที)?",
                r"|เพราะฉะนั้น|จริงๆ|แล้วก็|ยังไง|แหละ|มั้ง|เนี่ย|โอเค|หน่อย|ด้วย|ครับ|ค่ะ|คะ|นะ",
                r"|(?i:\b(?:so|basically|well|ok|okay|at the moment|at least|in fact|in general|to be honest",
                r"|you know|i think|kind of|sort of|or something)\b)",
            ),
            HESITATES,
        ))
        .unwrap()
    });
    WORDY.replace_all(text, "").trim().to_owned()
}

/// `เจอกันที่สยามวันพุธ เอ้ย วันพฤหัส ตอนบ่าย` without the place or the hour: what went stands
/// beside the words that were changed.
fn lost_beside(before: &str, after: &str, edits: &[Edit], change: Range<usize>) -> bool {
    /// As much is more than a slip of the tongue, and as much right before the change may
    /// have been a part of what was taken back.
    const LONG: usize = 10;
    const LONGER: usize = 14;
    /// How far behind the change.
    const NEAR: usize = 60;
    static TITLE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:คุณ|พี่|น้อง|หมอ|ครู|อาจารย์|(?i:mr|mrs|ms|dr)\b)").unwrap());
    // Where the word still stands, nothing was changed.
    let took = |e: &Edit| e.gone.start < change.end && change.start < e.gone.end;
    if !edits.iter().any(took) {
        return false;
    }
    let first = &before[..change.start];
    let instead = without_opening(&before[change.end..]);
    // `แม่ทำแกงส้มก่อน เอ้ย แม่ทำไข่เจียวก่อน` says all of it anew.
    let begins = |s: &str| letters(s).into_iter().take(4).collect::<Vec<_>>();
    let start = match clause(first) {
        start if begins(&first[start..]) == begins(instead) => first.len(),
        start => start,
    };
    // And before the words that are like what was asked for: `to Anna at three, sorry, at four`.
    let like = same_thing(first, instead)
        .map(|(at, _)| at)
        .filter(|_| start < first.len());
    let later = &before[change.end..];
    let next = corrections(later)
        .into_iter()
        .map(|c| c.start)
        .find(|at| *at > 0);
    let near = later.char_indices().nth(NEAR).map_or(later.len(), |c| c.0);
    let end = change.end + next.unwrap_or(later.len()).min(near);
    // The day or the hour of what was said after it.
    let asked = before.len() - instead.len();
    if (edits.iter()).any(|e| {
        let gone = before.get(e.gone.start.max(asked)..e.gone.end.min(end));
        gone.is_some_and(|gone| {
            WHEN.iter().any(|when| {
                when.find_iter(gone).any(|m| !after.contains(m.as_str()))
                    && when.find_iter(after).count() == 0
            })
        })
    }) {
        return true;
    }
    let gone = edits.iter().filter_map(|e| {
        if took(e) {
            // Not what an earlier change took back.
            return like
                .filter(|_| e.new.is_empty())
                .filter(|at| e.gone.start < *at)
                .map(|at| e.gone.start..at)
                .filter(|gone| corrections(&before[gone.clone()]).is_empty());
        }
        // `ขอโทษครับ พี่หนุ่ยครับ`: what went is the wish, which stands elsewhere.
        let near = start <= e.gone.start && e.gone.end <= end && !e.gone.contains(&asked);
        (near && e.new.is_empty()).then(|| e.gone.clone())
    });
    gone.into_iter().any(|went| {
        let gone = before[went.clone()].trim();
        let content = without_wordy(gone);
        let words = word_tokenize(&content, true);
        let Some(word) = words.first() else {
            return false;
        };
        // As many as before: another was said for it, or it stands elsewhere.
        let fewer = |of: &dyn Fn(&str) -> bool| {
            let count = |s: &str| word_tokenize(s, true).iter().filter(|w| of(w)).count();
            count(after) < count(before)
        };
        let kind = beside(word);
        let named = words.len() > 1
            && (kind.is_some() && fewer(&|w| beside(w) == kind)
                || TITLE.is_match(&content) && fewer(&|w| TITLE.is_match(w)));
        // An amount, and not the first digits of the next.
        let (counted, written) = (numbers(&content), numbers(after));
        let rest = before[went.end..].trim_start_matches(',');
        let next = &rest[..word_ends(beginning(rest)).next().unwrap_or(0)];
        let before_it = went.start < change.start;
        let amount = !counted.is_empty()
            && !a_number(next)
            && !counted.iter().any(|n| written.contains(n))
            && !(before_it && amounts(beginning(instead)).0.iter().any(|n| !n.is_empty()));
        // `ไม่ใส่น้ำตาล`, and not `ไม่ต้อง`.
        let no = ["ไม่", "อย่า"].iter().any(|no| {
            let what = content.strip_prefix(no).unwrap_or("");
            letters(what).len() > 5
        });
        let long = match before_it && went.end == like.unwrap_or(0) {
            true => LONGER,
            false => LONG,
        };
        let lost = (named || amount || no || letters(&content).len() >= long)
            && times(after, without_ending(gone)) == 0
            && said(before, gone) < 2;
        lost || before_it && lost_the_time(before, after, went.start, change.clone())
    })
}

/// `word` is a number or a part of one, like `พัน`.
fn a_number(word: &str) -> bool {
    !numbers(word).is_empty() || ["ร้อย", "พัน", "หมื่น", "แสน", "ล้าน"].contains(&word)
}

/// Where the end of `first` begins like `instead`, with `วันพ` of `วันพฤหัส` or more, or where
/// it counts something as `instead` does, and how many characters are the same.
fn same_thing(first: &str, instead: &str) -> Option<(usize, usize)> {
    let same = |at: usize| {
        let both = first[at..].chars().zip(instead.chars());
        both.take_while(|(a, b)| a == b).count()
    };
    let begins = (first.char_indices().rev().take(20)).map(|(at, _)| (at, same(at)));
    let begins = begins.max_by_key(|b| (b.1, b.0)).filter(|b| b.1 > 2);
    // `500` of `1,500` is no amount, nor `ห้า` of `สิบห้า`: those begin where they begin.
    let head = &instead[..word_ends(instead).next()?];
    if !a_number(head) {
        return begins;
    }
    let words = word_tokenize(first, true);
    let last = words.iter().rposition(|w| a_number(w))?;
    let run = (0..=last)
        .rev()
        .take_while(|i| a_number(&words[*i]) || words[*i] == ",");
    let at = words[..run.last()?].iter().map(String::len).sum();
    Some((at, same(at)))
}

/// `The client wants a refund. Sorry, I forgot to tell you` without the refund: all that was said
/// before a word that is mostly polite. What is started over says some of it again.
fn lost_a_clause(before: &str, went: usize, change: Range<usize>) -> bool {
    const LONG: usize = 20;
    const AGAIN: usize = 8;
    static POLITE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:ขอโทษ|โทษที|หมายถึง|(?i:sorry|actually|i mean))").unwrap());
    let first = &before[..change.start];
    let instead = without_opening(&before[change.end..]);
    let gone = letters(first.get(went..).unwrap_or(""));
    let next: Vec<char> = letters(instead)
        .into_iter()
        .take(gone.len() + AGAIN)
        .collect();
    POLITE.is_match(&before[change.start..])
        && changes(&before[change.start..before.len() - instead.len()]).is_empty()
        && went <= clause(first)
        && gone.len() >= LONG
        && !next.windows(AGAIN).any(|w| gone.windows(AGAIN).any(|g| g == w))
        // `We should hire two. Actually, let's hire one.`
        && !(first[went..].split(|c: char| !c.is_ascii_alphabetic()))
            .any(|word| word.len() > 3 && instead.contains(word))
}

/// Where the last clause of `text` begins: after a space that is not beside an English word or a
/// number, or after a full stop.
fn clause(text: &str) -> usize {
    let spaces = text.trim_end().match_indices(' ');
    let mut begins = spaces.filter(|(at, _)| {
        let (last, next) = (text[..*at].chars().last(), text[at + 1..].chars().next());
        matches!(last, Some('.' | '?' | '!')) || !latin(last) && !latin(next)
    });
    begins.next_back().map_or(0, |(at, _)| at + 1)
}

/// `วันพุธ เอ้ย วันพฤหัส` came back as `วันพุธและวันพฤหัส`.
fn kept_both(before: &str, after: &str, change: Range<usize>) -> bool {
    static AND: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:[\s,.]|และ|กับ|หรือ|แล้วก็|and\b|or\b)*$").unwrap());
    let instead = without_opening(&before[change.end..]);
    let first = before[..change.start].trim_end();
    let Some((at, same)) = same_thing(first, instead) else {
        return false;
    };
    // As much as a name or an hour, and not `เรา` of the next sentence.
    let old = &first[at..];
    let mut ends = word_ends(instead);
    let head = &instead[..ends.next().unwrap_or(0)];
    // `พี่นกมาแล้ว เฮ้ย พี่หนุ่ยก็มาด้วย`: both are true.
    let too = beginning(instead);
    if letters(old).len() > 14
        || CLAUSE.contains(&head)
        || too.contains("ก็") && !too.contains("ก็ได้")
        || too.contains("ด้วย")
    {
        return false;
    }
    let new = instead.char_indices().nth(same + 2);
    let new = &instead[..new.map_or(instead.len(), |c| c.0)];
    after.match_indices(old).any(|(at, _)| {
        let rest = &after[at + old.len()..];
        rest.find(new).is_some_and(|to| AND.is_match(&rest[..to]))
    })
}

/// The day, and the hour.
static WHEN: LazyLock<[Regex; 2]> = LazyLock::new(|| {
    [
        concat!(
            r"วัน ?(?:อาทิตย์|ที่|นี้)|(?:วัน ?)?(?:จันทร์|อังคาร|พุธ|พฤหัส|ศุกร์|เสาร์)|พรุ่งนี้|มะรืน|เมื่อวาน",
            r"|(?:เช้า|บ่าย|เย็น|ค่ำ|คืน)นี้",
            r"|(?:อาทิตย์|สัปดาห์|เดือน|ปี)(?:นี้|หน้า|ก่อน|ที่แล้ว)",
            r"|(?i:\b(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|tomorrow|tonight)\b)",
        ),
        // `ตอนบ่ายสองโมงครึ่ง` is one hour.
        concat!(
            r"(?:บ่าย|ตอน(?:เช้า|สาย|เย็น|ค่ำ|ดึก))\S{0,12}?(?:โมง|ทุ่ม)|โมง|ทุ่ม|เที่ยง|\d:\d\d(?: ?น\.)?",
            r"|\d ?น\.|บ่าย|ตอน(?:เช้า|สาย|เย็น|ค่ำ|ดึก)|(?i:\d ?[ap]\.?m\b)",
        ),
    ]
    .map(|when| Regex::new(when).unwrap())
});

/// `ที่สยามตอนบ่ายสาม เปลี่ยนใจ เอาเป็นที่อโศก` without the hour, and no other was said. The same
/// for the day.
fn lost_the_time(before: &str, after: &str, went: usize, change: Range<usize>) -> bool {
    // `พรุ่งนี้เช้า` names the hour too, `ชาเย็น` does not.
    static PART: LazyLock<Regex> = LazyLock::new(|| Regex::new("เช้า|สาย|เย็น|ค่ำ|ดึก").unwrap());
    let (old, instead) = (
        &before[went..change.start],
        without_opening(&before[change.end..]),
    );
    let near = (instead.char_indices().nth(40)).map_or(instead, |c| &instead[..c.0]);
    WHEN.iter().enumerate().any(|(hour, when)| {
        let times = |s: &str| when.find_iter(s).count();
        when.find_iter(old).any(|m| !after.contains(m.as_str()))
            && times(near) == 0
            && (hour == 0 || !PART.is_match(near))
            && times(after) < times(before)
    })
}

/// What the speaker wants from `from` on, what follows it, and the edit that
/// took it out. `first` is what it was to change.
fn wish<'a>(
    before: &'a str,
    from: usize,
    first: &str,
    edits: &[Edit],
) -> Option<(&'a str, &'a str, Edit)> {
    static CUE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!("{TAKES_BACK}|{HESITATES}")).unwrap());
    // A second change beside the first, not instead of it.
    static BESIDE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"ส่วน|แล้ว(?:ก็|$|\s)|และ|กับ").unwrap());

    static POLITE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(?:[\s,.]|(?:ที)?(?:นะ)?(?:ครับ|คับ|ค่ะ|คะ)|ที\s|ด้วย)+").unwrap()
    });

    let from = before.len() - without_opening(&before[from..]).len();
    let edit = edits.iter().find_map(|e| {
        if e.gone.start <= from && from < e.gone.end {
            return Some(e.clone());
        }
        // `สีฟ้า แล้วก็เปลี่ยนเป็นสีแดง` without `ฟ้า … สี` is without `สีฟ้า …`. (`อันนี้ อันสีฟ้า`
        // says one thing in other words.)
        let kept = before.get(from..e.gone.start).filter(|k| !k.is_empty())?;
        let end = before[e.gone.clone()].strip_suffix(kept)?.len();
        let gone = from..e.gone.start + end;
        let two = before
            .get(gone.clone())
            .is_some_and(|gone| !changes(gone).is_empty());
        (e.new.is_empty() && two).then(|| Edit { gone, ..e.clone() })
    })?;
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
        let asks = (changes(beginning(&rest[cue.start()..])).first())
            .filter(|asks| asks.start == 0)
            .map(|asks| cue.start() + asks.end);
        let end = asks.unwrap_or(cue.end());
        let (said, later) = (&rest[..cue.start()], &rest[end..]);
        if said.is_empty() && asks.is_none() && cue.as_str().starts_with("ไม่") {
            continue; // `เปลี่ยนเป็นไม่เอาวาซาบิ`
        }
        if said.len() < wanted.len() {
            wanted = said;
        }
        let start = |s: &str| letters(s).into_iter().take(2).collect::<Vec<_>>();
        let instead = match cue.as_str() {
            _ if asks.is_some() => replaced(said),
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
            _ => !without_ending(beginning(later)).is_empty(),
        };
        if instead {
            return wish(before, from + end, first, edits);
        }
    }
    let (wanted, kept) = (without_ending(wanted), rest[gone.len()..].trim_start());
    let again = kept.starts_with(wanted) || kept.starts_with(CHANGE) && replaced(gone);
    (!letters(wanted).is_empty() && !again).then_some((wanted, kept, edit))
}

/// `text` without the words that only lead up to it: `เอ่อ ไม่ใช่สิ เอาเป็นนมโอ๊ต` is
/// `นมโอ๊ต`, `เดี๋ยวพรุ่งนี้` is `พรุ่งนี้`.
fn without_opening(text: &str) -> &str {
    static OPENING: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(
            r"^(?:[\s,.]|{HESITATES}|(?:นะ)?(?:ครับ|คับ|ค่ะ|คะ)\s|อ่า\s|แบบว่า|แบบ|อะไรนะ|ขอเป็น|เอาเป็น|เป็น|เอา)+"
        ))
        .unwrap()
    });
    let mut text = text;
    // More of them in a row are a recogniser that repeats itself.
    for _ in 0..10 {
        text = &text[OPENING.find(text).map_or(0, |m| m.end())..];
        let near = beginning(text);
        let mut word = corrections(near)
            .first()
            .filter(|c| c.start == 0)
            .map(|c| c.end);
        // `เดี๋ยวนี้` and `เดี๋ยวเดียว` say when.
        if !near.starts_with("เดี๋ยวนี้") && !near.starts_with("เดี๋ยวเดียว")
        {
            let others = ["ไม่ใช่", "ไม่สี่", "เดี๋ยว"];
            word = word.or_else(|| Some(others.iter().find(|w| near.starts_with(**w))?.len()));
        }
        match word {
            Some(end) => text = &text[end..],
            None => break,
        }
    }
    text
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
    let end = ends.find(|end| *end >= len).unwrap_or(text.len());
    // `1,500` is one word.
    let digits = |s: &str| {
        s.len()
            - s.trim_start_matches(|c: char| c.is_ascii_digit() || c == ',')
                .len()
    };
    match text[..end].ends_with(|c: char| c.is_ascii_digit()) {
        true => &text[..end + digits(&text[end..])],
        false => &text[..end],
    }
}

/// `text` without the words that only round it off: `วันศุกร์แทนนะคะ` is `วันศุกร์`.
fn without_ending(text: &str) -> &str {
    static ENDING: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(&format!(
            concat!(
                r"^(?:\W|{}|นะ|น่ะ|เนอะ|อะ|อ่ะ|ครับ|คับ|ค้าบ|ฮะ|ค่ะ|คะ|ค่า|จ้ะ|จ้า|ที|ด้วย|หน่อย|แทน|ดีกว่า|แล้ว|ละ|กัน|ก็|ได้|และ|กับ",
                r"|ไป|เลย|ไหม|มั้ย|เถอะ|ตามนี้|ตาม|นี้|ขอบคุณ|ขอโทษ|ว่า|คือ|แบบ|เอา|เป็น)+$",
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
    let alike = |one: &str, other: &str| {
        sound::sound_apart(one, other) <= 0.2 && sound::vowel_apart(one, other) < 0.35
    };
    // The words that count something.
    let number: Vec<bool> = ends
        .windows(2)
        .map(|w| !amounts(&text[w[0]..w[1]]).0.is_empty())
        .collect();
    let (mut i, mut found) = (0, 0);
    while i < ends.len() {
        let mut counts = false;
        let here = ends[i + 1..]
            .iter()
            .take(most)
            .zip(&number[i.min(number.len())..]);
        let here = here.into_iter().position(|(end, number)| {
            counts |= number;
            let words = &text[ends[i]..*end];
            // `ชาเย็น` is no hour where nothing is counted.
            if counted.is_empty() || !counts {
                return counted.is_empty() && !counts && alike(words, wanted);
            }
            let (count, said) = amounts(words);
            count.concat() == counted.concat() && alike(&said, &meant)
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
        let changes = changes(s);
        NO.find_iter(s)
            // `อย่าง` is another word, and `ไม่ใช่สิ` says no to what was said.
            .filter(|m| m.as_str() != "อย่า" || !s[m.end()..].starts_with('ง'))
            .filter(|m| changes.iter().all(|c| c.start != m.start()))
            .map(|m| m.range())
            .collect()
    };
    let said = says_no(before);
    if says_no(after).len() >= said.len() {
        return false;
    }
    let changes = corrections(before);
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
                // `ไม่ใส่น้ำตาล ไม่สิ หวานน้อย`: what was asked for stands there.
                let new = after[e.new.clone()].trim();
                let changed = letters(new).len() > 2
                    && (changes.iter())
                        .find(|c| no.end <= c.start)
                        .is_some_and(|c| without_opening(&before[c.end..]).starts_with(new));
                // And `ปลาทู ไม่ใช่ ปลานิล` went with what it asks for, or with what it takes back.
                // (`160 ไม่ใช่ 140` has a space there in any case.)
                let asks = (changes.iter()).any(|c| {
                    c.start == no.start
                        && (letters(&before[c.end.min(e.gone.end)..e.gone.end]).len() > 2
                            || letters(&before[e.gone.start.min(c.start)..c.start]).len() > 2
                                && !latin(before[c.end..].chars().next()))
                });
                cue(rest).is_none() && !again && !misheard && !changed && !asks
            })
    })
}

/// `เอาแบบมีหูหิ้ว ไม่ใช่แบบสะพายหลัง` came back as `เอาแบบสะพายหลัง`. With a space after it, or
/// after `เอ้ย`, the word takes back what was said before; like this it says what is not wanted.
fn wants_the_other(before: &str, after: &str) -> bool {
    static NOT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?:ไม่ใช่|ไม่เอา)(?P<what>[^\s,.]+(?:\s[A-Za-z\d]+)?)").unwrap()
    });
    static OPENED: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!(r"(?:{TAKES_BACK}|{HESITATES})[\s,.]*$")).unwrap());
    // How often it is said as something wanted.
    let wanted = |text: &str, what: &str| {
        let not = ["ไม่ใช่", "ไม่เอา"].map(|not| text.matches(&format!("{not}{what}")).count());
        text.matches(what).count() - not.iter().sum::<usize>()
    };
    NOT.captures_iter(before).any(|c| {
        let first = &before[..c.get(0).map_or(0, |m| m.start())];
        let what = without_ending(&c["what"]);
        letters(what).len() > 2
            && !what.starts_with("สิ")
            && !letters(first).is_empty()
            && !OPENED.is_match(first)
            && wanted(after, what) > wanted(before, what)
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
                r"\d(?:[.,:]\d)?|{}|เอ็ด|ยี่|ร้อย|พัน|หมื่น|แสน|ล้าน|จุด|ครึ่ง|โมง|ทุ่ม|นาฬิกา|บ่าย|เช้า|เย็น|ตี|เที่ยง|น\.",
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
    let changes = corrections(before);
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
            // `ให้คุณมานพดูแล ไม่สิ ให้คุณวรรณา`
            && !changes.iter().any(|c| before[c.end..].contains(&to))
    })
}

/// The answer does not sound like the draft: something was written about it.
/// Sounds are compared, not letters, because polishing writes English words in
/// Latin letters. Where words are taken back or counted, more of them go.
fn too_far(before: &str, after: &str, edits: &[Edit]) -> bool {
    let taken_back = TAKEN_BACK.is_match(before) || !corrections(before).is_empty();
    let most = if needs_tidying(before) || taken_back {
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
    let far =
        |before: &str| sound::sound_apart(&without_amounts(before), &without_amounts(after)) > most;
    changed as f64 > most * longer as f64
        && far(before)
        && without_taken_back(before, after).is_none_or(|before| far(&before))
}

/// The draft without what was taken back, as far as the answer left it out, and
/// without the words that say so: `ใช้ฟอนต์สารบัญตรงหัวข้อ เอ้ย ฟอนต์กนิษฐ์` is `ใช้ฟอนต์กนิษฐ์`.
fn without_taken_back(before: &str, after: &str) -> Option<String> {
    let edits = edits_from(before, after, true);
    let (mut kept, mut intact) = (before.to_owned(), before.len());
    for change in corrections(before).iter().rev() {
        let went = |e: &&Edit| e.gone.start < change.start && change.start < e.gone.end;
        // `เอ้ย ไม่ใช่` is two of them, and the last took both.
        let Some(edit) = edits.iter().find(went).filter(|_| change.end <= intact) else {
            continue;
        };
        // `ชาเขียว เปลี่ยนเป็นนมโอ๊ต` takes nothing back, `ฟอนต์สารบัญ เปลี่ยนเป็นฟอนต์กนิษฐ์` does.
        let asked = without_opening(&before[change.end..]);
        let word = &asked[..word_ends(asked).next().unwrap_or(0)];
        let alike = !word.is_empty() && before[..edit.gone.start].ends_with(word)
            || !numbers(word).is_empty()
                && !numbers(&before[edit.gone.start..change.start]).is_empty();
        if alike || !before[change.start..].starts_with(CHANGE) {
            kept.replace_range(edit.gone.start..change.end, "");
            intact = edit.gone.start;
        }
    }
    (kept.len() < before.len()).then_some(kept)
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
    fn what_was_not_taken_back_stays() {
        for (said, without, answer) in [
            // The hour, the day, the place, for whom, as what.
            (
                "เจอกันที่สยามตอนบ่ายสาม เปลี่ยนใจ เอาเป็นที่อโศก",
                "เจอกันที่อโศก",
                "เจอกันที่อโศกตอนบ่ายสาม",
            ),
            (
                "นัดส่งงานวันพุธตอนเช้า ไม่สิ วันพฤหัส",
                "นัดส่งงานวันพฤหัส",
                "นัดส่งงานวันพฤหัสตอนเช้า",
            ),
            (
                "ช่วยอัปโหลดวิดีโอขึ้น YouTube คืนนี้ I mean ขึ้น Facebook",
                "ช่วยอัปโหลดวิดีโอขึ้น Facebook",
                "ช่วยอัปโหลดวิดีโอขึ้น Facebook คืนนี้",
            ),
            (
                "เอาเอกสารไปให้คุณสมพรที่ชั้นเก้า เอ้ย คุณสมศรี",
                "เอาเอกสารไปให้คุณสมศรี",
                "เอาเอกสารไปให้คุณสมศรีที่ชั้นเก้า",
            ),
            (
                "ซื้อยาแก้ไอให้คุณปู่ ไม่ใช่ ยาแก้แพ้ เอาแบบไม่ง่วงนะ",
                "ซื้อยาแก้แพ้ เอาแบบไม่ง่วงนะ",
                "ซื้อยาแก้แพ้ให้คุณปู่ เอาแบบไม่ง่วงนะ",
            ),
            (
                "ใช้รูปถ่ายทีมงานเป็นภาพปก เปลี่ยนใจ เอาเป็นรูปสินค้าตัวใหม่",
                "ใช้รูปสินค้าตัวใหม่",
                "ใช้รูปสินค้าตัวใหม่เป็นภาพปก",
            ),
            (
                "ส่งของให้คุณย่าโดยรถไฟ เปลี่ยนใจ เอาเป็นเครื่องบิน",
                "ส่งเครื่องบิน",
                "ส่งของให้คุณย่าโดยเครื่องบิน",
            ),
        ] {
            assert!(other_words(said, without), "{said} -> {without}");
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
        for (said, answer) in [
            // Another place, hour or sentence was said for it.
            (
                "แฟ้มอยู่ในตู้หลังห้องบัญชี ไม่ใช่สิ อยู่ที่โต๊ะพี่อ้อย หยิบมาให้หน่อย",
                "แฟ้มอยู่ที่โต๊ะพี่อ้อย หยิบมาให้หน่อย",
            ),
            ("เริ่มงานตอนเที่ยงคืน เปลี่ยนใจ เอาเป็นพรุ่งนี้เช้า", "เริ่มงานพรุ่งนี้เช้า"),
            (
                "ผมว่าจะนั่งรถเมล์ไปดูของที่ห้าง ไม่ใช่สิ จะขับรถไปเองดีกว่า",
                "ผมว่าจะขับรถไปเองดีกว่า",
            ),
        ] {
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn a_correction_is_taken_whatever_word_begins_it() {
        for (said, lost, answer) in [
            ("ขอลาเต้ เอ้ย มอคค่า", "ขอลาเต้", "ขอมอคค่า"),
            ("ส่งให้พี่นก หมายถึงพี่หนุ่ย", "ส่งให้พี่นก", "ส่งให้พี่หนุ่ย"),
            ("ขอลาเต้เย็น แก้เป็นนมโอ๊ต", "ขอลาเต้เย็น", "ขอลาเต้เย็นนมโอ๊ต"),
            (
                "ค่าไฟ 1,200 ขอโทษครับ 1,500 บาท",
                "ค่าไฟ 1,200 บาท",
                "ค่าไฟ 1,500 บาท",
            ),
            ("ส่งก่อนวันพุธ ขอโทษครับ ภายในวันศุกร์", "ส่งก่อนวันพุธ", "ส่งภายในวันศุกร์"),
            (
                "ให้คุณมานพดูแล ไม่สิ ให้คุณวรรณาดูแลดีกว่า",
                "ให้คุณมานพดูแล",
                "ให้คุณวรรณาดูแลดีกว่า",
            ),
            ("จองโต๊ะชั้นสอง เอ้ย ไม่ใช่ ชั้นสี่", "จองโต๊ะชั้นสอง", "จองโต๊ะชั้นสี่"),
            (
                "Send it to John no wait send it to Mary",
                "Send it to John",
                "Send it to Mary",
            ),
            (
                "ห้องสามศูนย์สองแอร์เสีย ไม่ใช่สิ ห้องสามศูนย์ห้า",
                "ห้อง 302 แอร์เสีย",
                "ห้อง 305 แอร์เสีย",
            ),
            ("ขอชาไม่ใส่น้ำตาล ไม่สิ หวานน้อย", "ขอชาไม่ใส่น้ำตาล", "ขอชาหวานน้อย"),
            ("ส่งให้พี่หนุ่มที่บัญชี เอ้ย พี่หน่อย", "ส่งให้พี่หนุ่มที่บัญชี", "ส่งให้พี่หน่อยที่บัญชี"),
            ("ซื้อปลาทูสองเข่ง ไม่ใช่ ปลานิล", "ซื้อปลาทูสองเข่ง", "ซื้อปลานิลสองเข่ง"),
            (
                "ใช้ฟอนต์สารบัญตรงหัวข้อ ไม่สิ ฟอนต์กนิษฐ์",
                "ใช้ฟอนต์สารบัญ",
                "ใช้ฟอนต์กนิษฐ์ตรงหัวข้อ",
            ),
            // Two of these words in a row.
            (
                "เอายางเบอร์ 12 อุ๊ย ไม่ใช่สิ เบอร์ 14 มาเปลี่ยนให้ด้วย",
                "เอายางเบอร์ 12 มาเปลี่ยนให้ด้วย",
                "เอายางเบอร์ 14 มาเปลี่ยนให้ด้วย",
            ),
            (
                "ส่งให้พี่แดงที่คลังสินค้า เอ้ย เปลี่ยนใจ เอาเป็น พี่ดำ",
                "ส่งให้พี่แดงที่คลังสินค้า",
                "ส่งให้พี่ดำที่คลังสินค้า",
            ),
            (
                "ค่าของ 1,250 บาท เอ้ย 1,280 บาท",
                "ค่าของ 1,250 บาท",
                "ค่าของ 1,280 บาท",
            ),
            // `เดี๋ยว` may go.
            (
                "เย็นนี้ผมจะแวะไปเอากุญแจ เอ้ย เดี๋ยวพรุ่งนี้ผมจะแวะไปเอากุญแจ",
                "เย็นนี้ผมจะแวะไปเอากุญแจ",
                "พรุ่งนี้ผมจะแวะไปเอากุญแจ",
            ),
            (
                "ฝากของไว้กับยาม เปลี่ยนใจ เดี๋ยวฝากไว้กับร้านกาแฟดีกว่า",
                "ฝากของไว้กับยาม",
                "ฝากของไว้กับร้านกาแฟดีกว่า",
            ),
            (
                "ส่งใบลาให้พี่หนุ่มที่บัญชี เปลี่ยนเป็นพี่หน่อย",
                "ส่งใบลาให้พี่หนุ่มที่บัญชี",
                "ส่งใบลาให้พี่หน่อยที่บัญชี",
            ),
            (
                "เตรียมห้องประชุมใหญ่ไว้ด้วย เอ้ย ห้องประชุมเล็ก แล้วฝากเช็กเครื่องฉาย",
                "เตรียมห้องประชุมใหญ่ไว้ด้วย แล้วฝากเช็กเครื่องฉาย",
                "เตรียมห้องประชุมเล็กไว้ด้วย แล้วฝากเช็กเครื่องฉาย",
            ),
        ] {
            assert!(other_words(said, lost), "{said} -> {lost}");
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
        // These words correct nothing.
        for said in [
            "ช่วยร่างจดหมายไปขอโทษลูกค้าเรื่องของช้า",
            "ถ้าทำไม่ได้ก็เอาใหม่นะ",
            "ลูกค้าจะเปลี่ยนใจไหม",
        ] {
            assert!(!other_words(said, &format!("{said}ครับ")), "{said}");
        }
    }

    #[test]
    fn what_only_leads_up_to_a_wish() {
        for (text, wish) in [
            (" เอ่อ ไม่ใช่สิ เอาเป็นนมโอ๊ต", "นมโอ๊ต"),
            (" เดี๋ยวนะ เดี๋ยวพรุ่งนี้", "พรุ่งนี้"),
            // These are the wish.
            (" เดี๋ยวนี้เลย", "เดี๋ยวนี้เลย"),
            (" ไม่สิ้นสุด", "ไม่สิ้นสุด"),
        ] {
            assert_eq!(without_opening(text), wish);
        }
    }

    #[test]
    fn what_stands_beside_a_change_stays() {
        for (said, lost, answer) in [
            (
                "เจอกันที่ตลาดน้อยวันพุธ เอ้ย วันพฤหัส",
                "เจอกันวันพฤหัส",
                "เจอกันที่ตลาดน้อยวันพฤหัส",
            ),
            ("นัดคุณสมหญิงวันพุธ เอ้ย วันพฤหัส", "นัดวันพฤหัส", "นัดคุณสมหญิงวันพฤหัส"),
            (
                "ประชุมวันศุกร์บ่ายสอง เอ้ย บ่ายสาม",
                "ประชุมบ่ายสาม",
                "ประชุมวันศุกร์บ่าย 3",
            ),
            (
                "Send the report to Anna at three, sorry, at four",
                "Send the report at four",
                "Send the report to Anna at four",
            ),
            (
                "ใช้ฟอนต์สารบัญตรงหัวข้อ เปลี่ยนเป็นฟอนต์กนิษฐ์",
                "ใช้ฟอนต์กนิษฐ์",
                "ใช้ฟอนต์กนิษฐ์ตรงหัวข้อ",
            ),
            (
                "เรียกแท็กซี่ไปสนามบิน เปลี่ยนเป็นรถคันใหญ่ เพราะกระเป๋าเยอะ",
                "เรียกรถคันใหญ่ เพราะกระเป๋าเยอะ",
                "เรียกรถคันใหญ่ไปสนามบิน เพราะกระเป๋าเยอะ",
            ),
            // The first of two changes that begin alike.
            (
                "ไฟจะเปลี่ยนเป็นสีฟ้า แล้วก็เปลี่ยนเป็นสีแดงตอนแบตหมด",
                "ไฟจะเปลี่ยนเป็นสีแดงตอนแบตหมด",
                "ไฟจะเปลี่ยนเป็นสีฟ้า แล้วก็เปลี่ยนเป็นสีแดงตอนแบตหมด",
            ),
            // An amount, a condition, and what was said after the change.
            ("โอนสามพันให้แม่ เอ้ย ให้พ่อ", "โอนให้พ่อ", "โอน 3,000 ให้พ่อ"),
            (
                "สั่งชาดำสามแก้ว เปลี่ยนเป็นแก้วใหญ่",
                "สั่งชาดำแก้วใหญ่",
                "สั่งชาดำแก้วใหญ่สามแก้ว",
            ),
            (
                "ขอชาเย็นไม่ใส่น้ำตาลสองแก้ว เอ้ย สามแก้ว",
                "ขอชาเย็นสามแก้ว",
                "ขอชาเย็นไม่ใส่น้ำตาล 3 แก้ว",
            ),
            (
                "ถ้าฝนไม่ตกเจอกันสิบโมง เอ้ย สิบเอ็ดโมง",
                "เจอกันสิบเอ็ดโมง",
                "ถ้าฝนไม่ตกเจอกัน 11 โมง",
            ),
            (
                "นัดลูกค้าวันพุธ เอ้ย วันพฤหัส ที่ออฟฟิศบางนา ตอนบ่ายสามโมง",
                "นัดลูกค้าวันพฤหัส ที่ออฟฟิศบางนา",
                "นัดลูกค้าวันพฤหัสที่ office บางนา 15:00 น.",
            ),
            (
                "นัดลูกค้าวันพุธ เอ้ย วันพฤหัส ที่ออฟฟิศบางนา ตอนบ่ายสามโมง",
                "นัดลูกค้าวันพฤหัส ตอนบ่ายสามโมง",
                "นัดลูกค้าวันพฤหัสที่ office บางนา 15:00 น.",
            ),
            (
                "นัดประชุมกับทีมขาย เอ้ย ทีมบัญชี พรุ่งนี้สิบโมง",
                "นัดประชุมกับทีมบัญชี 10:00 น.",
                "นัดประชุมกับทีมบัญชีพรุ่งนี้ 10:00 น.",
            ),
            (
                "ฝากซื้อน้ำส้มสองขวด เปลี่ยนเป็นน้ำแอปเปิ้ล",
                "ฝากซื้อน้ำแอปเปิ้ล",
                "ฝากซื้อน้ำแอปเปิ้ลสองขวด",
            ),
            // What is changed was not named, and the dish stays.
            (
                "ขอก๋วยเตี๋ยวน้ำตก เปลี่ยนเป็นวุ้นเส้นแทนเส้นหมี่",
                "ขอวุ้นเส้นแทนเส้นหมี่",
                "ขอก๋วยเตี๋ยวน้ำตกวุ้นเส้นแทนเส้นหมี่",
            ),
            // A whole sentence before a polite word.
            (
                "The client wants a refund for the last order. Sorry, I forgot to tell you.",
                "I forgot to tell you.",
                "The client wants a refund for the last order. Sorry, I forgot to tell you.",
            ),
        ] {
            assert!(other_words(said, lost), "{said} -> {lost}");
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
        for (said, answer) in [
            // Another place, and something else to do.
            ("เจอกันที่ลานจอดรถห้าโมง ไม่ใช่สิ หน้าลิฟต์", "เจอกันหน้าลิฟต์ห้าโมง"),
            ("พรุ่งนี้ไปวิ่งที่สวนลุม เปลี่ยนใจ ไปว่ายน้ำดีกว่า", "พรุ่งนี้ไปว่ายน้ำดีกว่า"),
            (
                "เย็นนี้ทำแกงเขียวหวานกับไข่เจียว เปลี่ยนเป็นสุกี้แห้งดีกว่า",
                "เย็นนี้ทำสุกี้แห้งดีกว่า",
            ),
            ("ขอลาเต้สองแก้วครับ เปลี่ยนเป็นแก้วเดียว", "ขอลาเต้แก้วเดียวครับ"),
            // The same hour on the clock.
            ("นัดลูกค้าวันพุธบ่ายสองโมง เอ้ย วันพฤหัส", "นัดลูกค้าวันพฤหัส 14:00 น."),
            ("นัดที่ห้องใหญ่ ไม่ใช่ ห้องเล็ก พรุ่งนี้สิบโมง", "นัดที่ห้องเล็กพรุ่งนี้สิบโมง"),
            // Polite to the end.
            (
                "ส่งเอกสารให้พี่นกที่ชั้นสอง ขอโทษครับ พี่หนุ่ยครับ",
                "ส่งเอกสารให้พี่หนุ่ยที่ชั้นสองครับ",
            ),
            ("นัดที่ร้านเก่า ไม่ใช่ครับ ร้านใหม่ พรุ่งนี้เที่ยง", "นัดที่ร้านใหม่ พรุ่งนี้เที่ยง"),
            // Words that say little.
            ("งบตั้งไว้ห้าหมื่น ไม่สิ หกหมื่น อะไรประมาณนี้", "งบตั้งไว้ 60,000"),
            (
                "So basically the release is on Monday, I mean Tuesday, and we need testers",
                "The release is on Tuesday, and we need testers.",
            ),
            (
                "ในส่วนของงบประมาณเราใช้ห้าหมื่น เอ้ย หกหมื่น",
                "งบประมาณเราใช้ 60,000",
            ),
            (
                "ช่วยดูให้หน่อยว่าปุ่มนี้เปลี่ยนเป็นสีเขียวได้ไหม",
                "ช่วยดูว่าปุ่มนี้เปลี่ยนเป็นสีเขียวได้ไหม",
            ),
            // Both are true.
            ("พี่นกมาแล้ว เฮ้ย พี่หนุ่ยก็มาด้วย", "พี่นกมาแล้ว พี่หนุ่ยก็มาด้วย"),
        ] {
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn a_part_of_a_word_is_not_what_was_asked_for() {
        for (said, old, answer) in [
            ("ช่วยเปิดแอร์ เอ้ย ปิดแอร์", "ช่วยเปิดแอร์", "ช่วยปิดแอร์"),
            ("ช่วยปิดแอร์ เอ้ย เปิดแอร์", "ช่วยปิดแอร์", "ช่วยเปิดแอร์"),
            ("ปลดล็อกประตูรั้ว เอ้ย ล็อกประตูรั้ว", "ปลดล็อกประตูรั้ว", "ล็อกประตูรั้ว"),
            ("ลูกค้าไม่อนุมัติ เอ้ย อนุมัติ", "ลูกค้าไม่อนุมัติ", "ลูกค้าอนุมัติ"),
            (
                "ค่าของ 1,500 บาท เอ้ย 500 บาท",
                "ค่าของ 1,500 บาท",
                "ค่าของ 500 บาท",
            ),
            ("ลดสิบห้าเปอร์เซ็นต์ เอ้ย ห้าเปอร์เซ็นต์", "ลด 15%", "ลด 5%"),
            (
                "The budget is fifty, sorry, sixty thousand baht",
                "The budget is 50,000 baht",
                "The budget is 60,000 baht",
            ),
            // Both of them.
            ("นัดวันพุธ เอ้ย วันพฤหัส", "นัดวันพุธและวันพฤหัส", "นัดวันพฤหัส"),
            ("ส่งให้พี่นก เอ้ย พี่หนุ่ย", "ส่งให้พี่นก พี่หนุ่ย", "ส่งให้พี่หนุ่ย"),
            // What is wanted, in other words than were said.
            (
                "Order two pizzas, actually make it three",
                "Order two pizzas",
                "Order three pizzas",
            ),
            ("นัดบ่ายสอง เอ้ย ขอเลื่อนเป็นบ่ายสี่", "นัดบ่ายสอง", "นัดบ่ายสี่"),
            (
                "ขอข้าวมันไก่สองห่อ เอ้ย เพิ่มเป็นสามห่อ",
                "ขอข้าวมันไก่ 2 ห่อ",
                "ขอข้าวมันไก่ 3 ห่อ",
            ),
        ] {
            assert!(other_words(said, old), "{said} -> {old}");
            assert!(!other_words(said, answer), "{said} -> {answer}");
        }
    }

    #[test]
    fn the_same_word_a_hundred_times_is_soon_read() {
        let said = format!("จองโต๊ะ {}ชั้นสี่", "ไม่สิ ".repeat(200));
        other_words(&said, "จองโต๊ะชั้นสี่");
        without_the_request(&said, &said);
    }

    #[test]
    fn two_words_that_take_back_one_thing() {
        for said in [
            "จองโต๊ะชั้นสอง เอ้ย ไม่ใช่ ชั้นสี่",
            "จองโต๊ะชั้นสอง ไม่ใช่สิ เอ้ย ขอโทษครับ ไม่ใช่ ชั้นสี่",
        ] {
            let kept = without_taken_back(said, "จองโต๊ะชั้นสี่").unwrap();
            assert!(corrections(&kept).is_empty(), "{said} -> {kept}");
            assert!(
                kept.starts_with("จองโต๊ะ") && kept.ends_with("ชั้นสี่"),
                "{kept}"
            );
            // An answer to something else.
            other_words(said, "ขอข้าวผัดกุ้ง");
            without_taken_back(said, "ขอข้าวผัดกุ้ง");
        }
    }

    #[test]
    fn what_is_not_wanted_is_not_written() {
        let said = "เอาแบบที่มีหูหิ้วนะ ไม่ใช่แบบสะพายหลัง";
        assert!(other_words(said, "เอาแบบสะพายหลังนะ"));
        assert!(other_words(said, "เอาแบบสะพายหลังนะ ไม่ใช่แบบสะพายหลัง"));
        assert!(!other_words(said, said));
        assert!(other_words(
            "ห้อง 11 กับห้อง 12 ไม่ใช่ห้อง 13 ที่น้ำรั่ว",
            "ห้อง 13 ที่น้ำรั่ว"
        ));
        let said = "ขอไซส์ S นะคะ ไม่ใช่ไซส์ M ห่อของขวัญด้วย";
        assert!(other_words(said, "ขอไซส์ M นะคะ ห่อของขวัญด้วย"));
        assert!(other_words(said, "ขอไซส์ M นะคะ ไม่ใช่ไซส์ M ห่อของขวัญด้วย"));
        assert!(!other_words(said, "ขอไซส์ S นะคะ ไม่ใช่ไซส์ M\nห่อของขวัญด้วย"));
        assert!(other_words("มันไม่ใช่ แบบนั้น", "มันแบบนั้น"));
        assert!(!other_words("เจอกันบ่ายสอง เอ้ย ไม่ใช่บ่ายสาม", "เจอกันบ่ายสาม"));
    }

    #[test]
    fn what_was_asked_for_is_written_once() {
        for (said, answer, once) in [
            (
                "กินบุฟเฟต์วันศุกร์ เปลี่ยนใจ เอาเป็นหมูกระทะ ใกล้บ้านกว่า",
                "กินหมูกระทะวันศุกร์ เปลี่ยนใจ เอาเป็นหมูกระทะ ใกล้บ้านกว่า",
                Some("กินหมูกระทะวันศุกร์ ใกล้บ้านกว่า"),
            ),
            (
                "ขอเค้กช็อกโกแลตสองปอนด์ ไม่ใช่สิ เอาเป็นเค้กส้มดีกว่า",
                "ขอเค้กส้มสองปอนด์ ไม่ใช่สิ เอาเป็นเค้กส้มดีกว่า",
                Some("ขอเค้กส้มสองปอนด์"),
            ),
            (
                "แอร์ห้อง 412 น้ำหยด ไม่ใช่สิ ห้อง 415 ตามช่างให้ที",
                "แอร์ห้อง 415 น้ำหยด ไม่ใช่สิ ห้อง 415 ตามช่างให้ที",
                Some("แอร์ห้อง 415 น้ำหยด ตามช่างให้ที"),
            ),
            (
                "ค่าน้ำ 180 บาท ไม่ใช่สิ 190 บาท",
                "ค่าน้ำ 190 บาท ไม่ใช่สิ 190 บาท",
                Some("ค่าน้ำ 190 บาท"),
            ),
            // Days and dishes that sound alike.
            (
                "นัดหมอวันพุธ เอ้ย วันพฤหัส",
                "นัดหมอวันพฤหัส เอ้ย วันพฤหัส",
                Some("นัดหมอวันพฤหัส"),
            ),
            (
                "ขอข้าวผัดกุ้ง เปลี่ยนใจ เอาเป็นข้าวผัดปู",
                "ขอข้าวผัดปู เปลี่ยนใจ เอาเป็นข้าวผัดปู",
                Some("ขอข้าวผัดปู"),
            ),
            // Nothing was put in its place.
            (
                "กินบุฟเฟต์วันศุกร์ เปลี่ยนใจ เอาเป็นหมูกระทะ",
                "กินบุฟเฟต์วันศุกร์ เปลี่ยนใจเอาเป็นหมูกระทะ",
                None,
            ),
            (
                "จองห้องประชุมเล็ก เปลี่ยนเป็นห้องประชุมใหญ่ได้ไหมครับ",
                "จองห้องประชุมใหญ่ เปลี่ยนเป็นห้องประชุมใหญ่ได้ไหมครับ",
                Some("จองห้องประชุมใหญ่ ได้ไหมครับ"),
            ),
            // The speaker said it twice, and the answer spells it another way.
            (
                "ราคาหนึ่งพันห้าร้อยบาท หมายถึงหนึ่งพันห้าร้อยบาทต่อคน",
                "ราคา 1,500 บาท หมายถึง 1,500 บาทต่อคน",
                None,
            ),
            (
                "รับเฉพาะไฟล์พีดีเอฟนะ ถ้าส่งไฟล์เวิร์ดมาให้เปลี่ยนเป็นไฟล์พีดีเอฟนะครับ",
                "รับเฉพาะไฟล์ PDF นะ ถ้าส่งไฟล์ Word มาให้เปลี่ยนเป็นไฟล์ PDF นะครับ",
                None,
            ),
            (
                "ขอลาเต้หนึ่งแก้ว เปลี่ยนเป็นนมโอ๊ต ขอชาเขียวหวานน้อย เปลี่ยนเป็นนมโอ๊ตนะคะ",
                "ขอ latte หนึ่งแก้ว เปลี่ยนเป็นนม oat ขอชาเขียวหวานน้อย เปลี่ยนเป็นนม oat นะคะ",
                None,
            ),
            (
                "สีแดงหมายถึงหยุด สีแดงหมายถึงหยุดนะ",
                "สีแดงหมายถึงหยุด สีแดงหมายถึงหยุดนะ",
                None,
            ),
        ] {
            assert_eq!(without_the_request(said, answer).as_deref(), once, "{said}");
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
