//! Scoring for a cleanup that rewrites a dictation (drops a corrected
//! phrase, a restart, a filler): how close its output is to the text the
//! speaker meant, with two checks closeness cannot stand in for. Every
//! number must be one the reference has, and every word must be one that was
//! said or that the reference writes. The rules are fixed here so a prompt
//! is never tuned against a scorer that moves with it.
use crate::{Result, metrics, read_json, write_json};
use oliv_pipeline::cleanup_guard::in_script_of;
use oliv_pipeline::dictionary::apply_dictionary;
use oliv_pipeline::metrics::{normalize, tokenize};
use oliv_pipeline::thai_format::apply_thai_format;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::PathBuf;

/// The largest character error rate against the reference that still passes.
const CLOSE: f64 = 0.10;

#[derive(clap::Args)]
pub struct Args {
    /// JSON lines of `id` and `reference` (the text the speaker meant), and
    /// optionally `bucket`.
    #[arg(long)]
    cases: PathBuf,
    /// A JSON array of results with `id`, the output and what was said, or
    /// the file `oliv-dev smart` writes.
    #[arg(long)]
    outputs: PathBuf,
    /// The field of a result that holds the output to score.
    #[arg(long, default_value = "final")]
    field: String,
    /// The field of a result that holds the transcript of what was said.
    #[arg(long, default_value = "raw")]
    spoken: String,
    #[arg(long)]
    out: PathBuf,
}

fn letters(text: &str) -> String {
    normalize(text)
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect()
}

const DIGIT_WORDS: [&str; 10] = [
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
];

/// `text` without the numbers of a list (`1. `, `2) ` at the start of a
/// line): they number lines, they are not amounts.
fn without_list_markers(text: &str) -> String {
    text.lines()
        .map(|line| {
            let item = line.trim_start();
            let digits = item.chars().take_while(char::is_ascii_digit).count();
            let mut rest = item[digits..].chars();
            let marker = (1..=2).contains(&digits)
                && matches!(rest.next(), Some('.' | ')'))
                && matches!(rest.next(), Some(' ' | '\t'));
            if marker { &item[digits + 1..] } else { line }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// Every number in `text`, in order, however it is written: `สามหมื่น`,
/// `30,000` and `30000` are 30000, and `สาม` and `3` are 3.
fn numbers(text: &str) -> Vec<String> {
    let text: Vec<char> = apply_thai_format(&without_list_markers(text))
        .0
        .chars()
        .collect();
    let mut found = Vec::new();
    let mut words = String::new();
    let mut i = 0;
    let digit_words = |words: &mut String, found: &mut Vec<String>| {
        for token in tokenize(words) {
            if let Some(value) = DIGIT_WORDS.iter().position(|w| *w == token) {
                found.push(value.to_string());
            }
        }
        words.clear();
    };
    while i < text.len() {
        if !text[i].is_ascii_digit() {
            words.push(text[i]);
            i += 1;
            continue;
        }
        digit_words(&mut words, &mut found);
        let mut number = String::new();
        while i < text.len() {
            let c = text[i];
            let digit_follows = text.get(i + 1).is_some_and(char::is_ascii_digit);
            if c.is_ascii_digit() {
                number.push(c);
            } else if c == '.' && digit_follows {
                number.push('.');
            } else if !(c == ',' && digit_follows) {
                break;
            }
            i += 1;
        }
        found.push(number);
    }
    digit_words(&mut words, &mut found);
    found
}

/// The items of `ours` that `theirs` does not have, counting repeats.
fn beyond(ours: &[String], theirs: &[String]) -> Vec<String> {
    let mut left = theirs.to_vec();
    ours.iter()
        .filter(|item| match left.iter().position(|other| other == *item) {
            Some(at) => {
                left.swap_remove(at);
                false
            }
            None => true,
        })
        .cloned()
        .collect()
}

/// The words of `output` found neither in what was said nor in the
/// reference, wherever those break their words. A loanword the built-in
/// dictionary writes in English was said (อีเมล is email), and ๆ is a mark.
fn added_words(output: &str, spoken: &str, reference: &str) -> Vec<String> {
    let known: Vec<String> = [spoken, reference]
        .iter()
        .flat_map(|text| [letters(text), letters(&apply_dictionary(text).0)])
        .collect();
    let mut added: Vec<String> = tokenize(&normalize(output))
        .into_iter()
        .filter(|word| word != "ๆ" && !word.chars().all(|c| c.is_ascii_digit()))
        .filter(|word| !known.iter().any(|text| text.contains(&letters(word))))
        .collect();
    added.dedup();
    added
}

fn lines(text: &str) -> usize {
    text.lines().filter(|line| !line.trim().is_empty()).count()
}

/// One output against its case. `pass` needs all three: close to the
/// reference, the reference's numbers and no others, and no added word.
///
/// A loanword is right in either script (`บั๊ก` or `bug`), so there is a
/// second pair: `cer_either_script` reads every stretch of the output that
/// is the reference's word in the other script, by sound, as the reference
/// writes it, and `pass_either_script` passes on that. `cer` and `pass` stay
/// literal.
pub(crate) fn score(reference: &str, spoken: &str, output: &str) -> Value {
    let cer_of = |output: &str| {
        metrics::score(reference, output, &[])["cer"]
            .as_f64()
            .unwrap_or(1.0)
    };
    let cer = cer_of(output);
    let other_script = in_script_of(reference, output);
    let either = cer_of(&other_script).min(cer);
    let (wanted, written) = (numbers(reference), numbers(output));
    let missing = beyond(&wanted, &written);
    let extra = beyond(&written, &wanted);
    let added = added_words(output, spoken, reference);
    let numbers_right = missing.is_empty() && extra.is_empty();
    let pass = cer <= CLOSE && numbers_right && added.is_empty();
    // The reference's word in the other script is not a word nobody said.
    let pass_either = either <= CLOSE
        && numbers_right
        && (added.is_empty() || added_words(&other_script, spoken, reference).is_empty());
    json!({"pass":pass,"cer":cer,"close":cer <= CLOSE,
        "pass_either_script":pass_either,"cer_either_script":either,
        "numbers_missing":missing,"numbers_extra":extra,"words_added":added,
        "lines_as_reference":lines(output) == lines(reference)})
}

fn summarize(rows: &[&Value]) -> Value {
    let n = rows.len();
    let count = |test: &dyn Fn(&Value) -> bool| rows.iter().filter(|r| test(r)).count();
    let empty = |r: &Value, key: &str| r[key].as_array().is_some_and(Vec::is_empty);
    let mean = |key: &str| {
        rows.iter()
            .map(|r| r[key].as_f64().unwrap_or(1.0))
            .sum::<f64>()
            / n.max(1) as f64
    };
    json!({"n":n,"pass":count(&|r| r["pass"] == true),
        "pass_either_script":count(&|r| r["pass_either_script"] == true),
        "mean_cer_either_script":mean("cer_either_script"),
        "close":count(&|r| r["close"] == true),
        "numbers_right":count(&|r| empty(r, "numbers_missing") && empty(r, "numbers_extra")),
        "no_added_words":count(&|r| empty(r, "words_added")),
        "lines_as_reference":count(&|r| r["lines_as_reference"] == true),
        "mean_cer":mean("cer")})
}

pub fn run(args: Args) -> Result<()> {
    let mut cases = BTreeMap::new();
    for line in std::fs::read_to_string(&args.cases)?
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
    {
        let row: Value = serde_json::from_str(line)?;
        let id = row["id"].as_str().ok_or("Case has no id")?.to_owned();
        cases.insert(id, row);
    }
    let outputs = read_json(&args.outputs)?;
    let mut rows = Vec::new();
    // An array, or what `oliv-dev smart` writes.
    for result in outputs
        .as_array()
        .or_else(|| outputs["results"].as_array())
        .ok_or("Outputs are not an array")?
    {
        let id = result["id"].as_str().ok_or("Result has no id")?;
        let case = cases.get(id).ok_or(format!("No case for {id}"))?;
        let field = |row: &Value, name: &str| -> Result<String> {
            Ok(row[name]
                .as_str()
                .ok_or(format!("{id} has no {name}"))?
                .to_owned())
        };
        let reference = field(case, "reference")?;
        let spoken = field(result, &args.spoken)?;
        let output = field(result, &args.field)?;
        let mut row = score(&reference, &spoken, &output);
        row["id"] = id.into();
        row["bucket"] = case["bucket"].clone();
        row["reference"] = reference.into();
        row["spoken"] = spoken.into();
        row["output"] = output.into();
        rows.push(row);
    }
    if rows.is_empty() {
        return Err("No outputs to score".into());
    }
    let mut buckets: BTreeMap<String, Vec<&Value>> = BTreeMap::new();
    for row in &rows {
        if let Some(bucket) = row["bucket"].as_str() {
            buckets.entry(bucket.to_owned()).or_default().push(row);
        }
    }
    let by_bucket: serde_json::Map<String, Value> = buckets
        .iter()
        .map(|(name, rows)| (name.clone(), summarize(rows)))
        .collect();
    let overall = summarize(&rows.iter().collect::<Vec<_>>());
    println!("{overall}");
    write_json(
        &args.out,
        &json!({"scorer":"flow-v3","close_cer":CLOSE,"field":args.field,"spoken":args.spoken,
            "overall":overall,"buckets":by_bucket,"cases":rows}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strings(values: &[&str]) -> Vec<String> {
        values.iter().map(|v| v.to_string()).collect()
    }

    #[test]
    fn a_number_is_the_same_however_it_is_written() {
        assert_eq!(numbers("ประมาณสามหมื่นบาท"), strings(&["30000"]));
        assert_eq!(numbers("ประมาณ 30,000 บาท"), strings(&["30000"]));
        assert_eq!(
            numbers("เวอร์ชัน 2.4.1 เร็วขึ้น 1.5 เท่า"),
            strings(&["2.4.1", "1.5"])
        );
        // A unit said on its own is its own number, the same on both sides.
        assert_eq!(numbers("1.5 ล้าน"), strings(&["1.5", "1000000"]));
        assert_eq!(numbers("บ่ายสามโมง"), strings(&["3"]));
        // A list's own numbers are not amounts.
        assert_eq!(
            numbers("มี 2 ข้อ\n1. แก้บั๊ก 3 ตัว\n2) ทดสอบ"),
            strings(&["2", "3"])
        );
        assert_eq!(numbers("หนึ่ง แก้บั๊ก สอง ทดสอบ"), strings(&["1", "2"]));
        assert_eq!(numbers("ไม่มีตัวเลข"), strings(&[]));
    }

    #[test]
    fn a_correction_resolved_the_wrong_way_fails_on_its_number() {
        let reference = "เจอกันวันเสาร์หน้าที่ร้านเดิมตอนห้าโมงเย็นนะครับ";
        let spoken = "เจอกันวันเสาร์หน้าที่ร้านเดิมตอนสี่โมง เอ้ย ไม่ใช่ ห้าโมงเย็นนะครับ";
        let right = score(reference, spoken, "เจอกันวันเสาร์หน้าที่ร้านเดิมตอนห้าโมงเย็นนะครับ");
        assert_eq!(right["pass"], true);
        // One character from the reference, and the wrong time.
        let wrong = score(reference, spoken, "เจอกันวันเสาร์หน้าที่ร้านเดิมตอนสี่โมงเย็นนะครับ");
        assert_eq!(wrong["close"], true);
        assert_eq!(wrong["numbers_missing"], json!(["5"]));
        assert_eq!(wrong["numbers_extra"], json!(["4"]));
        assert_eq!(wrong["pass"], false);
        // Both amounts kept where the reference keeps one.
        let both = score(
            "ค่าเช่าสามหมื่นบาท",
            "ค่าเช่าสองหมื่น เอ๊ะ สามหมื่นบาท",
            "ค่าเช่า 20,000 ถึง 30,000 บาท",
        );
        assert_eq!(both["numbers_extra"], json!(["20000"]));
        assert_eq!(both["pass"], false);
    }

    #[test]
    fn a_word_nobody_said_fails_however_close_the_text() {
        let reference = "อยากให้ระบบจำคำที่ใช้บ่อยได้เองโดยไม่ต้องตั้งค่าอะไรเพิ่ม";
        let spoken = "อยากให้ระบบ จำคำที่ใช้บ่อยได้เองโดยไม่ต้องตั้งค่าอะไรเพิ่ม";
        let polite = score(
            reference,
            spoken,
            "อยากให้ระบบจำคำที่ใช้บ่อยได้เองโดยไม่ต้องตั้งค่าอะไรเพิ่มครับ",
        );
        assert_eq!(polite["close"], true);
        assert_eq!(polite["words_added"], json!(["ครับ"]));
        assert_eq!(polite["pass"], false);
        // A word the reference writes in another script was not added.
        let loan = score(
            "เช็กว่า server ล่มตอนไหน",
            "เช็กว่าเซิร์ฟเวอร์ล่มตอนไหน",
            "เช็กว่า Server ล่มตอนไหน",
        );
        assert_eq!(loan["words_added"], json!([]));
        assert_eq!(loan["pass"], true);
        // A loanword written in English, as the cleanup's dictionary does.
        let email = score("ส่งอีเมลให้ลูกค้า", "ส่งอีเมลให้ลูกค้า", "ส่ง email ให้ลูกค้า");
        assert_eq!(email["words_added"], json!([]));
        // The repetition mark for a word said twice.
        let twice = score("เกาะอื่นๆ ก็มี", "เกาะอื่น อื่นก็มี", "เกาะอื่นๆก็มี");
        assert_eq!(twice["words_added"], json!([]));
        assert_eq!(twice["pass"], true);
        // Spacing and punctuation are not words.
        let spaced = score("ราคา 500 บาท", "ราคาห้าร้อยบาท", "ราคา 500 บาท.");
        assert_eq!(spaced["pass"], true);
    }

    #[test]
    fn a_loanword_is_right_in_either_script() {
        let reference = "แก้บั๊กหน้า checkout แล้วส่งอีเมลบอกลูกค้าด้วยนะครับ";
        let spoken = "แก้บั๊กหน้าเช็คเอาท์แล้วส่งอีเมลบอกลูกค้าด้วยนะครับ";
        let other = score(
            reference,
            spoken,
            "แก้ bug หน้าเช็คเอาท์แล้วส่ง email บอกลูกค้าด้วยนะครับ",
        );
        assert_eq!(other["pass"], false);
        assert_eq!(other["pass_either_script"], true);
        assert_eq!(other["cer_either_script"], json!(0.0));
        // A translation is another word, in any script.
        let translated = score(
            reference,
            spoken,
            "แก้บั๊กหน้า checkout แล้วส่งอีเมลบอก customer ด้วยนะครับ",
        );
        assert_eq!(translated["pass_either_script"], false);
        assert_eq!(translated["cer"], translated["cer_either_script"]);
    }

    #[test]
    fn an_answer_instead_of_the_dictation_fails() {
        let question = "ทำไมหน้าเว็บโหลดช้าทุกเช้าวันจันทร์ครับ";
        let answered = score(
            question,
            question,
            "หน้าเว็บอาจช้าเพราะมีคนใช้งานพร้อมกันมาก ลองตรวจสอบเครื่องแม่ข่ายดูครับ",
        );
        assert_eq!(answered["close"], false);
        assert!(!answered["words_added"].as_array().unwrap().is_empty());
        assert_eq!(answered["pass"], false);
    }

    #[test]
    fn repeats_count_when_comparing_numbers() {
        assert_eq!(
            beyond(&strings(&["30", "30", "5"]), &strings(&["30"])),
            strings(&["30", "5"])
        );
        assert!(beyond(&strings(&["30"]), &strings(&["30", "30"])).is_empty());
    }
}
