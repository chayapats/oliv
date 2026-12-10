//! How words sound to a Thai ear, to tell whether Thai letters and an
//! English word are the same word: `พูลรีเควส` and `pull request` are,
//! `ลูกค้า` and `customer` are not.
//!
//! A word is reduced to its consonant sounds, one letter each, the way Thai
//! says them; vowels are left out. English spelling does not settle every
//! sound, so a word has a few readings and the closest pair decides.

use crate::phonetic::norm_dist;
use crate::pyu::is_thai;

fn chars(text: &str) -> usize {
    text.chars().count()
}

/// Lowercase, without whitespace: what is compared when two spellings are
/// asked whether they are the same letters.
fn letters(text: &str) -> String {
    text.chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

/// The consonants of an English word as a Thai speaker says them, one letter
/// a sound: `b` and `p` are one, `d` and `t`, `g` and `k`, `v` and `w`; `ch`,
/// `sh` and `j` are `C`. Vowels are left out, and so is an `r` that no vowel
/// follows (`server` is `sw`). `r` and `l` are told apart here and taken as
/// one when sounds are compared ([`sound_apart`]).
///
/// English spelling does not settle every sound, so a word has a few
/// readings: `soft_g` reads `g` before `e`/`i` as `j` (`Gemma`), `hard_ch`
/// reads `ch` as `k` (`epoch`), and `short` drops the last consonant of a
/// final cluster, which Thai does not say (`test` is `เทส`, `lint` is `ลิน`).
fn english_sounds(word: &str, soft_g: bool, hard_ch: bool, short: bool) -> String {
    let lower: String = word
        .chars()
        .flat_map(char::to_lowercase)
        .filter(char::is_ascii_lowercase)
        .collect();
    let mut text = lower.clone();
    for (from, to) in [
        ("tion", "Cn"),
        ("sion", "Cn"),
        ("ssio", "Co"),
        ("ssu", "Cu"),
        ("ture", "Cr"),
        ("sch", "sk"),
        ("tch", "C"),
        ("ph", "f"),
        ("ch", if hard_ch { "k" } else { "C" }),
        ("sh", "C"),
        ("th", "t"),
        ("ck", "k"),
        ("qu", "kw"),
        ("wh", "w"),
        ("gh", ""),
        ("gn", "n"),
        ("x", "ks"),
    ] {
        text = text.replace(from, to);
    }
    let letters: Vec<char> = text.chars().collect();
    let vowel = |c: Option<&char>| c.is_some_and(|c| "aeiouy".contains(*c));
    let mut sounds: Vec<char> = Vec::new();
    for (i, &c) in letters.iter().enumerate() {
        let next = letters.get(i + 1);
        let sound = match c {
            // `user`, `unit`: the letter's own name.
            'u' if i == 0 && !vowel(next) && vowel(letters.get(2)) => 'y',
            'a' | 'e' | 'i' | 'o' | 'u' => continue,
            'y' if i > 0 => continue,
            'c' if next.is_some_and(|n| "eiy".contains(*n)) => 's',
            'c' | 'q' | 'k' => 'k',
            'g' if next.is_some_and(|n| "eiy".contains(*n))
                && (soft_g
                    || (next == Some(&'e') && matches!(letters.get(i + 2), None | Some('n')))) =>
            {
                'C'
            }
            'g' => 'k',
            'j' => 'C',
            'z' => 's',
            'v' => 'w',
            'b' => 'p',
            'd' => 't',
            'r' if !vowel(next) => continue,
            'h' if i > 0 && !vowel(letters.get(i - 1)) => continue,
            other => other,
        };
        if sounds.last() != Some(&sound) {
            sounds.push(sound);
        }
    }
    let cluster = {
        let tail: Vec<char> = lower.chars().rev().take(2).collect();
        tail.len() == 2 && tail.iter().all(|c| !"aeiouy".contains(*c))
    };
    if short && cluster && sounds.len() >= 2 {
        sounds.pop();
    }
    sounds.into_iter().collect()
}

/// The same for Thai script. A consonant under `์` is not said in Thai, but
/// the English word often has it (`ไทม์`, `เช็กเอาต์`): `silent` leaves it out.
fn thai_sounds(text: &str, silent: bool) -> String {
    let letters: Vec<char> = text.chars().collect();
    let mut out = String::new();
    let mut i = 0;
    while i < letters.len() {
        let c = letters[i];
        let marked = (i + 1..letters.len().min(i + 3))
            .take_while(|&k| k == i + 1 || matches!(letters[k - 1], '\u{0e31}'..='\u{0e3a}'))
            .any(|k| letters[k] == '\u{0e4c}');
        i += 1;
        if marked && silent {
            continue;
        }
        let sound = match c {
            'ก' | 'ข' | 'ฃ' | 'ค' | 'ฅ' | 'ฆ' => "k",
            'ง' => "nk",
            'จ' | 'ฉ' | 'ช' | 'ฌ' => "C",
            'ซ' | 'ศ' | 'ษ' | 'ส' => "s",
            'ญ' | 'ย' => "y",
            'ด' | 'ฎ' | 'ต' | 'ฏ' | 'ถ' | 'ท' | 'ธ' | 'ฐ' | 'ฑ' | 'ฒ' => "t",
            'น' | 'ณ' => "n",
            'บ' | 'ป' | 'ผ' | 'พ' | 'ภ' => "p",
            'ฝ' | 'ฟ' => "f",
            'ม' => "m",
            'ร' => "r",
            'ล' | 'ฬ' => "l",
            'ว' => "w",
            'ห' | 'ฮ' => "h",
            // The vowel `ำ` ends in the sound of `ม`.
            'ำ' => "m",
            _ => continue,
        };
        for s in sound.chars() {
            // `ฟเว` is how Thai writes a `v`.
            if s == 'w' && out.ends_with('f') {
                out.pop();
            }
            if !out.ends_with(s) {
                out.push(s);
            }
        }
    }
    out
}

/// A word spelt out in capitals, as its letters are said: `CPU` is `ซีพียู`.
fn spelt_sounds(word: &str) -> Option<String> {
    let spelt = (1..=5).contains(&chars(word)) && word.chars().all(|c| c.is_ascii_uppercase());
    spelt.then(|| {
        let mut out = String::new();
        for c in word.chars() {
            let name = match c {
                'B' | 'P' => "p",
                'C' | 'S' => "s",
                'D' | 'T' => "t",
                'F' => "f",
                'G' | 'H' | 'J' => "C",
                'K' => "k",
                'L' => "l",
                'M' => "m",
                'N' => "n",
                'Q' => "kw",
                'U' => "y",
                'V' => "w",
                'W' => "tply",
                'X' => "k",
                'Y' => "wy",
                'Z' => "st",
                _ => "",
            };
            for s in name.chars() {
                if !out.ends_with(s) {
                    out.push(s);
                }
            }
        }
        out
    })
}

/// One reading of how words sound: Thai and Latin stretches each read their
/// own way. `reading` picks among the readings (see [`english_sounds`]).
/// `whole`: the words are all there is, so the last sound is a word's end.
fn sound(words: &str, reading: u8, whole: bool) -> String {
    let mut out = String::new();
    let mut run = String::new();
    let mut thai = false;
    for c in words.chars().chain([' ']) {
        let this = is_thai(c);
        if (this != thai || c == ' ') && !run.is_empty() {
            let part = if thai {
                thai_sounds(&run, reading & 8 == 0)
            } else {
                match spelt_sounds(&run).filter(|_| reading & 16 == 0) {
                    Some(spelt) => spelt,
                    None => {
                        english_sounds(&run, reading & 1 != 0, reading & 2 != 0, reading & 4 != 0)
                    }
                }
            };
            for s in part.chars() {
                if !out.ends_with(s) {
                    out.push(s);
                }
            }
            run.clear();
        }
        if c != ' ' {
            run.push(c);
            thai = this;
        }
    }
    // At the end of a word Thai says `s`, `ch` and `t` alike.
    if whole && out.ends_with(['C', 's']) {
        out.pop();
        if !out.ends_with('t') {
            out.push('t');
        }
    }
    out
}

/// Every reading of how words sound.
fn sounds(words: &str) -> Vec<String> {
    readings(words, true)
}

fn readings(words: &str, whole: bool) -> Vec<String> {
    // The readings differ in how Latin is read (bits 1, 2, 4, 16) and in how
    // Thai is (bit 8): text without one of the two has fewer.
    let thai = words.chars().any(is_thai);
    let latin = words.chars().any(|c| c.is_ascii_alphabetic());
    let mut all: Vec<String> = Vec::new();
    for reading in 0..32u8 {
        if (!thai && reading & 8 != 0) || (!latin && reading & 0b1_0111 != 0) {
            continue;
        }
        let one = sound(words, reading, whole);
        if !one.is_empty() && !all.contains(&one) {
            all.push(one);
        }
    }
    all
}

/// `r` and `l` as one sound, the way they are mostly said.
fn r_as_l(sound: &str) -> String {
    let mut out = String::new();
    for c in sound.chars().map(|c| if c == 'r' { 'l' } else { c }) {
        if !out.ends_with(c) {
            out.push(c);
        }
    }
    out
}

/// Words with how they sound worked out once, to compare with many others.
pub struct Heard {
    text: String,
    letters: String,
    /// Every reading, `r` and `l` told apart, and with the two as one.
    fine: Vec<String>,
    coarse: Vec<String>,
}

impl Heard {
    pub fn new(words: &str) -> Self {
        let fine = sounds(words);
        let mut coarse: Vec<String> = Vec::new();
        for one in fine.iter().map(|s| r_as_l(s)) {
            if !coarse.contains(&one) {
                coarse.push(one);
            }
        }
        Heard {
            text: words.to_string(),
            letters: letters(words),
            fine,
            coarse,
        }
    }

    /// How far the sound of these words is from the other's: 0 the same, 1
    /// nothing alike. `fine` tells `r` from `l`, which settles which of two
    /// words a term is when both sound like it (`รัน` and `ลิ้น` for `lint`).
    pub fn apart(&self, other: &Heard, fine: bool) -> f64 {
        if self.letters == other.letters
            || spells(&self.text, &other.text)
            || spells(&other.text, &self.text)
        {
            return 0.0;
        }
        let (ours, theirs) = if fine {
            (&self.fine, &other.fine)
        } else {
            (&self.coarse, &other.coarse)
        };
        let mut closest: f64 = 1.0;
        for ours in ours {
            let mine = chars(ours);
            for term in theirs {
                let (long, short) = (mine.max(chars(term)), mine.min(chars(term)));
                // No closer than the difference in length makes them.
                if short < 2 || (long - short) as f64 / long as f64 >= closest {
                    continue;
                }
                let mut far = norm_dist(ours, term);
                // A short sound decides little: two letters must be the same
                // two, three may differ in one that is not the first.
                let same_start = ours.chars().next() == term.chars().next();
                if far > 0.0 && (long <= 2 || (long == 3 && !same_start)) {
                    far = 1.0;
                }
                closest = closest.min(far);
            }
        }
        closest
    }
}

/// How far the sound of `said` is from the term's: 0 the same, 1 nothing alike.
pub fn sound_apart(said: &str, term: &str) -> f64 {
    apart(said, term, false)
}

/// [`sound_apart`]; `fine`: see [`Heard::apart`].
pub fn apart(said: &str, term: &str, fine: bool) -> f64 {
    Heard::new(said).apart(&Heard::new(term), fine)
}

/// The names of the English letters as Thai writes them; of names that begin
/// alike the longer first.
const LETTER_NAMES: [(&str, char); 37] = [
    ("ดับเบิลยู", 'W'),
    ("ดับเบิ้ลยู", 'W'),
    ("ดับบลิว", 'W'),
    ("เอ็กซ์", 'X'),
    ("เอกซ์", 'X'),
    ("เอ็ก", 'X'),
    ("อาร์", 'R'),
    ("เอ็ม", 'M'),
    ("เอ็น", 'N'),
    ("เอ็ฟ", 'F'),
    ("เอฟ", 'F'),
    ("เอ็ช", 'H'),
    ("เอช", 'H'),
    ("เฮช", 'H'),
    ("เอ็ส", 'S'),
    ("เอส", 'S'),
    ("แอล", 'L'),
    ("แซด", 'Z'),
    ("เซ็ด", 'Z'),
    ("วาย", 'Y'),
    ("คิว", 'Q'),
    ("เอ", 'A'),
    ("บี", 'B'),
    ("ซี", 'C'),
    ("ดี", 'D'),
    ("อี", 'E'),
    ("จี", 'G'),
    ("ไอ", 'I'),
    ("เจ", 'J'),
    ("เค", 'K'),
    ("โอ", 'O'),
    ("พี", 'P'),
    ("ที", 'T'),
    ("ยู", 'U'),
    ("วี", 'V'),
    ("อา", 'R'),
    ("เอม", 'M'),
];

/// Thai that spells a word out letter by letter (`เอพีไอ`): its letters.
fn spelt_out(thai: &str) -> Option<String> {
    fn rest(text: &str, out: &mut String) -> bool {
        if text.is_empty() {
            return !out.is_empty();
        }
        for (name, letter) in LETTER_NAMES {
            if let Some(after) = text.strip_prefix(name) {
                out.push(letter);
                if rest(after, out) {
                    return true;
                }
                out.pop();
            }
        }
        false
    }
    let text: String = thai
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .collect();
    let mut out = String::new();
    (text.chars().all(is_thai) && rest(&text, &mut out)).then_some(out)
}

/// Whether `thai` spells the letters of `latin` out: `เอไอ` and `AI`, which
/// have no consonant to compare. `ซี` names both `C` and `Z`.
fn spells(thai: &str, latin: &str) -> bool {
    let word = latin.trim();
    let short = (2..=6).contains(&chars(word)) && word.chars().all(|c| c.is_ascii_alphabetic());
    let fold = |text: &str| text.to_ascii_uppercase().replace('Z', "C");
    short && spelt_out(thai.trim()).is_some_and(|spelt| fold(&spelt) == fold(word))
}

/// Whether two spellings are one word by sound, for scoring a loanword that
/// may be written in either script: [`sound_apart`] within `most`, or, for a
/// word of one consonant, which that cannot tell, the same consonant (`แอป`
/// and `app`).
pub fn same_word(one: &str, other: &str, most: f64) -> bool {
    if sound_apart(one, other) <= most {
        return true;
    }
    let single = |word: &str| -> Vec<String> {
        sounds(word)
            .iter()
            .map(|s| r_as_l(s))
            .filter(|s| chars(s) == 1)
            .collect()
    };
    let theirs = single(other);
    single(one).iter().any(|s| theirs.contains(s))
}

/// The fewest changes that turn `word` into some stretch of `text`.
fn within(word: &[char], text: &[char]) -> usize {
    let mut row = vec![0usize; text.len() + 1];
    for (i, w) in word.iter().enumerate() {
        let mut next = vec![i + 1; text.len() + 1];
        for (j, t) in text.iter().enumerate() {
            next[j + 1] = (row[j] + usize::from(w != t))
                .min(row[j + 1] + 1)
                .min(next[j] + 1);
        }
        row = next;
    }
    row.into_iter().min().unwrap_or(word.len())
}

/// How far apart a whole stretch of Thai and the Latin written for it may
/// sound before the Latin is a translation.
const TRANSLATED_FROM: f64 = 0.65;

/// Whether Latin written in place of Thai speech translates it, instead of
/// writing the same words in English letters: a word of the Latin is nowhere
/// in the sound of the Thai (`ลูกค้า` and `customer`), or the two sound far
/// apart as wholes. Sounds too short to tell by are not called a translation.
pub fn translated(thai: &str, latin: &str) -> bool {
    // With `r` and `l` as one; `whole`: see [`sound`].
    let merged = |words: &str, whole: bool| -> Vec<Vec<char>> {
        let mut all: Vec<Vec<char>> = Vec::new();
        for one in readings(words, whole)
            .iter()
            .map(|s| r_as_l(s).chars().collect())
        {
            if !all.contains(&one) {
                all.push(one);
            }
        }
        all
    };
    if spells(thai, latin) {
        return false;
    }
    let said = merged(thai, true);
    if said.iter().all(|s| s.len() < 2) {
        return false;
    }
    // A word is looked for inside the Thai, where its end is no word's end.
    let inside: Vec<Vec<char>> = merged(thai, false)
        .into_iter()
        .chain(said.clone())
        .collect();
    let already = thai.to_lowercase();
    for word in latin
        .split(|c: char| !c.is_ascii_alphabetic())
        .filter(|w| !w.is_empty() && !already.contains(&w.to_lowercase()))
    {
        // The reading of the word that comes closest to a stretch of the Thai.
        let of_word: Vec<Vec<char>> = merged(word, false)
            .into_iter()
            .chain(merged(word, true))
            .collect();
        if of_word.iter().any(|r| r.len() < 2) {
            // Some reading of it is too short to tell by.
            continue;
        }
        let closest = of_word
            .iter()
            .flat_map(|r| {
                inside
                    .iter()
                    .map(move |t| (within(r, t) as f64 / r.len() as f64, r.len()))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0));
        // Half of a longer word missing is enough; a word of two sounds
        // must miss both, and one of three two.
        if let Some((miss, sounds)) = closest
            && ((sounds >= 4 && miss >= 0.5)
                || (sounds == 3 && miss > 0.5)
                || (sounds == 2 && miss >= 1.0))
        {
            return true;
        }
    }
    let written = merged(latin, true);
    let whole = said
        .iter()
        .filter(|s| s.len() >= 2)
        .flat_map(|s| written.iter().filter(|w| w.len() >= 2).map(move |w| (s, w)))
        .map(|(s, w)| {
            let (s, w): (String, String) = (s.iter().collect(), w.iter().collect());
            norm_dist(&s, &w)
        })
        .min_by(f64::total_cmp);
    whole.is_some_and(|far| far >= TRANSLATED_FROM)
}

// How words sound with their vowels. The consonants above tell `ทุกคืน`
// from `token` by nothing at all; their vowels (u, ue against o, e) do.

/// A Thai vowel sound, one bit each: an English spelling may stand for
/// several (`o` is `โ`, `อ` or `ะ`).
const A: u16 = 1;
const I: u16 = 1 << 1;
const UE: u16 = 1 << 2;
const U: u16 = 1 << 3;
const E: u16 = 1 << 4;
const AE: u16 = 1 << 5;
const O: u16 = 1 << 6;
const OR: u16 = 1 << 7;
const OE: u16 = 1 << 8;
const IA: u16 = 1 << 9;
const UEA: u16 = 1 << 10;
const UA: u16 = 1 << 11;
const AI: u16 = 1 << 12;
const AO: u16 = 1 << 13;

/// One sound: a consonant (as in [`thai_sounds`]) or a vowel.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Sym {
    C(char),
    V(u16),
}

fn push_consonants(out: &mut Vec<Sym>, sound: &str) {
    for s in sound.chars() {
        // `ฟเว` is how Thai writes a `v`.
        if s == 'w' && out.last() == Some(&Sym::C('f')) {
            out.pop();
        }
        if out.last() != Some(&Sym::C(s)) {
            out.push(Sym::C(s));
        }
    }
}

fn thai_consonant(c: char) -> Option<&'static str> {
    Some(match c {
        'ก' | 'ข' | 'ฃ' | 'ค' | 'ฅ' | 'ฆ' => "k",
        'ง' => "nk",
        'จ' | 'ฉ' | 'ช' | 'ฌ' => "C",
        'ซ' | 'ศ' | 'ษ' | 'ส' => "s",
        'ญ' | 'ย' => "y",
        'ด' | 'ฎ' | 'ต' | 'ฏ' | 'ถ' | 'ท' | 'ธ' | 'ฐ' | 'ฑ' | 'ฒ' => "t",
        'น' | 'ณ' => "n",
        'บ' | 'ป' | 'ผ' | 'พ' | 'ภ' => "p",
        'ฝ' | 'ฟ' => "f",
        'ม' => "m",
        'ร' => "r",
        'ล' | 'ฬ' => "l",
        'ว' => "w",
        'ห' | 'ฮ' => "h",
        _ => return None,
    })
}

fn is_consonant(c: char) -> bool {
    ('ก'..='ฮ').contains(&c)
}

/// A vowel written before its consonant.
fn is_lead(c: char) -> bool {
    matches!(c, 'เ' | 'แ' | 'โ' | 'ใ' | 'ไ')
}

/// A vowel written after, over or under its consonant.
fn is_mark(c: char) -> bool {
    matches!(c, 'ะ' | 'ั' | 'า' | 'ำ' | 'ิ' | 'ี' | 'ึ' | 'ื' | 'ุ' | 'ู' | '็')
}

/// The first consonant of a two-consonant start (`กร`, `ปล`, `ทร`).
fn leads_cluster(c: char) -> bool {
    "กขคตปพผบดฟสทซ".contains(c)
}

fn second_of_cluster(c: char) -> bool {
    matches!(c, 'ร' | 'ล' | 'ว')
}

/// The letters of one Thai word that are said: tone marks dropped, and a
/// consonant under `์` dropped too when `silent` (with a vowel on it), or
/// kept without its vowel.
fn said_letters(word: &str, silent: bool) -> Vec<char> {
    let mut t: Vec<char> = word.chars().collect();
    let mut k = 0;
    while k < t.len() {
        if t[k] != '\u{0e4c}' {
            k += 1;
            continue;
        }
        let mut from = k;
        if from > 0 && matches!(t[from - 1], 'ิ' | 'ุ') {
            from -= 1;
        }
        if silent && from > 0 && is_consonant(t[from - 1]) {
            from -= 1;
        }
        t.drain(from..=k);
        k = from;
    }
    t.retain(|&c| is_consonant(c) || is_lead(c) || is_mark(c) || c == 'ฤ');
    t
}

/// Consonants and vowels of a Thai word in the order they are said.
fn thai_word_symbols(t: &[char], out: &mut Vec<Sym>) {
    // The syllable has its vowel and no final consonant yet.
    let mut open = false;
    let mut i = 0;
    let at = |k: usize| t.get(k).copied();
    let marked = |k: usize| at(k).is_some_and(is_mark);
    while i < t.len() {
        let c = t[i];
        if c == 'ฤ' {
            push_consonants(out, "r");
            out.push(Sym::V(UE));
            open = true;
            i += 1;
            continue;
        }
        if is_lead(c) {
            let Some(c1) = at(i + 1).filter(|c| is_consonant(*c)) else {
                i += 1;
                continue;
            };
            let mut j = i + 2;
            let mut onset = vec![c1];
            if let Some(c2) = at(j).filter(|c| is_consonant(*c)) {
                let silent_lead = matches!(c1, 'ห' | 'อ') && "งญนมยรลว".contains(c2);
                let cluster = leads_cluster(c1) && second_of_cluster(c2);
                let tail = at(j + 1);
                // `เวลา`: the `ล` starts a syllable of its own.
                let own = tail.is_some_and(|t| matches!(t, 'า' | 'ะ'));
                if (silent_lead || cluster) && !own && tail.is_some() {
                    if silent_lead {
                        onset = vec![c2];
                    } else {
                        onset.push(c2);
                    }
                    j += 1;
                }
            }
            let vowel = match c {
                'เ' => match (at(j), at(j + 1)) {
                    (Some('ี'), Some('ย')) => {
                        j += 2;
                        IA
                    }
                    (Some('ื'), Some('อ')) => {
                        j += 2;
                        UEA
                    }
                    (Some('ิ'), _) => {
                        j += 1;
                        OE
                    }
                    (Some('็' | 'ะ'), _) => {
                        j += 1;
                        E
                    }
                    (Some('า'), Some('ะ')) => {
                        j += 2;
                        OR
                    }
                    (Some('า'), _) => {
                        j += 1;
                        AO
                    }
                    (Some('อ'), next) if !next.is_some_and(is_mark) => {
                        j += 1;
                        OE
                    }
                    // `เลย`: the `ย` ends it.
                    (Some('ย'), next) if !next.is_some_and(is_mark) => OE,
                    _ => E,
                },
                'แ' => {
                    if matches!(at(j), Some('็' | 'ะ')) {
                        j += 1;
                    }
                    AE
                }
                'โ' => {
                    if at(j) == Some('ะ') {
                        j += 1;
                    }
                    O
                }
                _ => AI,
            };
            for c in onset {
                if c != 'อ' {
                    push_consonants(out, thai_consonant(c).unwrap_or(""));
                }
            }
            out.push(Sym::V(vowel));
            open = true;
            i = j;
            continue;
        }
        if !is_consonant(c) {
            i += 1;
            continue;
        }
        if marked(i + 1) {
            // A consonant with its vowel.
            let mut j = i + 2;
            let vowel = match t[i + 1] {
                'ั' if at(j) == Some('ว') && !marked(j + 1) => {
                    j += 1;
                    UA
                }
                'ั' if at(j) == Some('ย') && !marked(j + 1) => {
                    j += 1;
                    AI
                }
                'ั' | 'ะ' | 'ำ' => A,
                'ิ' | 'ี' => I,
                'ึ' => UE,
                'ื' => {
                    if at(j) == Some('อ') && !marked(j + 1) {
                        j += 1;
                    }
                    UE
                }
                'ุ' | 'ู' => U,
                '็' => {
                    if at(j) == Some('อ') && !marked(j + 1) {
                        j += 1;
                    }
                    OR
                }
                'า' if at(j) == Some('ย') && !marked(j + 1) => {
                    j += 1;
                    AI
                }
                'า' if at(j) == Some('ว') && !marked(j + 1) => {
                    j += 1;
                    AO
                }
                _ => A,
            };
            if c != 'อ' {
                push_consonants(out, thai_consonant(c).unwrap_or(""));
            }
            out.push(Sym::V(vowel));
            if t[i + 1] == 'ำ' {
                push_consonants(out, "m");
            }
            open = !matches!(t[i + 1], 'ะ' | 'ำ');
            i = j;
            continue;
        }
        if open {
            // The consonant that ends a syllable; a final `ย` or `ว` is the
            // end of the vowel (`เลย`, `คิว`), as English spells it.
            match (c, out.last_mut()) {
                ('ย', Some(Sym::V(v))) => *v |= I,
                ('ว', Some(Sym::V(v))) => *v |= U,
                _ => push_consonants(out, thai_consonant(c).unwrap_or("")),
            }
            open = false;
            i += 1;
            continue;
        }
        // A consonant with no vowel written: which one is said?
        let n = at(i + 1);
        let sound = thai_consonant(c).unwrap_or("");
        match n {
            Some('อ') if !marked(i + 2) => {
                push_consonants(out, sound);
                out.push(Sym::V(OR));
                open = true;
                i += 2;
            }
            Some('ว') if !marked(i + 2) && i + 2 < t.len() => {
                push_consonants(out, sound);
                out.push(Sym::V(UA));
                open = true;
                i += 2;
            }
            Some(n) if is_consonant(n) => {
                if (c == 'ห' && "งญนมยรลว".contains(n)) || (c == 'อ' && n == 'ย')
                {
                    // `หมู`, `อยู่`: the first letter is not said.
                } else if leads_cluster(c) && second_of_cluster(n) && i + 2 < t.len() {
                    push_consonants(out, sound);
                } else if marked(i + 2)
                    || at(i + 2).is_some_and(is_lead)
                    || (at(i + 2) == Some('อ') && !marked(i + 3))
                    || (leads_cluster(n)
                        && at(i + 2).is_some_and(second_of_cluster)
                        && marked(i + 3))
                {
                    // `สบาย`, `สปริง`: a short `a` before the next syllable.
                    push_consonants(out, sound);
                    out.push(Sym::V(A));
                } else {
                    // `คน`: an `o` between the two.
                    push_consonants(out, sound);
                    out.push(Sym::V(O));
                    push_consonants(out, thai_consonant(n).unwrap_or(""));
                    i += 1;
                }
                i += 1;
            }
            Some(n) if is_lead(n) => {
                push_consonants(out, sound);
                out.push(Sym::V(A));
                i += 1;
            }
            _ => {
                push_consonants(out, sound);
                i += 1;
            }
        }
    }
}

fn thai_symbols(text: &str, silent: bool) -> Vec<Sym> {
    let mut out = Vec::new();
    for word in text.split(|c: char| !is_thai(c)).filter(|w| !w.is_empty()) {
        thai_word_symbols(&said_letters(word, silent), &mut out);
    }
    out
}

/// The Thai vowels an English spelling may stand for.
fn english_vowel(group: &str, r_after: bool, magic: bool) -> u16 {
    if r_after && group.len() > 1 {
        // `board`, `hour`, `learn`, `pair`.
        return match group.chars().last() {
            Some('a' | 'o' | 'u') if group.contains('o') => OR,
            Some('a') => A | E | AE,
            _ => OE | E,
        };
    }
    match group {
        "a" if r_after => A,
        "a" if magic => E | AE,
        "a" => A | AE,
        "e" if r_after => OE | A | E,
        "e" if magic => I,
        "e" => E | I,
        "i" | "y" if r_after => OE,
        "i" if magic => AI,
        "i" | "y" => I | AI,
        "o" if r_after => OR,
        "o" if magic => O,
        "o" => OR | O | A,
        "u" if r_after => OE,
        "u" if magic => U,
        "u" => A | U,
        "ai" | "ay" | "ei" | "ey" => E | AI,
        "au" | "aw" => OR | A,
        "ea" | "ee" | "ie" => I | E,
        "eu" | "ew" | "oo" | "w" => U,
        "ou" | "ow" => AO | A | O,
        "oa" => O,
        "oi" | "oy" => OR | O,
        "ue" | "ui" => U | I,
        "ia" => IA | I | A,
        "io" => IA | O,
        "ua" => UA | A,
        // `tion`, `sion`: ชั่น; `ture`: เจอร์.
        "1" => A,
        "2" => OE | U,
        // Several vowels in a row (`timeout`): any letter or known pair.
        other => {
            let letters: Vec<char> = other.chars().collect();
            let singles = letters.iter().fold(0, |all, c| {
                all | english_vowel(&c.to_string(), false, false)
            });
            letters.windows(2).fold(singles, |all, pair| {
                let pair: String = pair.iter().collect();
                match pair.as_str() {
                    "ai" | "ay" | "ei" | "ey" | "au" | "aw" | "ea" | "ee" | "ie" | "eu" | "ew"
                    | "oo" | "ou" | "ow" | "oa" | "oi" | "oy" | "ue" | "ui" | "ia" | "io"
                    | "ua" => all | english_vowel(&pair, false, false),
                    _ => all,
                }
            })
        }
    }
}

/// [`english_sounds`] with the vowels.
fn english_symbols(word: &str, soft_g: bool, hard_ch: bool, short: bool) -> Vec<Sym> {
    let lower: String = word
        .chars()
        .flat_map(char::to_lowercase)
        .filter(char::is_ascii_lowercase)
        .collect();
    let mut text = lower.clone();
    for (from, to) in [
        ("tion", "C1n"),
        ("sion", "C1n"),
        ("ssio", "Co"),
        ("ssu", "Cu"),
        ("ture", "C2r"),
        ("sch", "sk"),
        ("tch", "C"),
        ("ph", "f"),
        ("ch", if hard_ch { "k" } else { "C" }),
        ("sh", "C"),
        ("th", "t"),
        ("ck", "k"),
        ("qu", "kw"),
        ("wh", "w"),
        ("gh", ""),
        ("gn", "n"),
        ("x", "ks"),
    ] {
        text = text.replace(from, to);
    }
    let letters: Vec<char> = text.chars().collect();
    // `k` may be past the end (`is_vowel(i + 1)` after a word's last letter).
    let is_vowel = |k: usize| -> bool {
        let before = k > 0 && letters.get(k - 1).is_some_and(|p| "aeiou".contains(*p));
        let vowel_next = letters.get(k + 1).is_some_and(|n| "aeiou".contains(*n));
        letters.get(k).is_some_and(|c| {
            "aeiou12".contains(*c)
                || (*c == 'y' && k > 0 && !vowel_next)
                // `review`, `show`: a `w` that ends the vowel.
                || (*c == 'w' && before && !vowel_next)
        })
    };
    let vowel_letter = |c: Option<&char>| c.is_some_and(|c| "aeiouy".contains(*c));
    let mut out: Vec<Sym> = Vec::new();
    let mut i = 0;
    let mut vowels_before = false;
    while i < letters.len() {
        if is_vowel(i) {
            let start = i;
            while is_vowel(i) {
                i += 1;
            }
            let group: String = letters[start..i].iter().collect();
            let end = letters.len();
            // A final `e` after a consonant is not said (`make`, `base`).
            let silent_e = group == "e"
                && vowels_before
                && start > 0
                && !is_vowel(start - 1)
                && (i == end || (i + 1 == end && matches!(letters[i], 's' | 'd')));
            if silent_e {
                continue;
            }
            let r_after = letters.get(i) == Some(&'r') && !is_vowel(i + 1);
            let magic = group.len() == 1
                && i + 1 < end
                && !is_vowel(i)
                && letters[i + 1] == 'e'
                && (i + 2 == end || (i + 3 == end && matches!(letters[i + 2], 's' | 'd')));
            // `agent`, `data`: an `a` that ends its syllable may be said เอ.
            let open = group.len() == 1 && i + 1 < end && !is_vowel(i) && is_vowel(i + 1);
            // `install`, `small`: ออ.
            let all = group == "a" && letters.get(i) == Some(&'l') && !is_vowel(i + 1);
            // `user`, `unit`: the letter's own name.
            if start == 0 && group == "u" && !r_after && is_vowel(i + 1) {
                push_consonants(&mut out, "y");
                out.push(Sym::V(U));
            } else {
                let mut vowel = english_vowel(&group, r_after, magic);
                if group == "a" && open {
                    vowel |= E;
                }
                if all {
                    vowel |= OR;
                }
                out.push(Sym::V(vowel));
            }
            vowels_before = true;
            continue;
        }
        let c = letters[i];
        let next = letters.get(i + 1);
        let sound = match c {
            'c' if next.is_some_and(|n| "eiy".contains(*n)) => Some('s'),
            'c' | 'q' | 'k' => Some('k'),
            'g' if next.is_some_and(|n| "eiy".contains(*n))
                && (soft_g
                    || (next == Some(&'e') && matches!(letters.get(i + 2), None | Some('n')))) =>
            {
                Some('C')
            }
            'g' => Some('k'),
            'j' => Some('C'),
            'z' => Some('s'),
            'v' => Some('w'),
            'b' => Some('p'),
            'd' => Some('t'),
            'r' if !vowel_letter(next) => None,
            'h' if i > 0 && !vowel_letter(letters.get(i - 1)) => None,
            '1' | '2' => None,
            other => Some(other),
        };
        if let Some(s) = sound
            && out.last() != Some(&Sym::C(s))
        {
            out.push(Sym::C(s));
        }
        i += 1;
    }
    let cluster = {
        let tail: Vec<char> = lower.chars().rev().take(2).collect();
        tail.len() == 2 && tail.iter().all(|c| !"aeiouy".contains(*c))
    };
    let consonants = out.iter().filter(|s| matches!(s, Sym::C(_))).count();
    if short && cluster && consonants >= 2 && matches!(out.last(), Some(Sym::C(_))) {
        out.pop();
    }
    out
}

/// A word spelt out in capitals, as its letters are said, with their vowels.
fn spelt_symbols(word: &str) -> Option<Vec<Sym>> {
    let spelt = (1..=5).contains(&chars(word)) && word.chars().all(|c| c.is_ascii_uppercase());
    spelt.then(|| {
        let mut out = Vec::new();
        for c in word.chars() {
            let name: &[Sym] = match c {
                'A' => &[Sym::V(E)],
                'B' => &[Sym::C('p'), Sym::V(I)],
                'C' => &[Sym::C('s'), Sym::V(I)],
                'D' => &[Sym::C('t'), Sym::V(I)],
                'E' => &[Sym::V(I)],
                'F' => &[Sym::V(E), Sym::C('f')],
                'G' => &[Sym::C('C'), Sym::V(I)],
                'H' => &[Sym::V(E), Sym::C('C')],
                'I' => &[Sym::V(AI)],
                'J' => &[Sym::C('C'), Sym::V(E)],
                'K' => &[Sym::C('k'), Sym::V(E)],
                'L' => &[Sym::V(AE), Sym::C('l')],
                'M' => &[Sym::V(E), Sym::C('m')],
                'N' => &[Sym::V(E), Sym::C('n')],
                'O' => &[Sym::V(O)],
                'P' => &[Sym::C('p'), Sym::V(I)],
                'Q' => &[Sym::C('k'), Sym::V(I), Sym::C('w')],
                'R' => &[Sym::V(A), Sym::C('r')],
                'S' => &[Sym::V(E), Sym::C('s')],
                'T' => &[Sym::C('t'), Sym::V(I)],
                'U' => &[Sym::C('y'), Sym::V(U)],
                'V' => &[Sym::C('w'), Sym::V(I)],
                'W' => &[
                    Sym::C('t'),
                    Sym::V(A),
                    Sym::C('p'),
                    Sym::V(OE),
                    Sym::C('l'),
                    Sym::C('y'),
                    Sym::V(U),
                ],
                'X' => &[Sym::V(E), Sym::C('k'), Sym::C('s')],
                'Y' => &[Sym::C('w'), Sym::V(AI)],
                'Z' => &[Sym::C('s'), Sym::V(AE), Sym::C('t')],
                _ => &[],
            };
            for s in name {
                if !(matches!(s, Sym::C(_)) && out.last() == Some(s)) {
                    out.push(*s);
                }
            }
        }
        out
    })
}

/// One reading of how words sound, with vowels (see [`sound`]).
fn vowel_sound(words: &str, reading: u8, whole: bool) -> Vec<Sym> {
    let mut out: Vec<Sym> = Vec::new();
    let mut run = String::new();
    let mut thai = false;
    for c in words.chars().chain([' ']) {
        let this = is_thai(c);
        if (this != thai || c == ' ') && !run.is_empty() {
            let part = if thai {
                thai_symbols(&run, reading & 8 == 0)
            } else {
                match spelt_symbols(&run).filter(|_| reading & 16 == 0) {
                    Some(spelt) => spelt,
                    None => {
                        english_symbols(&run, reading & 1 != 0, reading & 2 != 0, reading & 4 != 0)
                    }
                }
            };
            for s in part {
                if !(matches!(s, Sym::C(_)) && out.last() == Some(&s)) {
                    out.push(s);
                }
            }
            run.clear();
        }
        if c != ' ' {
            run.push(c);
            thai = this;
        }
    }
    if whole
        && let Some(Sym::C(last)) = out.last().copied()
        && matches!(last, 'C' | 's')
    {
        out.pop();
        if out.last() != Some(&Sym::C('t')) {
            out.push(Sym::C('t'));
        }
    }
    out
}

fn vowel_readings(words: &str) -> Vec<Vec<Sym>> {
    let thai = words.chars().any(is_thai);
    let latin = words.chars().any(|c| c.is_ascii_alphabetic());
    let mut all: Vec<Vec<Sym>> = Vec::new();
    for reading in 0..32u8 {
        if (!thai && reading & 8 != 0) || (!latin && reading & 0b1_0111 != 0) {
            continue;
        }
        let one: Vec<Sym> = vowel_sound(words, reading, true)
            .into_iter()
            .map(|s| if s == Sym::C('r') { Sym::C('l') } else { s })
            .collect();
        if !one.is_empty() && !all.contains(&one) {
            all.push(one);
        }
    }
    all
}

/// Changes that turn one reading into the other, over the longer one: a
/// consonant changed, added or dropped costs 1; a vowel changed costs 1 and
/// added or dropped half (Thai adds an `a` between two consonants, and an
/// English spelling has letters that are not said). Further apart than
/// `most`: 1, worked out no further.
fn vowel_distance(a: &Reading, b: &Reading, most: f64) -> f64 {
    let long = a.sounds.len().max(b.sounds.len());
    if long == 0 {
        return 1.0;
    }
    // Costs are counted in halves.
    let most_halves = 2.0 * most * long as f64 + 1e-9;
    // Every consonant one has and the other lacks takes a change of at
    // least half, and so does every vowel one has more.
    if a.lower_bound(b) as f64 > most_halves {
        return 1.0;
    }
    // `w` and `y` are half vowels: Thai adds and drops them like one.
    let gap = |s: &Sym| -> u32 {
        if matches!(s, Sym::V(_) | Sym::C('w' | 'y')) {
            1
        } else {
            2
        }
    };
    let sub = |x: &Sym, y: &Sym| -> u32 {
        match (x, y) {
            (Sym::C(p), Sym::C(q)) => 2 * u32::from(p != q),
            (Sym::V(p), Sym::V(q)) => 2 * u32::from(p & q == 0),
            _ => 4,
        }
    };
    let b = &b.sounds;
    let mut prev: Vec<u32> = Vec::with_capacity(b.len() + 1);
    prev.push(0);
    for s in b {
        prev.push(prev[prev.len() - 1] + gap(s));
    }
    let mut cur: Vec<u32> = vec![0; b.len() + 1];
    for x in &a.sounds {
        cur[0] = prev[0] + gap(x);
        let mut least = cur[0];
        for (j, y) in b.iter().enumerate() {
            let v = (prev[j] + sub(x, y))
                .min(prev[j + 1] + gap(x))
                .min(cur[j] + gap(y));
            cur[j + 1] = v;
            least = least.min(v);
        }
        // The cost of the closest rest of either can only grow row by row.
        if f64::from(least) > most_halves {
            return 1.0;
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    let far = f64::from(prev[b.len()]) / 2.0 / long as f64;
    if far > most + 1e-9 { 1.0 } else { far.min(1.0) }
}

/// One reading of some words: its sounds in order, and, to tell quickly
/// that two readings are far apart, its consonants sorted and how many
/// vowels it has.
struct Reading {
    sounds: Vec<Sym>,
    consonants: Vec<char>,
    vowels: u32,
}

impl Reading {
    fn new(sounds: Vec<Sym>) -> Self {
        let mut consonants: Vec<char> = sounds
            .iter()
            .filter_map(|s| match s {
                Sym::C(c) => Some(*c),
                Sym::V(_) => None,
            })
            .collect();
        consonants.sort_unstable();
        let vowels = (sounds.len() - consonants.len()) as u32;
        Reading {
            sounds,
            consonants,
            vowels,
        }
    }

    /// No change costs less than half for each consonant one of the two has
    /// and the other lacks, or for each vowel one has more; in halves.
    fn lower_bound(&self, other: &Reading) -> u32 {
        let (mut i, mut j, mut unmatched) = (0, 0, 0u32);
        let (a, b) = (&self.consonants, &other.consonants);
        while i < a.len() && j < b.len() {
            match a[i].cmp(&b[j]) {
                std::cmp::Ordering::Equal => {
                    i += 1;
                    j += 1;
                }
                std::cmp::Ordering::Less => {
                    unmatched += 1;
                    i += 1;
                }
                std::cmp::Ordering::Greater => {
                    unmatched += 1;
                    j += 1;
                }
            }
        }
        unmatched += (a.len() - i + b.len() - j) as u32;
        unmatched + self.vowels.abs_diff(other.vowels)
    }
}

/// Words with how they sound, vowels too.
struct Voiced {
    text: String,
    letters: String,
    readings: Vec<Reading>,
}

impl Voiced {
    fn new(words: &str) -> Self {
        Voiced {
            text: words.to_string(),
            letters: letters(words),
            readings: vowel_readings(words)
                .into_iter()
                .map(Reading::new)
                .collect(),
        }
    }

    /// How far apart the two sound with their vowels heard too: 0 the same,
    /// 1 nothing alike. [`Heard::apart`] hears only consonants.
    fn apart(&self, other: &Voiced) -> f64 {
        if self.letters == other.letters
            || spells(&self.text, &other.text)
            || spells(&other.text, &self.text)
        {
            return 0.0;
        }
        let mut closest: f64 = 1.0;
        for ours in &self.readings {
            for theirs in &other.readings {
                let (mine, their) = (ours.sounds.len(), theirs.sounds.len());
                let long = mine.max(their);
                // No closer than half a change for each sound one has more.
                let least = 0.5 * mine.abs_diff(their) as f64 / long.max(1) as f64;
                if least >= closest {
                    continue;
                }
                // A pair no closer than the closest yet is worked out no further.
                let mut far = vowel_distance(ours, theirs, closest);
                if far > 0.0 && long <= 2 {
                    far = 1.0;
                }
                closest = closest.min(far);
            }
        }
        closest
    }
}

/// How far the sound of `said` is from the term's with vowels heard too: 0
/// the same, 1 nothing alike. [`sound_apart`] hears only consonants, so
/// ordinary words with a term's consonants come out close to it.
pub fn vowel_apart(said: &str, term: &str) -> f64 {
    Voiced::new(said).apart(&Voiced::new(term))
}

/// The sounds of a stretch with vowels, written out (for looking at).
pub fn vowel_spelling(words: &str) -> Vec<String> {
    let name = |v: u16| {
        [
            (A, "a"),
            (I, "i"),
            (UE, "ue"),
            (U, "u"),
            (E, "e"),
            (AE, "ae"),
            (O, "o"),
            (OR, "or"),
            (OE, "oe"),
            (IA, "ia"),
            (UEA, "uea"),
            (UA, "ua"),
            (AI, "ai"),
            (AO, "ao"),
        ]
        .iter()
        .filter(|(bit, _)| v & bit != 0)
        .map(|(_, n)| *n)
        .collect::<Vec<_>>()
        .join("/")
    };
    vowel_readings(words)
        .iter()
        .map(|r| {
            r.iter()
                .map(|s| match s {
                    Sym::C(c) => c.to_string(),
                    Sym::V(v) => format!("[{}]", name(*v)),
                })
                .collect::<String>()
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thai_spelt_english_sounds_like_the_english() {
        for (thai, english) in [
            ("พูลรีเควส", "pull request"),
            ("เช็คเอาท์", "checkout"),
            ("กิทฮับ", "GitHub"),
            ("เช็คซ้ำ", "checksum"),
            ("เอพีไอ", "API"),
            ("เอไอ", "AI"),
        ] {
            assert!(sound_apart(thai, english) <= 0.3, "{thai} {english}");
        }
        for (thai, english) in [("ที่เก็บไฟล์", "Colab"), ("ลูกค้า", "customer"), ("ดีที", "AI")]
        {
            assert!(sound_apart(thai, english) > 0.3, "{thai} {english}");
        }
    }

    #[test]
    fn vowels_tell_ordinary_words_from_a_term_with_their_consonants() {
        for (thai, english) in [("ทุกคืน", "token"), ("นิทาน", "Notion"), ("ตัวแคช", "ticket")]
        {
            // Their consonants alone call them close.
            assert!(sound_apart(thai, english) < 0.34, "{thai} {english}");
            assert!(vowel_apart(thai, english) > 0.3, "{thai} {english}");
        }
        for (thai, english) in [
            ("โทเคน", "token"),
            ("โนชั่น", "Notion"),
            ("ทิกเก็ต", "ticket"),
            ("ดีพลอย", "deploy"),
            ("แดชบอร์ด", "dashboard"),
            ("อินสตอล", "install"),
            ("รีวิว", "review"),
            ("เซิร์ฟเวอร์", "server"),
            ("ไทม์เอาต์", "timeout"),
            ("เมิร์จ", "merge"),
            ("ไพธอน", "Python"),
            ("เอพีไอ", "API"),
            ("คลองเตย", "Khlong Toei"),
        ] {
            assert!(vowel_apart(thai, english) <= 0.1, "{thai} {english}");
        }
    }

    #[test]
    fn a_word_that_is_only_u_is_read_to_its_end() {
        // `U City`, listed for Thai ContextASR Bench b-i-0002, where OpenSpeech
        // wrote `U City` too: read without its spelling, `U` is the word `u`,
        // and looking past its last letter panicked.
        for (said, term) in [
            ("U City", "U City"),
            ("ส่วน U City", "U City"),
            ("u", "you"),
            ("U2", "U2"),
        ] {
            let apart = vowel_apart(said, term);
            assert!((0.0..=1.0).contains(&apart), "{said} {term}: {apart}");
        }
        assert_eq!(vowel_apart("U City", "U City"), 0.0);
        assert!(vowel_apart("ยูซิตี้", "U City") <= 0.1);
    }

    #[test]
    fn the_quick_comparison_answers_like_the_whole_table() {
        // Every cell of the table, nothing cut short.
        fn whole(a: &[Sym], b: &[Sym]) -> f64 {
            let gap = |s: &Sym| {
                if matches!(s, Sym::V(_) | Sym::C('w' | 'y')) {
                    0.5
                } else {
                    1.0
                }
            };
            let sub = |x: &Sym, y: &Sym| match (x, y) {
                (Sym::C(p), Sym::C(q)) => f64::from(u8::from(p != q)),
                (Sym::V(p), Sym::V(q)) => f64::from(u8::from(p & q == 0)),
                _ => 2.0,
            };
            let mut prev: Vec<f64> = vec![0.0];
            for s in b {
                prev.push(prev[prev.len() - 1] + gap(s));
            }
            for x in a {
                let mut cur = vec![prev[0] + gap(x)];
                for (j, y) in b.iter().enumerate() {
                    cur.push(
                        (prev[j] + sub(x, y))
                            .min(prev[j + 1] + gap(x))
                            .min(cur[j] + gap(y)),
                    );
                }
                prev = cur;
            }
            (prev[b.len()] / a.len().max(b.len()) as f64).min(1.0)
        }
        let words = [
            "ทุกคืน",
            "โทเคน",
            "token",
            "นิทาน",
            "Notion",
            "ตัวแคช",
            "ticket",
            "ไปกินข้าวกัน",
            "pull request",
            "พูลรีเควส",
            "เอพีไอ",
            "API",
            "dashboard",
            "แดชบอร์ด",
        ];
        for one in words {
            for other in words {
                let (a, b) = (Voiced::new(one), Voiced::new(other));
                if a.letters == b.letters || spells(one, other) || spells(other, one) {
                    continue;
                }
                let mut closest: f64 = 1.0;
                for ours in &a.readings {
                    for theirs in &b.readings {
                        let mut far = whole(&ours.sounds, &theirs.sounds);
                        if far > 0.0 && ours.sounds.len().max(theirs.sounds.len()) <= 2 {
                            far = 1.0;
                        }
                        closest = closest.min(far);
                    }
                }
                assert_eq!(a.apart(&b), closest, "{one} {other}");
            }
        }
    }

    #[test]
    fn a_translation_is_told_from_the_same_words_in_english_letters() {
        for (thai, latin) in [
            ("ส่งของให้ลูกค้า", "send goods to customer"),
            ("ห้องประชุมใหญ่", "main meeting room"),
            ("ซื้อตั๋วเพิ่ม", "buy more tickets"),
            ("ตอบอีเมลหัวหน้า", "reply email boss"),
            ("ล้างจานให้สะอาด", "wash dishes clean"),
        ] {
            assert!(translated(thai, latin), "{thai} {latin}");
        }
        for (thai, latin) in [
            ("พูลรีเควส", "pull request"),
            ("อีเมล", "email"),
            ("แดชบอร์ดในกราฟาน่า", "dashboard ใน Grafana"),
            ("แอป", "app"),
            ("เอไอ", "AI"),
            ("โหลดบาลานเซอร์", "load balancer"),
            ("ยูนิตเทส", "unit test"),
        ] {
            assert!(!translated(thai, latin), "{thai} {latin}");
        }
    }
}
