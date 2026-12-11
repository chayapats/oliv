//! The plain decode's words with what only the punctuated decode of the same
//! audio has ([`crate::Transcript::dictation`]).
//!
//! - Where the speaker paused ([`with_pauses`]). Decoded with punctuation
//!   and capitals, the model leaves a space or a mark between Thai phrases,
//!   at a pause or around a hesitation (`เอ่อ`). The plain decode runs Thai
//!   together. OLIV's text rules read those gaps: a filler is removed only
//!   when it stands alone, and a word said twice across a gap is a speaker
//!   starting over.
//! - Acronyms ([`with_acronyms`]). The plain decode writes every English
//!   word in small letters, `cpu` for `CPU`.
//! - Names with a capital inside them ([`with_names`]): `my sql` or `mysql`
//!   for `MySQL`.

/// Thai letters each side of a gap that must be the same in both decodes.
const BESIDE: usize = 3;
/// How far from where a gap is expected its place is looked for, in letters.
const REACH: usize = 48;

fn is_thai(c: char) -> bool {
    ('\u{0E00}'..='\u{0E7F}').contains(&c)
}

/// `plain` with the capitals of each word `punctuated` wrote in capitals
/// alone, two letters or more (`CPU`, `FBI`, `SQL`): the same word in
/// `plain` is written that way. Other capitals (`Server`, a sentence's
/// first word) are not brought over. Nothing else of `plain` changes.
pub fn with_acronyms(plain: &str, punctuated: &str) -> String {
    let acronyms: Vec<&str> = latin_words(punctuated)
        .into_iter()
        .map(|(a, b)| &punctuated[a..b])
        .filter(|w| acronym(w))
        .collect();
    if acronyms.is_empty() {
        return plain.to_string();
    }
    let mut out = String::with_capacity(plain.len());
    let mut at = 0;
    for (a, b) in latin_words(plain) {
        let word = &plain[a..b];
        if let Some(acronym) = acronyms.iter().find(|w| w.eq_ignore_ascii_case(word)) {
            out.push_str(&plain[at..a]);
            out.push_str(acronym);
            at = b;
        }
    }
    out.push_str(&plain[at..]);
    out
}

/// How many plain words in a row one name may have been written as
/// (`postgre sql`).
const NAME_WORDS: usize = 3;

/// Whether a word has a capital straight after a small letter: a name such
/// as `MySQL`, `GitHub` or `iPhone`, written the way only its owner writes it.
fn mixed_case(word: &str) -> bool {
    word.as_bytes()
        .windows(2)
        .any(|p| p[0].is_ascii_lowercase() && p[1].is_ascii_uppercase())
}

/// Whether a word is an acronym: two letters or more, all capitals (`CPU`).
fn acronym(word: &str) -> bool {
    word.chars().filter(char::is_ascii_alphabetic).count() >= 2
        && !word.chars().any(|c| c.is_ascii_lowercase())
}

/// `plain` with the spelling of each name `punctuated` wrote with a capital
/// inside it (`MySQL`, `GitHub`, `iPhone`) or as an acronym, where `plain`
/// has the same letters in other capitals, as one word (`mysql`) or as a few
/// words in a row with only spaces between them (`my sql`, `git hub`). The
/// plain decode writes every English word in small letters and sometimes
/// splits a name it does not know. Nothing else of `plain` changes.
pub fn with_names(plain: &str, punctuated: &str) -> String {
    let names: Vec<&str> = latin_words(punctuated)
        .into_iter()
        .map(|(a, b)| &punctuated[a..b])
        .filter(|w| mixed_case(w) || acronym(w))
        .collect();
    if names.is_empty() {
        return plain.to_string();
    }
    let words = latin_words(plain);
    let mut out = String::with_capacity(plain.len());
    let mut at = 0;
    let mut i = 0;
    while i < words.len() {
        let found = (1..=NAME_WORDS.min(words.len() - i)).rev().find_map(|n| {
            let run = &words[i..i + n];
            if !run
                .windows(2)
                .all(|p| plain[p[0].1..p[1].0].bytes().all(|c| c == b' '))
            {
                return None;
            }
            let letters: String = run.iter().map(|&(a, b)| &plain[a..b]).collect();
            names
                .iter()
                .find(|name| name.eq_ignore_ascii_case(&letters))
                .map(|name| (n, *name))
        });
        match found {
            Some((n, name)) => {
                out.push_str(&plain[at..words[i].0]);
                out.push_str(name);
                at = words[i + n - 1].1;
                i += n;
            }
            None => i += 1,
        }
    }
    out.push_str(&plain[at..]);
    out
}

/// Where each English word is, as byte ranges: a Latin letter, then Latin
/// letters and digits.
fn latin_words(text: &str) -> Vec<(usize, usize)> {
    let mut words = Vec::new();
    let mut start = None;
    for (at, c) in text.char_indices().chain([(text.len(), ' ')]) {
        match start {
            Some(a) if !c.is_ascii_alphanumeric() => {
                words.push((a, at));
                start = None;
            }
            None if c.is_ascii_alphabetic() => start = Some(at),
            _ => {}
        }
    }
    words
}

/// Whether a transcript is English alone: Latin letters and no Thai ones.
/// Such a dictation is typed with the punctuated decode's capitals and stops
/// ([`crate::Transcript::dictation`]).
pub fn english_alone(text: &str) -> bool {
    text.chars().any(|c| c.is_ascii_alphabetic()) && !text.chars().any(is_thai)
}

/// What is compared: letters (Thai vowel and tone marks too) and digits,
/// capitals as small letters.
fn letter(c: char) -> Option<char> {
    (is_thai(c) || c.is_alphanumeric()).then(|| c.to_ascii_lowercase())
}

/// `plain` with a space wherever `punctuated` has a gap (spaces or marks)
/// between two Thai letters and the same Thai letters stand on both sides
/// of that place in `plain`. Nothing else of `plain` changes.
pub fn with_pauses(plain: &str, punctuated: &str) -> String {
    // the punctuated decode's letters, and the gaps before them
    let mut marked: Vec<char> = Vec::new();
    let mut gaps: Vec<usize> = Vec::new();
    let mut open = false;
    for c in punctuated.chars() {
        match letter(c) {
            Some(l) => {
                if open && is_thai(l) && marked.last().is_some_and(|p| is_thai(*p)) {
                    gaps.push(marked.len());
                }
                open = false;
                marked.push(l);
            }
            None => open = true,
        }
    }
    if gaps.is_empty() {
        return plain.to_string();
    }
    // the plain decode's letters, each with the byte where it starts and
    // whether something other than a letter already stands before it
    let mut letters: Vec<(char, usize, bool)> = Vec::new();
    let mut open = false;
    for (at, c) in plain.char_indices() {
        match letter(c) {
            Some(l) => {
                letters.push((l, at, open));
                open = false;
            }
            None => open = true,
        }
    }
    let mut breaks: Vec<usize> = Vec::new();
    let mut from = 0usize;
    // how far the plain letters run ahead of the punctuated ones so far
    let mut ahead = 0isize;
    for gap in gaps {
        let before = &marked[gap.saturating_sub(BESIDE)..gap];
        let after = &marked[gap..(gap + BESIDE).min(marked.len())];
        if !before.iter().chain(after).all(|c| is_thai(*c)) {
            continue;
        }
        let expected = gap as isize + ahead;
        let lo = (expected - REACH as isize).max((from + before.len()) as isize);
        let hi = (expected + REACH as isize).min(letters.len() as isize - after.len() as isize);
        let fits = |q: usize| {
            letters[q - before.len()..q]
                .iter()
                .map(|l| l.0)
                .eq(before.iter().copied())
                && letters[q..q + after.len()]
                    .iter()
                    .map(|l| l.0)
                    .eq(after.iter().copied())
        };
        let found = (lo..=hi)
            .filter(|q| *q >= before.len() as isize)
            .map(|q| q as usize)
            .filter(|q| fits(*q))
            .min_by_key(|q| (*q as isize - expected).abs());
        if let Some(q) = found {
            if !letters[q].2 {
                breaks.push(letters[q].1);
            }
            from = q;
            ahead = q as isize - gap as isize;
        }
    }
    let mut out = String::with_capacity(plain.len() + breaks.len());
    let mut at = 0;
    for b in breaks {
        out.push_str(&plain[at..b]);
        out.push(' ');
        at = b;
    }
    out.push_str(&plain[at..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_plain_words_get_the_other_decodes_pauses() {
        assert_eq!(
            with_pauses(
                "เอ่อคือเราน่าจะย้ายงานไปพรุ่งนี้พรุ่งนี้เช้าดีกว่าครับ",
                "เอ่อ คือเราน่าจะย้ายงานไปพรุ่งนี้ พรุ่งนี้เช้าดีกว่าครับ",
            ),
            "เอ่อ คือเราน่าจะย้ายงานไปพรุ่งนี้ พรุ่งนี้เช้าดีกว่าครับ"
        );
    }

    #[test]
    fn the_words_stay_the_plain_decodes() {
        // other English, other capitals, a mark: only the Thai gap comes over
        assert_eq!(
            with_pauses(
                "ฝากเช็ก log ของ deploy เมื่อคืนหน่อยครับว่าทำไม cache ไม่ถูกล้าง",
                "ฝากเช็ก Log ของ Deploy เมื่อคืนหน่อยครับ ว่าทำไม Cash ไม่ถูกล้าง.",
            ),
            "ฝากเช็ก log ของ deploy เมื่อคืนหน่อยครับ ว่าทำไม cache ไม่ถูกล้าง"
        );
    }

    #[test]
    fn a_gap_whose_words_differ_is_left_out() {
        assert_eq!(
            with_pauses(
                "โทรหาพี่ต้นเออโทษทีโทรหาพี่ตาลแทน",
                "โทรหาพี่ต้อม เอ่อโทษที โทรหาพี่ตาลแทน"
            ),
            "โทรหาพี่ต้นเออโทษที โทรหาพี่ตาลแทน"
        );
    }

    #[test]
    fn a_phrase_said_twice_gets_each_gap_in_its_place() {
        assert_eq!(
            with_pauses(
                "เราต้องเราต้องส่งงานเราต้องส่งงานก่อนเที่ยง",
                "เราต้อง เราต้องส่งงาน เราต้องส่งงานก่อนเที่ยง",
            ),
            "เราต้อง เราต้องส่งงาน เราต้องส่งงานก่อนเที่ยง"
        );
    }

    #[test]
    fn nothing_to_bring_over_changes_nothing() {
        let plain = "please send the draft by friday";
        assert_eq!(
            with_pauses(plain, "Please send the draft by Friday."),
            plain
        );
        assert_eq!(with_pauses("ไว้คุยกันใหม่", ""), "ไว้คุยกันใหม่");
        assert_eq!(with_pauses("", "ไว้คุย กันใหม่"), "");
        assert_eq!(with_pauses("ไว้คุย กันใหม่", "ไว้คุย กันใหม่"), "ไว้คุย กันใหม่");
    }

    #[test]
    fn acronyms_keep_their_capitals() {
        assert_eq!(
            with_acronyms(
                "ตอนนี้ cpu ของ server สูงมาก ต้องดู api4 ด้วย",
                "ตอนนี้ CPU ของ Server สูงมาก ต้องดู API4 ด้วย",
            ),
            "ตอนนี้ CPU ของ server สูงมาก ต้องดู API4 ด้วย"
        );
        // a word only the punctuated decode wrote is not added
        assert_eq!(with_acronyms("ส่งไฟล์ให้หน่อย", "ส่ง PDF ให้หน่อย"), "ส่งไฟล์ให้หน่อย");
        // one letter in capitals is not an acronym
        assert_eq!(with_acronyms("แผน a กับ b", "แผน A กับ B"), "แผน a กับ b");
        // a number before it is not part of the word
        assert_eq!(with_acronyms("ไฟล์ 4kb", "ไฟล์ 4KB"), "ไฟล์ 4KB");
    }

    #[test]
    fn a_name_with_a_capital_inside_keeps_its_spelling() {
        // split into words, or one word in small letters
        assert_eq!(
            with_names(
                "เปิด git hub ก่อนนะ แล้วลง postgre sql บน iphone",
                "เปิด GitHub ก่อนนะ แล้วลง PostgreSQL บน iPhone",
            ),
            "เปิด GitHub ก่อนนะ แล้วลง PostgreSQL บน iPhone"
        );
        // half done by an acronym already
        assert_eq!(
            with_names("ต่อ my SQL ไม่ได้", "ต่อ MySQL ไม่ได้"),
            "ต่อ MySQL ไม่ได้"
        );
        // an acronym the plain decode split
        assert_eq!(with_names("ส่งเป็น p d f", "ส่งเป็น PDF"), "ส่งเป็น PDF");
    }

    #[test]
    fn only_names_and_their_own_letters_come_over() {
        // a capital only at the start is not brought over
        assert_eq!(
            with_names("ฝาก server กับ facebook", "ฝาก Server กับ Facebook"),
            "ฝาก server กับ facebook"
        );
        // other letters: the plain words stay
        assert_eq!(
            with_names("ใช้ my sequel ได้", "ใช้ MySQL ได้"),
            "ใช้ my sequel ได้"
        );
        // something other than a space between the words
        assert_eq!(
            with_names("ลง git, hub แล้ว", "ลง GitHub แล้ว"),
            "ลง git, hub แล้ว"
        );
        // a word only the punctuated decode wrote is not added
        assert_eq!(with_names("ดูในมือถือ", "ดูใน iPhone"), "ดูในมือถือ");
        assert_eq!(with_names("", "iPhone"), "");
    }

    #[test]
    fn english_alone_is_latin_letters_without_thai() {
        assert!(english_alone("Please send the draft by Friday."));
        assert!(!english_alone("ส่ง draft ภายในวันศุกร์"));
        assert!(!english_alone("ไว้คุยกันใหม่"));
        assert!(!english_alone("15.30"));
        assert!(!english_alone(""));
    }
}
