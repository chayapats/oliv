//! SentencePiece decoding (ids to text) for the OpenSpeech tokenizer, read
//! straight from its `tokenizer.model`. Only decoding is needed: the model
//! writes ids, nothing here ever encodes text.
//!
//! The rules are SentencePiece's own `Decode` (library 0.2): control pieces
//! are invisible, byte pieces (`<0xXX>`) are joined and read as UTF-8 with
//! each byte that does not start a valid character written as U+FFFD, `▁` is
//! a space, and the first word's leading `▁` is dropped.

const SPACE: &str = "\u{2581}";
const REPLACEMENT: char = '\u{FFFD}';

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Normal,
    Unknown,
    Control,
    Byte(u8),
}

#[derive(Debug)]
pub struct Tokenizer {
    pieces: Vec<(String, Kind)>,
    strip_first_space: bool,
    remove_extra_whitespaces: bool,
    unk_surface: String,
}

struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn varint(&mut self) -> Result<u64, String> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = *self
                .data
                .get(self.pos)
                .ok_or("tokenizer: truncated varint")?;
            self.pos += 1;
            value |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err("tokenizer: varint too long".into())
    }

    fn bytes(&mut self, n: usize) -> Result<&'a [u8], String> {
        let end = self.pos.checked_add(n).filter(|e| *e <= self.data.len());
        let end = end.ok_or("tokenizer: truncated field")?;
        let out = &self.data[self.pos..end];
        self.pos = end;
        Ok(out)
    }

    /// Next (field number, wire type) and the field's payload: the varint
    /// value, or the bytes of a length-delimited / fixed-width field.
    fn field(&mut self) -> Result<Option<(u64, Field<'a>)>, String> {
        if self.pos >= self.data.len() {
            return Ok(None);
        }
        let key = self.varint()?;
        let field = match key & 7 {
            0 => Field::Varint(self.varint()?),
            1 => Field::Bytes(self.bytes(8)?),
            2 => {
                let n = usize::try_from(self.varint()?).map_err(|_| "tokenizer: bad length")?;
                Field::Bytes(self.bytes(n)?)
            }
            5 => Field::Bytes(self.bytes(4)?),
            _ => return Err("tokenizer: unsupported wire type".into()),
        };
        Ok(Some((key >> 3, field)))
    }
}

enum Field<'a> {
    Varint(u64),
    Bytes(&'a [u8]),
}

fn byte_piece(piece: &str) -> Option<u8> {
    let hex = piece.strip_prefix("<0x")?.strip_suffix('>')?;
    (hex.len() == 2).then(|| u8::from_str_radix(hex, 16).ok())?
}

impl Tokenizer {
    pub fn from_file(path: &std::path::Path) -> Result<Self, String> {
        let data = std::fs::read(path).map_err(|e| format!("tokenizer: {e}"))?;
        Self::from_bytes(&data)
    }

    /// A `ModelProto`: pieces (field 1), trainer spec (2: `unk_surface` is
    /// field 44), normalizer spec (3: `add_dummy_prefix` 3,
    /// `remove_extra_whitespaces` 4, both true unless written).
    pub fn from_bytes(data: &[u8]) -> Result<Self, String> {
        let mut pieces = Vec::new();
        let (mut dummy_prefix, mut remove_extra) = (true, true);
        let mut unk_surface = " \u{2047} ".to_string();
        let mut model = Reader { data, pos: 0 };
        while let Some((number, field)) = model.field()? {
            let Field::Bytes(body) = field else { continue };
            let mut inner = Reader { data: body, pos: 0 };
            match number {
                1 => {
                    let (mut piece, mut kind) = (String::new(), 1u64);
                    while let Some((n, f)) = inner.field()? {
                        match (n, f) {
                            (1, Field::Bytes(b)) => {
                                piece = String::from_utf8(b.to_vec())
                                    .map_err(|_| "tokenizer: piece is not UTF-8")?
                            }
                            (3, Field::Varint(v)) => kind = v,
                            _ => {}
                        }
                    }
                    let kind = match kind {
                        2 => Kind::Unknown,
                        3 => Kind::Control,
                        6 => Kind::Byte(byte_piece(&piece).ok_or("tokenizer: bad byte piece")?),
                        // NORMAL, USER_DEFINED and UNUSED all decode as their text.
                        _ => Kind::Normal,
                    };
                    pieces.push((piece, kind));
                }
                2 => {
                    while let Some((n, f)) = inner.field()? {
                        if let (44, Field::Bytes(b)) = (n, f) {
                            unk_surface = String::from_utf8(b.to_vec())
                                .map_err(|_| "tokenizer: bad unk surface")?;
                        }
                    }
                }
                3 => {
                    while let Some((n, f)) = inner.field()? {
                        match (n, f) {
                            (3, Field::Varint(v)) => dummy_prefix = v != 0,
                            (4, Field::Varint(v)) => remove_extra = v != 0,
                            _ => {}
                        }
                    }
                }
                _ => {}
            }
        }
        if pieces.is_empty() {
            return Err("tokenizer: no pieces".into());
        }
        Ok(Self {
            pieces,
            strip_first_space: dummy_prefix || remove_extra,
            remove_extra_whitespaces: remove_extra,
            unk_surface,
        })
    }

    pub fn len(&self) -> usize {
        self.pieces.len()
    }

    pub fn is_empty(&self) -> bool {
        self.pieces.is_empty()
    }

    /// Joined byte pieces as text: each valid UTF-8 character as itself, each
    /// byte that does not start one as U+FFFD.
    fn flush_bytes(bytes: &mut Vec<u8>, out: &mut String) -> bool {
        let start = out.len();
        let mut pos = 0;
        while pos < bytes.len() {
            let width = match bytes[pos] {
                0x00..=0x7f => 1,
                0xc0..=0xdf => 2,
                0xe0..=0xef => 3,
                0xf0..=0xf7 => 4,
                _ => 0,
            };
            match bytes
                .get(pos..pos + width)
                .filter(|_| width > 0)
                .map(std::str::from_utf8)
            {
                Some(Ok(text)) => {
                    out.push_str(text);
                    pos += width;
                }
                _ => {
                    out.push(REPLACEMENT);
                    pos += 1;
                }
            }
        }
        bytes.clear();
        out.len() > start
    }

    /// Ids to text. Ids past the tokenizer (the model's padded rows) are
    /// skipped.
    pub fn decode(&self, ids: &[u32]) -> String {
        let mut out = String::new();
        let mut bytes = Vec::new();
        let mut first = true;
        for &id in ids {
            let Some((piece, kind)) = self.pieces.get(id as usize) else {
                continue;
            };
            if let Kind::Byte(b) = kind {
                bytes.push(*b);
                continue;
            }
            if Self::flush_bytes(&mut bytes, &mut out) {
                first = false;
            }
            let (text, had_space) = match kind {
                Kind::Control => (String::new(), false),
                Kind::Unknown => (self.unk_surface.clone(), false),
                _ => {
                    let mut p = piece.as_str();
                    let mut had_space = false;
                    if first
                        && self.strip_first_space
                        && let Some(rest) = p.strip_prefix(SPACE)
                    {
                        p = rest;
                        had_space = !self.remove_extra_whitespaces;
                    }
                    (p.replace(SPACE, " "), had_space)
                }
            };
            if first && (!text.is_empty() || had_space) {
                first = false;
            }
            out.push_str(&text);
        }
        Self::flush_bytes(&mut bytes, &mut out);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Decode parity with the SentencePiece library on its own cases:
    /// `OLIV_OPENSPEECH_SP_CASES` = a JSON list of {"ids", "text"} written by
    /// `sp.decode`, `OLIV_OPENSPEECH_TOKENIZER` = the model's tokenizer.model.
    #[test]
    #[ignore = "needs the model's tokenizer and a case file made by the SentencePiece library"]
    fn decodes_as_the_sentencepiece_library() {
        let model = std::env::var("OLIV_OPENSPEECH_TOKENIZER").unwrap();
        let cases = std::env::var("OLIV_OPENSPEECH_SP_CASES").unwrap();
        let tok = Tokenizer::from_file(std::path::Path::new(&model)).unwrap();
        let cases: serde_json::Value =
            serde_json::from_slice(&std::fs::read(cases).unwrap()).unwrap();
        let mut wrong = 0;
        for case in cases.as_array().unwrap() {
            let ids: Vec<u32> = case["ids"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v.as_u64().unwrap() as u32)
                .collect();
            if tok.decode(&ids) != case["text"].as_str().unwrap() {
                if wrong < 5 {
                    eprintln!("{ids:?}: {:?} != {:?}", tok.decode(&ids), case["text"]);
                }
                wrong += 1;
            }
        }
        assert_eq!(
            wrong,
            0,
            "{wrong} of {} cases differ",
            cases.as_array().unwrap().len()
        );
    }

    #[test]
    fn invalid_bytes_become_one_replacement_each() {
        let mut out = String::new();
        Tokenizer::flush_bytes(&mut vec![0xe0, 0xb8], &mut out);
        assert_eq!(out, "\u{FFFD}\u{FFFD}");
        out.clear();
        Tokenizer::flush_bytes(&mut vec![0xe0, 0xb8, 0x81, b'a'], &mut out);
        assert_eq!(out, "\u{0E01}a");
    }
}
