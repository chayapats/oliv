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
