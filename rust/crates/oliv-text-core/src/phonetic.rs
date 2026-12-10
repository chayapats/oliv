//! `benchmark/phonetic.py`: vocab-aware phonetic correction and LLM vocab hints.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};

use crate::data::{THAI_STOPWORDS, is_thai_word};
use crate::dictionary::token_spans;
use crate::pyu::{
    collapse_blanks, has_thai, is_alpha, is_blank, is_space, is_upper, lower, pads_replacement,
    strip,
};

const DIGRAPHS: [(&str, &str); 8] = [
    ("kh", "k"),
    ("th", "t"),
    ("ph", "p"),
    ("ch", "c"),
    ("ck", "k"),
    ("gh", "g"),
    ("wh", "w"),
    ("qu", "kw"),
];

/// Phonetic skeleton: lowercase, a-z only, de-aspirate, l->r, vowel runs -> 'a',
/// collapse doubled letters.
pub fn fold(s: &str) -> String {
    let mut s: String = lower(s)
        .chars()
        .filter(|c| c.is_ascii_lowercase())
        .collect();
    for (a, b) in DIGRAPHS {
        s = s.replace(a, b);
    }
    s = s.replace('l', "r");
    let mut out = String::with_capacity(s.len());
    let mut prev_vowel = false;
    for c in s.chars() {
        let v = "aeiou".contains(c);
        if v && prev_vowel {
            continue;
        }
        out.push(if v { 'a' } else { c });
        prev_vowel = v;
    }
    // re.sub(r"(.)\1+", r"\1", s)
    let mut dedup = String::with_capacity(out.len());
    for c in out.chars() {
        if !dedup.ends_with(c) {
            dedup.push(c);
        }
    }
    dedup
}

static ROYIN_CACHE: LazyLock<Mutex<HashMap<String, String>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// `_royin`: royin romanization, "" on failure (cached like the lru_cache).
fn royin(thai: &str) -> String {
    if let Some(r) = ROYIN_CACHE.lock().unwrap().get(thai) {
        return r.clone();
    }
    let r = crate::royin::romanize(thai).unwrap_or_default();
    let mut cache = ROYIN_CACHE.lock().unwrap();
    if cache.len() >= 4096 {
        cache.clear();
    }
    cache.insert(thai.to_string(), r.clone());
    r
}

pub fn thai_fold(thai: &str) -> String {
    fold(&royin(thai))
}

fn thai_letter_name(c: char) -> Option<&'static str> {
    Some(match c {
        'a' => "เอ",
        'b' => "บี",
        'c' => "ซี",
        'd' => "ดี",
        'e' => "อี",
        'f' => "เอฟ",
        'g' => "จี",
        'h' => "เอช",
        'i' => "ไอ",
        'j' => "เจ",
        'k' => "เค",
        'l' => "แอล",
        'm' => "เอ็ม",
        'n' => "เอ็น",
        'o' => "โอ",
        'p' => "พี",
        'q' => "คิว",
        'r' => "อาร์",
        's' => "เอส",
        't' => "ที",
        'u' => "ยู",
        'v' => "วี",
        'w' => "ดับเบิลยู",
        'x' => "เอกซ์",
        'y' => "วาย",
        'z' => "แซด",
        _ => return None,
    })
}

fn acronym_fold(term: &str) -> String {
    fold(
        &lower(term)
            .chars()
            .filter_map(thai_letter_name)
            .map(royin)
            .collect::<String>(),
    )
}

/// `fold` drops digits, so a bare prefix ("SHA") folds like the numbered
/// term ("SHA256") and would snap to it. A token may only pair with a term
/// carrying the same ASCII digits (none on both sides included).
fn digits_compatible(token_text: &str, term: &str) -> bool {
    let digits = |s: &str| s.chars().filter(char::is_ascii_digit).collect::<String>();
    digits(token_text) == digits(term)
}

/// Letters of Pali/Sanskrit spellings (ศุภณัฐ, ศักดิ์, ธนา): Thai names and
/// learned words use them; transliterations of English words almost never do.
fn is_pali_letter(c: char) -> bool {
    "ฆฌญฎฏฐฑฒณธภศษฬ".contains(c)
}

/// Whether Thai text is the acronym read letter by letter (เอพีไอ for API).
fn spells_letters(thai: &str, term: &str) -> bool {
    let spelled: String = lower(term).chars().filter_map(thai_letter_name).collect();
    let key = |s: &str| thai_spelling_key(&s.chars().filter(|c| !is_space(*c)).collect::<Vec<_>>());
    !spelled.is_empty() && key(thai) == key(&spelled)
}

fn is_acronym(term: &str) -> bool {
    let t = term.replace('.', "");
    let n = t.chars().count();
    (2..=5).contains(&n) && is_upper(&t) && t.chars().all(is_alpha)
}

fn lev(a: &[char], b: &[char]) -> usize {
    if a == b {
        return 0;
    }
    if a.is_empty() {
        return b.len();
    }
    if b.is_empty() {
        return a.len();
    }
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for (i, ca) in a.iter().enumerate() {
        let mut cur = vec![i + 1];
        for (j, cb) in b.iter().enumerate() {
            let v = (prev[j + 1] + 1)
                .min(cur[j] + 1)
                .min(prev[j] + usize::from(ca != cb));
            cur.push(v);
        }
        prev = cur;
    }
    prev[b.len()]
}

/// Levenshtein distance over chars divided by the longer length: 0.0 = equal,
/// 1.0 = nothing shared. Two empty strings also count as 1.0 (never a match).
pub fn norm_dist(a: &str, b: &str) -> f64 {
    let a: Vec<char> = a.chars().collect();
    let b: Vec<char> = b.chars().collect();
    let m = a.len().max(b.len());
    if m == 0 {
        1.0
    } else {
        lev(&a, &b) as f64 / m as f64
    }
}

fn consonant_coverage(term: &str, token_fold: &str) -> f64 {
    let mut cand: Vec<char> = fold(term).chars().filter(|&c| c != 'a').collect();
    cand.sort_unstable();
    cand.dedup();
    if cand.is_empty() {
        return 1.0;
    }
    let have = cand.iter().filter(|c| token_fold.contains(**c)).count();
    have as f64 / cand.len() as f64
}

const FUZZY_MAX: f64 = 0.20;
const FUZZY_MARGIN: f64 = 0.15;
const ACRO_MAX: f64 = 0.15;
const MIN_FOLD_LEN: usize = 3;
const CONS_COVERAGE: f64 = 0.6;
const HINT_MAX: f64 = 0.40;
/// Terms the user did not list (names on screen) snap only on closer sound
/// matches and longer skeletons: at most one skeleton edit in eight letters
/// (Anthropic for แอนทรอปิก, not Bangkok for a Thai word one edit further).
const TRANSIENT_FUZZY_MAX: f64 = 0.13;
/// Latin text ASR wrote snaps to an unlisted term at most this far
/// (Lifting is not Lufthansa).
const TRANSIENT_LATIN_MAX: f64 = 0.15;
const TRANSIENT_MIN_FOLD: usize = 5;

fn has_stopword(toks: &[&str]) -> bool {
    toks.iter().any(|t| THAI_STOPWORDS.contains(t))
}

/// `sorted(((_norm_dist(wf, f), term) for term, f in word_folds))`
fn scored<'a>(wf: &str, word_folds: &[(&'a str, String)]) -> Vec<(f64, &'a str)> {
    let mut v: Vec<(f64, &str)> = word_folds
        .iter()
        .map(|(t, f)| (norm_dist(wf, f), *t))
        .collect();
    v.sort_by(|a, b| a.0.total_cmp(&b.0).then(a.1.cmp(b.1)));
    v
}

fn first_char(s: &str) -> Option<char> {
    s.chars().next()
}

/// `^[A-Za-z][A-Za-z0-9]*$` (Python `$` also accepts one trailing "\n").
fn is_latin_tok(t: &str) -> bool {
    let t = t.strip_suffix('\n').unwrap_or(t);
    let mut cs = t.chars();
    cs.next().is_some_and(|c| c.is_ascii_alphabetic()) && cs.all(|c| c.is_ascii_alphanumeric())
}

/// Result of `correct_with_vocab`: new text, number fired, `(thai_span, term)` subs.
pub type VocabResult = (String, usize, Vec<(String, String)>);

/// Limits for a vocabulary pass over terms the user did not list (names on
/// screen): chars marked in `protected` (the user's own words) are never
/// rewritten, and `transient` terms must match more closely (see the
/// `guard.transient` rules in each pass). Measured on Thai ContextASR Bench
/// distractor lists and a noisy synthetic screen. The default guard is the
/// plain pass.
#[derive(Clone, Copy, Debug, Default)]
pub struct Guard<'a> {
    pub protected: &'a [bool],
    pub transient: bool,
}

impl Guard<'_> {
    /// Claimed chars to start from: the protected ones (when the mask fits).
    fn claimed(&self, len: usize) -> Vec<bool> {
        if self.protected.len() == len {
            self.protected.to_vec()
        } else {
            vec![false; len]
        }
    }
}

/// Whether a Latin term can be matched by its folded sound. The fold keeps
/// ASCII letters only, so a term with Thai (หุ้นกู้ THANA) or other non-ASCII
/// letters (Chișinău) would be matched on a fragment of itself; and a 3-letter
/// skeleton (Nan) matches syllables of unrelated words once a vocabulary is
/// long. Measured on Thai ContextASR Bench distractor lists.
fn foldable_term(term: &str) -> bool {
    !term.is_empty()
        && term
            .chars()
            .all(|c| !c.is_alphabetic() || c.is_ascii_alphabetic())
}
const MIN_WORD_FOLD_LEN: usize = 4;
/// How far apart, vowels heard too ([`crate::sound::vowel_apart`]), a term
/// and the words it replaces may sound. The skeleton above leaves vowels out,
/// so ordinary words with a term's consonants matched it (ทุกคืน for token,
/// Uppsala for App Store); a misheard term keeps most of its vowels.
/// Measured on Thai ContextASR Bench lists and a 170-term vocabulary.
const VOWELS_MAX: f64 = 0.25;
/// The same for [`correct_with_latin_names`], which matches whole Thai words:
/// the name's vowels must be the Thai's (คลองเตย and Khlong Toei; not นิทาน
/// and Notion).
const NAME_VOWELS_MAX: f64 = 0.1;

fn vowels_fit(said: &str, term: &str, most: f64) -> bool {
    crate::sound::vowel_apart(said, term) <= most
}

pub fn correct_with_vocab(text: &str, vocab_terms: &[String]) -> VocabResult {
    correct_with_vocab_guarded(text, vocab_terms, Guard::default())
}

/// [`correct_with_vocab`] that leaves `guard.protected` chars alone.
pub fn correct_with_vocab_guarded(text: &str, vocab_terms: &[String], guard: Guard) -> VocabResult {
    if text.is_empty() || vocab_terms.is_empty() || !has_thai(text) {
        return (text.to_string(), 0, Vec::new());
    }
    let word_folds: Vec<(&str, String)> = vocab_terms
        .iter()
        .filter(|t| foldable_term(t) && !is_acronym(t))
        .map(|t| (t.as_str(), fold(t)))
        .filter(|(_, f)| f.chars().count() >= MIN_WORD_FOLD_LEN)
        .collect();
    let acro_folds: Vec<(&str, String)> = vocab_terms
        .iter()
        .filter(|t| foldable_term(t) && is_acronym(t))
        .map(|t| (t.as_str(), acronym_fold(t)))
        .collect();

    let spans = token_spans(text);
    let idx: Vec<usize> = (0..spans.len())
        .filter(|&k| !is_blank(&spans[k].2))
        .collect();

    let mut proposals: Vec<(f64, usize, usize, &str)> = Vec::new();
    for a in 0..idx.len() {
        for w in 1..=5 {
            if a + w > idx.len() {
                break;
            }
            let toks: Vec<&str> = (0..w).map(|k| spans[idx[a + k]].2.as_str()).collect();
            if !toks.iter().all(|t| has_thai(t)) {
                continue;
            }
            if has_stopword(&toks) {
                continue;
            }
            let start = spans[idx[a]].0;
            let end = spans[idx[a + w - 1]].1;
            let wf = thai_fold(&toks.concat());
            if wf.chars().count() < MIN_FOLD_LEN {
                continue;
            }
            let first = first_char(&wf);
            let any_suspicious = toks.iter().any(|t| !is_thai_word(t));

            for (term, af) in &acro_folds {
                if af.is_empty() || first_char(af) != first {
                    continue;
                }
                // Like the word path, an acronym never replaces real Thai words
                // (เพื่อน, กิน, ศูนย์) unless they spell its letters out.
                if !any_suspicious && !spells_letters(&toks.concat(), term) {
                    continue;
                }
                // An acronym the user did not list only replaces Thai that
                // reads its letters out (KEEL is not คีอีแอล).
                if guard.transient && !spells_letters(&toks.concat(), term) {
                    continue;
                }
                let d = norm_dist(&wf, af);
                if d <= ACRO_MAX {
                    proposals.push((d, start, end, term));
                }
            }

            if any_suspicious && !word_folds.is_empty() {
                let sc = scored(&wf, &word_folds);
                let (d1, best) = sc[0];
                let (max, min_len) = if guard.transient {
                    (TRANSIENT_FUZZY_MAX, TRANSIENT_MIN_FOLD)
                } else {
                    (FUZZY_MAX, 0)
                };
                // A Thai name, not a foreign word (its skeleton is its own
                // romanization, or it is spelled with Pali/Sanskrit letters):
                // an unlisted Latin spelling of it is not used.
                let romanized = guard.transient
                    && (d1 == 0.0 || toks.iter().any(|t| t.chars().any(is_pali_letter)));
                if d1 <= max
                    && !romanized
                    && fold(best).chars().count() >= min_len
                    && !best.is_empty()
                    && first_char(&fold(best)) == first
                    && consonant_coverage(best, &wf) >= CONS_COVERAGE
                    && digits_compatible(&toks.concat(), best)
                    && !(sc.len() >= 2 && sc[1].0 - d1 < FUZZY_MARGIN)
                    && vowels_fit(&toks.concat(), best, VOWELS_MAX)
                {
                    proposals.push((d1, start, end, best));
                }
            }
        }
    }

    // Latin ASR garble windows.
    let latin_idx: Vec<usize> = idx
        .iter()
        .copied()
        .filter(|&k| is_latin_tok(&spans[k].2))
        .collect();
    for a in 0..latin_idx.len() {
        for w in 1..=3 {
            if a + w > latin_idx.len() {
                break;
            }
            let pos_ids = &latin_idx[a..a + w];
            let (lo, hi) = (pos_ids[0], pos_ids[w - 1]);
            let between: Vec<usize> = idx
                .iter()
                .copied()
                .filter(|&k| lo <= k && k <= hi)
                .collect();
            if between != pos_ids {
                continue;
            }
            let toks: String = pos_ids.iter().map(|&i| spans[i].2.as_str()).collect();
            // ASR writes everyday English in lower case ("change"); a garbled
            // name or term it heard keeps a capital or a digit.
            if guard.transient
                && !toks
                    .chars()
                    .any(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
            {
                continue;
            }
            let start = spans[pos_ids[0]].0;
            let end = spans[pos_ids[w - 1]].1;
            let wf = fold(&toks);
            if wf.chars().count() < MIN_FOLD_LEN || word_folds.is_empty() {
                continue;
            }
            let first = first_char(&wf);
            let sc = scored(&wf, &word_folds);
            let (d1, best) = sc[0];
            let max = if guard.transient {
                TRANSIENT_LATIN_MAX
            } else {
                0.30
            };
            // Another form of the same word (American/America, King/Kings)
            // is not a misheard name.
            let variant = guard.transient && {
                let (a, b) = (toks.to_lowercase(), best.to_lowercase().replace(' ', ""));
                a != b && (a.starts_with(&b) || b.starts_with(&a))
            };
            if d1 <= max
                && !variant
                && !best.is_empty()
                && first_char(&fold(best)) == first
                && consonant_coverage(best, &wf) >= CONS_COVERAGE
                && digits_compatible(&toks, best)
                && !(sc.len() >= 2 && sc[1].0 - d1 < FUZZY_MARGIN)
                && vowels_fit(&toks, best, VOWELS_MAX)
            {
                proposals.push((d1, start, end, best));
            }
        }
    }

    if proposals.is_empty() {
        return (text.to_string(), 0, Vec::new());
    }

    // best (lowest score, then longest span) first; stable like Python's sort
    proposals.sort_by(|p, q| p.0.total_cmp(&q.0).then((q.2 - q.1).cmp(&(p.2 - p.1))));
    let t: Vec<char> = text.chars().collect();
    let mut claimed = guard.claimed(t.len());
    let mut chosen: Vec<(usize, usize, &str)> = Vec::new();
    for &(_, s, e, term) in &proposals {
        if claimed[s..e].iter().any(|&c| c) {
            continue;
        }
        claimed[s..e].iter_mut().for_each(|c| *c = true);
        chosen.push((s, e, term));
    }
    if chosen.is_empty() {
        return (text.to_string(), 0, Vec::new());
    }

    chosen.sort();
    let mut out = String::with_capacity(text.len() + 16);
    let mut subs = Vec::new();
    let mut pos = 0;
    for &(s, e, term) in &chosen {
        out.extend(&t[pos..s]);
        if out.chars().next_back().is_some_and(pads_replacement) {
            out.push(' ');
        }
        out.push_str(term);
        if t.get(e).copied().is_some_and(pads_replacement) {
            out.push(' ');
        }
        subs.push((t[s..e].iter().collect(), term.to_string()));
        pos = e;
    }
    out.extend(&t[pos..]);
    (
        strip(&collapse_blanks(&out)).to_string(),
        chosen.len(),
        subs,
    )
}

/// Vocab terms that plausibly appear but were too mangled to auto-replace.
pub fn vocab_hint(text: &str, vocab_terms: &[String]) -> Vec<String> {
    if text.is_empty() || vocab_terms.is_empty() || !has_thai(text) {
        return Vec::new();
    }
    let (_, _, subs) = correct_with_vocab(text, vocab_terms);
    let done: Vec<&str> = subs.iter().map(|(_, en)| en.as_str()).collect();
    let word_folds: Vec<(&str, String)> = vocab_terms
        .iter()
        .filter(|t| foldable_term(t) && !is_acronym(t) && !done.contains(&t.as_str()))
        .map(|t| (t.as_str(), fold(t)))
        .filter(|(_, f)| f.chars().count() >= MIN_WORD_FOLD_LEN)
        .collect();
    let spans = token_spans(text);
    let idx: Vec<usize> = (0..spans.len())
        .filter(|&k| !is_blank(&spans[k].2))
        .collect();
    let mut hinted: Vec<String> = Vec::new();
    for a in 0..idx.len() {
        for w in 1..=5 {
            if a + w > idx.len() {
                break;
            }
            let toks: Vec<&str> = (0..w).map(|k| spans[idx[a + k]].2.as_str()).collect();
            if !toks.iter().all(|t| has_thai(t)) || has_stopword(&toks) {
                continue;
            }
            if !toks.iter().any(|t| !is_thai_word(t)) {
                continue;
            }
            let wf = thai_fold(&toks.concat());
            if wf.chars().count() < MIN_FOLD_LEN {
                continue;
            }
            for (term, f) in &word_folds {
                if first_char(f) == first_char(&wf)
                    && norm_dist(&wf, f) <= HINT_MAX
                    && consonant_coverage(term, &wf) >= CONS_COVERAGE
                    && !hinted.iter().any(|h| h == term)
                {
                    hinted.push(term.to_string());
                }
            }
        }
    }
    hinted
}

/// A vocabulary term written in Thai script (no Latin letters or digits).
fn is_thai_term(term: &str) -> bool {
    has_thai(term) && !term.chars().any(|c| c.is_ascii_alphanumeric())
}

/// Spelling key for comparing Thai spellings of one sound: a consonant silenced
/// by thanthakhat (์) is dropped and homophonous consonants share one letter,
/// so พงศ์/พงษ์, บดิน/บดินทร์ and ทีรสิน/ธีรศิลป์ differ little. Vowels and tone
/// marks are kept: they distinguish real words.
fn thai_spelling_key(chars: &[char]) -> Vec<char> {
    let mut out: Vec<char> = Vec::with_capacity(chars.len());
    for &c in chars {
        if c == '\u{e4c}' {
            // Drop the silenced consonant (and a vowel mark sitting on it).
            while out
                .last()
                .is_some_and(|p| matches!(p, '\u{e34}'..='\u{e39}'))
            {
                out.pop();
            }
            out.pop();
            continue;
        }
        out.push(match c {
            'ฐ' | 'ฑ' | 'ฒ' | 'ธ' | 'ถ' => 'ท',
            'ศ' | 'ษ' | 'ซ' => 'ส',
            'ณ' => 'น',
            'ฬ' => 'ล',
            'ภ' | 'ผ' => 'พ',
            'ฝ' => 'ฟ',
            'ฏ' => 'ต',
            'ฎ' => 'ด',
            'ข' | 'ฃ' | 'ฅ' | 'ฆ' => 'ค',
            'ฉ' | 'ฌ' => 'ช',
            'ญ' => 'ย',
            'ฮ' => 'ห',
            _ => c,
        });
    }
    out
}

/// Edit distance between spelling keys where replacing one consonant with a
/// different one costs 2: royin conflates จ/ช, ก/ค, ป/พ, but Thai does not.
fn thai_spelling_distance(a: &[char], b: &[char]) -> usize {
    let consonant = |c: char| ('ก'..='ฮ').contains(&c);
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for (i, &ca) in a.iter().enumerate() {
        let mut cur = vec![i + 1];
        for (j, &cb) in b.iter().enumerate() {
            let sub = match (ca == cb, consonant(ca) && consonant(cb)) {
                (true, _) => 0,
                (false, true) => 2,
                (false, false) => 1,
            };
            cur.push((prev[j] + sub).min(prev[j + 1] + 1).min(cur[j] + 1));
        }
        prev = cur;
    }
    prev[b.len()]
}

const THAI_TERM_MIN_CHARS: usize = 3;
/// Weighted spelling-key distance allowed when the royin skeletons match:
/// at most 2, and at most a third of the key.
const THAI_SURFACE_MAX: f64 = 0.34;
const THAI_SURFACE_MAX_EDITS: usize = 2;
/// Tighter bounds when the skeletons differ by a small edit.
const THAI_NEAR_FOLD_MAX: f64 = 0.15;
const THAI_NEAR_FOLD_MIN_LEN: usize = 6;
const THAI_NEAR_SURFACE_MAX: f64 = 0.25;
/// Terms with a short spelling key never replace a single real Thai word: the
/// skeleton ignores tone and vowel length, so กอง/ก้อง or สอง/สิงห์ would collide.
const THAI_SHORT_TERM_MAX: usize = 4;
const THAI_WINDOW_MAX_TOKENS: usize = 8;
/// Keys this short must match exactly (ต้า must not become a listed ต้อ).
const THAI_EXACT_KEY_MAX: usize = 3;

/// Thai-script vocabulary: re-spell a Thai span that sounds like a listed Thai
/// term (same royin skeleton) and is spelled almost the same — a homophone
/// spelling (พงศ์/พงษ์), a dropped or added silent letter, a vowel-length slip.
/// The Latin-term path in [`correct_with_vocab`] is unchanged; text already
/// matching a listed term is protected from other terms.
pub fn correct_with_thai_vocab(text: &str, vocab_terms: &[String]) -> VocabResult {
    correct_with_thai_vocab_guarded(text, vocab_terms, Guard::default())
}

/// [`correct_with_thai_vocab`] that leaves `guard.protected` chars alone.
pub fn correct_with_thai_vocab_guarded(
    text: &str,
    vocab_terms: &[String],
    guard: Guard,
) -> VocabResult {
    let terms: Vec<(&str, Vec<char>, Vec<char>, String)> = vocab_terms
        .iter()
        .map(|t| strip(t))
        .filter(|t| is_thai_term(t))
        .map(|t| {
            let chars: Vec<char> = t.chars().filter(|c| !is_space(*c)).collect();
            let fold = thai_fold(&chars.iter().collect::<String>());
            (t, thai_spelling_key(&chars), chars, fold)
        })
        .filter(|(_, _, chars, fold)| chars.len() >= THAI_TERM_MIN_CHARS && !fold.is_empty())
        .collect();
    if text.is_empty() || terms.is_empty() || !has_thai(text) {
        return (text.to_string(), 0, Vec::new());
    }
    let longest = terms.iter().map(|t| t.2.len()).max().unwrap_or(0);
    let spans = token_spans(text);
    let idx: Vec<usize> = (0..spans.len())
        .filter(|&k| !is_blank(&spans[k].2))
        .collect();
    // (score, start, end, replacement); a negative score protects an exact match.
    let mut proposals: Vec<(f64, usize, usize, Option<&str>)> = Vec::new();
    for a in 0..idx.len() {
        let mut surface: Vec<char> = Vec::new();
        for w in 1..=THAI_WINDOW_MAX_TOKENS {
            if a + w > idx.len() {
                break;
            }
            let tok = spans[idx[a + w - 1]].2.as_str();
            if !tok.chars().all(crate::pyu::is_thai) {
                break;
            }
            surface.extend(tok.chars());
            if surface.len() > longest + 3 {
                break;
            }
            let toks: Vec<&str> = (0..w).map(|k| spans[idx[a + k]].2.as_str()).collect();
            if toks.iter().all(|t| THAI_STOPWORDS.contains(t)) {
                continue;
            }
            let (start, end) = (spans[idx[a]].0, spans[idx[a + w - 1]].1);
            // A lone Thai letter right next to the span is the rest of its
            // word (สยาม|พารา|กอ|ล): an unlisted term covers it or nothing.
            let lone = |k: usize| {
                spans
                    .get(k)
                    .is_some_and(|(_, _, t)| t.chars().filter(|c| c.is_alphabetic()).count() == 1)
            };
            if guard.transient && ((idx[a] > 0 && lone(idx[a] - 1)) || lone(idx[a + w - 1] + 1)) {
                continue;
            }
            let mut key = None;
            let mut fold = None;
            for (term, term_key, chars, term_fold) in &terms {
                if surface == *chars {
                    proposals.push((-1.0, start, end, None));
                    continue;
                }
                if surface.len().abs_diff(chars.len()) > 3 {
                    continue;
                }
                if w == 1 && term_key.len() <= THAI_SHORT_TERM_MAX && is_thai_word(toks[0]) {
                    continue;
                }
                // A real word is never re-spelled into another one the user
                // did not list (นุ่ม is not an on-screen หนุ่ม), and a function
                // word at the span's edge is not absorbed into it (the นาง of
                // แม่นางมารี), unless the term itself begins or ends so.
                if guard.transient {
                    let term = term.chars().filter(|c| !is_space(*c)).collect::<String>();
                    let (head, tail) = (toks[0], toks[w - 1]);
                    if (w == 1 && is_thai_word(head))
                        || (THAI_STOPWORDS.contains(head) && !term.starts_with(head))
                        || (THAI_STOPWORDS.contains(tail) && !term.ends_with(tail))
                    {
                        continue;
                    }
                }
                let key: &Vec<char> = key.get_or_insert_with(|| thai_spelling_key(&surface));
                // An unlisted term fixes letters; it never adds or drops a
                // syllable (มีมติเอกฉันต์ is not an on-screen มติเอกฉันท์).
                if guard.transient && key.len().abs_diff(term_key.len()) > 1 {
                    continue;
                }
                let edits = thai_spelling_distance(key, term_key);
                let dist = edits as f64 / key.len().max(term_key.len()).max(1) as f64;
                if edits > THAI_SURFACE_MAX_EDITS
                    || dist > THAI_SURFACE_MAX
                    || (edits > 0 && term_key.len() <= THAI_EXACT_KEY_MAX)
                {
                    continue;
                }
                let wf: &String = fold.get_or_insert_with(|| thai_fold(&toks.concat()));
                let ok = if wf == term_fold {
                    true
                } else {
                    term_fold.chars().count() >= THAI_NEAR_FOLD_MIN_LEN
                        && norm_dist(wf, term_fold) <= THAI_NEAR_FOLD_MAX
                        && dist <= THAI_NEAR_SURFACE_MAX
                };
                if ok {
                    proposals.push((dist, start, end, Some(*term)));
                }
            }
        }
    }
    if !proposals.iter().any(|p| p.3.is_some()) {
        return (text.to_string(), 0, Vec::new());
    }
    proposals.sort_by(|p, q| p.0.total_cmp(&q.0).then((q.2 - q.1).cmp(&(p.2 - p.1))));
    let t: Vec<char> = text.chars().collect();
    let mut claimed = guard.claimed(t.len());
    let mut chosen: Vec<(usize, usize, &str)> = Vec::new();
    for &(_, s, e, term) in &proposals {
        if claimed[s..e].iter().any(|&c| c) {
            continue;
        }
        claimed[s..e].iter_mut().for_each(|c| *c = true);
        if let Some(term) = term {
            chosen.push((s, e, term));
        }
    }
    chosen.sort();
    let mut out = String::with_capacity(text.len());
    let mut subs = Vec::new();
    let mut pos = 0;
    for &(s, e, term) in &chosen {
        out.extend(&t[pos..s]);
        out.push_str(term);
        subs.push((t[s..e].iter().collect(), term.to_string()));
        pos = e;
    }
    out.extend(&t[pos..]);
    (out, chosen.len(), subs)
}

/// Minimum skeleton length for [`correct_with_latin_names`].
const NAME_MIN_FOLD: usize = 5;
const NAME_MAX_TOKENS: usize = 4;

/// Latin-script vocabulary entries spoken as Thai words: a Thai span whose royin
/// skeleton equals a listed Latin name exactly is written the listed way
/// (คลองเตย → Khlong Toei). [`correct_with_vocab`] only rewrites spans holding a
/// non-dictionary token; this covers names built from real Thai words, so it
/// demands an exact skeleton, a long term, and an unambiguous best match.
pub fn correct_with_latin_names(text: &str, vocab_terms: &[String]) -> VocabResult {
    let folds: Vec<(&str, String)> = vocab_terms
        .iter()
        .map(|t| strip(t))
        .filter(|t| {
            !t.is_empty()
                && !has_thai(t)
                && t.chars().any(|c| c.is_ascii_alphabetic())
                && !is_acronym(t)
        })
        .map(|t| (t, fold(t)))
        .filter(|(_, f)| f.chars().count() >= NAME_MIN_FOLD)
        .collect();
    if text.is_empty() || folds.is_empty() || !has_thai(text) {
        return (text.to_string(), 0, Vec::new());
    }
    let spans = token_spans(text);
    let idx: Vec<usize> = (0..spans.len())
        .filter(|&k| !is_blank(&spans[k].2))
        .collect();
    let mut proposals: Vec<(usize, usize, &str)> = Vec::new();
    for a in 0..idx.len() {
        for w in 1..=NAME_MAX_TOKENS {
            if a + w > idx.len() {
                break;
            }
            let toks: Vec<&str> = (0..w).map(|k| spans[idx[a + k]].2.as_str()).collect();
            if !toks.iter().all(|t| t.chars().all(crate::pyu::is_thai)) {
                break;
            }
            if has_stopword(&toks) {
                continue;
            }
            let surface = toks.concat();
            if surface.chars().count() < 4 {
                continue;
            }
            let wf = thai_fold(&surface);
            let matches: Vec<&str> = folds
                .iter()
                .filter(|(_, f)| *f == wf)
                .map(|(t, _)| *t)
                .collect();
            // Two different listed names with this sound: ambiguous, leave it.
            if let [term] = matches[..]
                && vowels_fit(&surface, term, NAME_VOWELS_MAX)
            {
                proposals.push((spans[idx[a]].0, spans[idx[a + w - 1]].1, term));
            }
        }
    }
    if proposals.is_empty() {
        return (text.to_string(), 0, Vec::new());
    }
    // Longest spans first, then leftmost.
    proposals.sort_by(|p, q| (q.1 - q.0).cmp(&(p.1 - p.0)).then(p.0.cmp(&q.0)));
    let t: Vec<char> = text.chars().collect();
    let mut claimed = vec![false; t.len()];
    let mut chosen = Vec::new();
    for &(s, e, term) in &proposals {
        if !claimed[s..e].iter().any(|&c| c) {
            claimed[s..e].iter_mut().for_each(|c| *c = true);
            chosen.push((s, e, term));
        }
    }
    chosen.sort();
    let mut out = String::with_capacity(text.len() + 16);
    let mut subs = Vec::new();
    let mut pos = 0;
    for &(s, e, term) in &chosen {
        out.extend(&t[pos..s]);
        if out.chars().next_back().is_some_and(pads_replacement) {
            out.push(' ');
        }
        out.push_str(term);
        if t.get(e).copied().is_some_and(pads_replacement) {
            out.push(' ');
        }
        subs.push((t[s..e].iter().collect(), term.to_string()));
        pos = e;
    }
    out.extend(&t[pos..]);
    (
        strip(&collapse_blanks(&out)).to_string(),
        chosen.len(),
        subs,
    )
}

#[cfg(test)]
mod thai_vocab_tests {
    use super::{
        correct_with_latin_names, correct_with_thai_vocab, correct_with_vocab, thai_spelling_key,
    };
    #[test]
    fn acronyms_never_replace_real_thai_words() {
        let fix = |text: &str, vocab: &[&str]| {
            let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
            correct_with_vocab(text, &vocab).0
        };
        // Stock-ticker entries seen firing on distractor lists.
        assert_eq!(
            fix("ไปกินข้าวกับเพื่อนนะ", &["PROEN", "KEEL"]),
            "ไปกินข้าวกับเพื่อนนะ"
        );
        assert_eq!(fix("อันนี้เป็นวิธีที่ดี", &["NEO", "VT"]), "อันนี้เป็นวิธีที่ดี");
        // Spelled-out acronyms still snap.
        assert_eq!(fix("เรียกเอพีไอก่อน", &["API"]), "เรียก API ก่อน");
    }
    #[test]
    fn latin_path_skips_unfoldable_and_tiny_terms() {
        let fix = |text: &str, vocab: &[&str]| {
            let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
            correct_with_vocab(text, &vocab).0
        };
        // False snaps seen on distractor lists: a fragment of ออริจินัล, a
        // mixed-script entry and a term whose fold drops letters.
        assert_eq!(
            fix("รสชาติออริจินัลต้องแบบนี้", &["Nan", "Naiin"]),
            "รสชาติออริจินัลต้องแบบนี้"
        );
        assert_eq!(fix("ลิตเติ้ล โกลาบา", &["หุ้นกู้ THANA"]), "ลิตเติ้ล โกลาบา");
        assert_eq!(fix("คุณจัญญาก็เตรียม", &["Chișinău"]), "คุณจัญญาก็เตรียม");
        // A real transliteration still snaps.
        assert_eq!(
            fix("Grafana, คูเบอร์เนติส", &["Kubernetes", "Nan"]),
            "Grafana, Kubernetes"
        );
    }
    #[test]
    fn a_listed_term_needs_its_vowels_too() {
        let fix = |text: &str, vocab: &[&str]| {
            let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
            let (text, _, _) = correct_with_vocab(text, &vocab);
            correct_with_latin_names(&text, &vocab).0
        };
        // The term's consonants with other vowels: ordinary Thai words.
        assert_eq!(
            fix("ผมออกไปวิ่งทุกคืนก่อนนอน", &["token"]),
            "ผมออกไปวิ่งทุกคืนก่อนนอน"
        );
        assert_eq!(fix("แม่เล่านิทานให้ฟัง", &["Notion"]), "แม่เล่านิทานให้ฟัง");
        // English the recogniser wrote right is not a listed term.
        assert_eq!(
            fix("เราไปเที่ยว Uppsala มา", &["App Store"]),
            "เราไปเที่ยว Uppsala มา"
        );
        // The term in Thai letters still is.
        assert_eq!(
            fix("ช่วยกดอินสตอลให้หน่อย", &["install"]),
            "ช่วยกด install ให้หน่อย"
        );
        assert_eq!(
            fix("ตลาดคลองเตยเลย", &["Khlong Toei"]),
            "ตลาด Khlong Toei เลย"
        );
    }
    #[test]
    fn latin_listed_names_follow_the_list() {
        let fix = |text: &str, vocab: &[&str]| {
            let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
            correct_with_latin_names(text, &vocab).0
        };
        assert_eq!(
            fix("ตลาดคลองเตยเลย", &["Khlong Toei"]),
            "ตลาด Khlong Toei เลย"
        );
        // Short or acronym terms and unrelated text are left alone.
        assert_eq!(fix("ไปกินข้าววันนี้", &["Wan", "Khao", "BTS"]), "ไปกินข้าววันนี้");
        assert_eq!(fix("ตลาดคลองเตยเลย", &["Grafana"]), "ตลาดคลองเตยเลย");
    }
    #[test]
    fn spelling_key_merges_homophone_letters_and_silent_consonants() {
        let key = |s: &str| {
            thai_spelling_key(&s.chars().collect::<Vec<_>>())
                .into_iter()
                .collect::<String>()
        };
        assert_eq!(key("พงศ์"), key("พงษ์"));
        assert_eq!(key("ธีรศิลป์"), "ทีรสิล");
        assert_eq!(key("บดินทร์"), "บดินท");
        assert_ne!(key("ก้อง"), key("กอง"));
    }
    fn fix(text: &str, vocab: &[&str]) -> String {
        let vocab: Vec<String> = vocab.iter().map(|s| s.to_string()).collect();
        correct_with_thai_vocab(text, &vocab).0
    }
    #[test]
    fn respells_listed_thai_names() {
        assert_eq!(fix("ไปลงสถานีบางแคร์นะครับ", &["บางแค"]), "ไปลงสถานีบางแคนะครับ");
        assert_eq!(fix("คุณณรงค์พงศ์มาแล้ว", &["ณรงค์พงษ์"]), "คุณณรงค์พงษ์มาแล้ว");
        assert_eq!(fix("ไปเมลเบิลกัน", &["เมลเบิร์น"]), "ไปเมลเบิร์นกัน");
    }
    #[test]
    fn leaves_unrelated_and_short_real_words() {
        // Tone differs and กอง is a common word: never re-spelled to a short name.
        assert_eq!(fix("หัวหน้ากองสารคดี", &["ก้อง"]), "หัวหน้ากองสารคดี");
        assert_eq!(fix("วันนี้อากาศดีมาก", &["บางแค", "สมชาย"]), "วันนี้อากาศดีมาก");
        // Over-biasing cases seen on dis@50: a common word or a different consonant.
        assert_eq!(fix("แต่เดี๋ยวไปดู", &["เดียร์"]), "แต่เดี๋ยวไปดู");
        assert_eq!(fix("ครั้งสองแสน", &["สิงห์"]), "ครั้งสองแสน");
        assert_eq!(fix("ที่พี่เจมส์ส่ง", &["พี่แชมป์"]), "ที่พี่เจมส์ส่ง");
        // Latin and mixed-script terms belong to the Latin path.
        assert_eq!(fix("บางแคร์", &["Bang Khae", "กองทุน KKP"]), "บางแคร์");
    }
    #[test]
    fn exact_matches_are_protected() {
        let vocab: Vec<String> = ["บางแค", "บางแคร์"].iter().map(|s| s.to_string()).collect();
        let (text, n, _) = correct_with_thai_vocab("สถานีบางแคร์", &vocab);
        assert_eq!((text.as_str(), n), ("สถานีบางแคร์", 0));
    }
}

/// Terms the user did not list (names on screen): each rule below is a wrong
/// snap seen on Thai ContextASR Bench distractor lists or a noisy synthetic
/// screen, which the user's own vocabulary is still allowed to make.
#[cfg(test)]
mod transient_tests {
    use super::*;

    const SCREEN: Guard = Guard {
        protected: &[],
        transient: true,
    };

    fn terms(t: &[&str]) -> Vec<String> {
        t.iter().map(|s| s.to_string()).collect()
    }

    /// (listed by the user, on screen) through the Latin-term pass.
    fn latin(text: &str, t: &[&str]) -> (String, String) {
        let t = terms(t);
        (
            correct_with_vocab(text, &t).0,
            correct_with_vocab_guarded(text, &t, SCREEN).0,
        )
    }

    fn thai(text: &str, t: &[&str]) -> (String, String) {
        let t = terms(t);
        (
            correct_with_thai_vocab(text, &t).0,
            correct_with_thai_vocab_guarded(text, &t, SCREEN).0,
        )
    }

    #[test]
    fn the_default_guard_is_the_plain_pass() {
        let t = terms(&["Kubernetes", "API", "ณรงค์พงษ์"]);
        for text in ["Grafana, คูเบอร์เนติส", "เรียกเอพีไอก่อน", "คุณณรงค์พงศ์มาแล้ว"]
        {
            let g = Guard::default();
            assert_eq!(
                correct_with_vocab_guarded(text, &t, g),
                correct_with_vocab(text, &t)
            );
            assert_eq!(
                correct_with_thai_vocab_guarded(text, &t, g),
                correct_with_thai_vocab(text, &t)
            );
        }
    }

    #[test]
    fn on_screen_terms_still_fix_close_matches() {
        assert_eq!(
            latin("เมื่อวานทีมแอนทรอปิกประกาศรุ่นใหม่", &["Anthropic"]).1,
            "เมื่อวานทีม Anthropic ประกาศรุ่นใหม่"
        );
        assert_eq!(thai("คุณณรงค์พงศ์มาแล้ว", &["ณรงค์พงษ์"]).1, "คุณณรงค์พงษ์มาแล้ว");
        assert_eq!(latin("เรียกเอพีไอก่อน", &["API"]).1, "เรียก API ก่อน");
    }

    #[test]
    fn protected_chars_are_never_rewritten() {
        let text = "คุณณรงค์พงศ์มาแล้ว";
        let mask: Vec<bool> = text.chars().map(|_| true).collect();
        let guard = Guard {
            protected: &mask,
            transient: true,
        };
        let t = terms(&["ณรงค์พงษ์", "Narongpong"]);
        assert_eq!(correct_with_thai_vocab_guarded(text, &t, guard).0, text);
        assert_eq!(correct_with_vocab_guarded(text, &t, guard).0, text);
    }

    #[test]
    fn lower_case_english_is_not_an_on_screen_name() {
        // Its vowels are not the name's either, so a listed one is no match.
        let (listed, screen) = latin("อย่าลืม change ชื่อไฟล์นะ", &["Chiang Mai"]);
        assert_eq!(listed, "อย่าลืม change ชื่อไฟล์นะ");
        assert_eq!(screen, "อย่าลืม change ชื่อไฟล์นะ");
        let (listed, screen) = latin("คุยกับทีม marketing แล้ว", &["Marketing"]);
        assert_eq!(listed, "คุยกับทีม Marketing แล้ว");
        assert_eq!(screen, "คุยกับทีม marketing แล้ว");
    }

    #[test]
    fn other_forms_of_a_word_are_not_misheard_names() {
        let text = "จ่ายด้วยบัตร American Express ได้ไหม";
        let (listed, screen) = latin(text, &["America"]);
        assert_eq!(listed, "จ่ายด้วยบัตร America Express ได้ไหม");
        assert_eq!(screen, text);
    }

    #[test]
    fn latin_snaps_need_a_closer_sound() {
        // Not even a listed one: the vowels differ.
        let (listed, screen) = latin("เครื่องนี้ใช้ระบบ Lifting ใหม่", &["Lufthansa"]);
        assert_eq!(listed, "เครื่องนี้ใช้ระบบ Lifting ใหม่");
        assert_eq!(screen, "เครื่องนี้ใช้ระบบ Lifting ใหม่");
        let (listed, screen) = latin("โอนผ่านแบงค์กิมได้ไหม", &["Bangkok"]);
        assert_eq!(listed, "โอนผ่าน Bangkok ได้ไหม");
        assert_eq!(screen, "โอนผ่านแบงค์กิมได้ไหม");
    }

    #[test]
    fn thai_names_keep_their_script() {
        // Pali letters: a Thai name, not a transliterated English word.
        let (listed, screen) = latin("คุณศุภณัฐพงศ์โทรมา", &["Supnadphong"]);
        assert_eq!(listed, "คุณ Supnadphong โทรมา");
        assert_eq!(screen, "คุณศุภณัฐพงศ์โทรมา");
        // The skeleton is the name's own romanization.
        let (listed, screen) = latin("คุณกิตติพัทมาแล้ว", &["Kittiphat"]);
        assert_eq!(listed, "คุณ Kittiphat มาแล้ว");
        assert_eq!(screen, "คุณกิตติพัทมาแล้ว");
    }

    #[test]
    fn acronyms_need_their_letters_spelled() {
        let (listed, screen) = latin("ร้านคีอีแอลเปิดใหม่", &["KEEL"]);
        assert_eq!(listed, "ร้าน KEEL เปิดใหม่");
        assert_eq!(screen, "ร้านคีอีแอลเปิดใหม่");
        let (listed, screen) = latin("ไปร้านเบเกอร์แลนด์กัน", &["BKR"]);
        assert_eq!(listed, "ไปร้าน BKR แลนด์กัน");
        assert_eq!(screen, "ไปร้านเบเกอร์แลนด์กัน");
    }

    #[test]
    fn real_words_and_syllables_are_not_respelled() {
        let (listed, screen) = thai("รถคันนี้ขับนุ่มมาก", &["หนุ่ม"]);
        assert_eq!(listed, "รถคันนี้ขับหนุ่มมาก");
        assert_eq!(screen, "รถคันนี้ขับนุ่มมาก");
        let (listed, screen) = thai("ผู้ถือหุ้นมีมติเอกฉันต์", &["มติเอกฉันท์"]);
        assert_eq!(listed, "ผู้ถือหุ้นมติเอกฉันท์");
        assert_eq!(screen, "ผู้ถือหุ้นมีมติเอกฉันต์");
        let (listed, screen) = thai("เมื่อวานแม่นางมารีมาหา", &["อมารี"]);
        assert_eq!(listed, "เมื่อวานแม่นางอมารีมาหา");
        assert_eq!(screen, "เมื่อวานแม่นางมารีมาหา");
    }

    #[test]
    fn a_respelling_covers_the_whole_word() {
        // newmm split the misspelled name as สยาม|พารา|กอ|ล.
        let (listed, screen) = thai("เจอกันที่สยามพารากอลนะ", &["สยามพารากอน"]);
        assert_eq!(listed, "เจอกันที่สยามพารากอนลนะ");
        assert_eq!(screen, "เจอกันที่สยามพารากอนนะ");
    }
}

#[cfg(test)]
mod punctuation_tests {
    use super::correct_with_vocab;
    use crate::dictionary::apply_dictionary;

    fn fix(text: &str, terms: &[&str]) -> String {
        let terms: Vec<String> = terms.iter().map(|s| s.to_string()).collect();
        correct_with_vocab(text, &terms).0
    }

    // Invented sentences. A replacement is spaced from Thai or Latin
    // letters, but punctuation after (or brackets around) it stays attached.
    #[test]
    fn a_listed_latin_term_keeps_its_punctuation_attached() {
        for (text, want) in [
            ("วันนี้เปิด Graphana. ดูก่อน", "วันนี้เปิด Grafana. ดูก่อน"),
            ("วันนี้เปิด Graphana, แล้วดูก่อน", "วันนี้เปิด Grafana, แล้วดูก่อน"),
            ("วันนี้เปิด Graphana? ดูก่อน", "วันนี้เปิด Grafana? ดูก่อน"),
            ("วันนี้เปิด Graphana: ดูก่อน", "วันนี้เปิด Grafana: ดูก่อน"),
            // Already spelled right: nothing to add either.
            ("วันนี้เปิด Grafana, แล้วดูก่อน", "วันนี้เปิด Grafana, แล้วดูก่อน"),
        ] {
            assert_eq!(fix(text, &["Grafana"]), want, "{text}");
        }
    }

    #[test]
    fn a_thai_spelled_term_keeps_its_punctuation_attached() {
        let k = &["Kubernetes"];
        assert_eq!(fix("ใช้ คูเบอร์เนติส, แล้วดู", k), "ใช้ Kubernetes, แล้วดู");
        assert_eq!(fix("ใช้ คูเบอร์เนติส.", k), "ใช้ Kubernetes.");
        // Next to Thai letters the term is still set apart.
        assert_eq!(fix("ใช้คูเบอร์เนติสแล้วดู", k), "ใช้ Kubernetes แล้วดู");
    }

    #[test]
    fn a_built_in_spelling_keeps_its_punctuation_attached() {
        assert_eq!(apply_dictionary("เปิดกราฟาดู").0, "เปิด Grafana ดู");
        assert_eq!(apply_dictionary("เปิดกราฟา.").0, "เปิด Grafana.");
        assert_eq!(apply_dictionary("\"กราฟา\" ดู").0, "\"Grafana\" ดู");
        assert_eq!(apply_dictionary("เปิด (กราฟา) ดู").0, "เปิด (Grafana) ดู");
    }
}
