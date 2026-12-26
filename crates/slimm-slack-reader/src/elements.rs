// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The parts of a JSON list one after the other. A list of any length takes the memory of its
//! largest part, and a part that is broken or too large takes nothing but itself along.

use std::io::{self, BufRead, BufReader, Read};

use serde_json::Value;

/// What stands at one place of the list.
#[derive(Debug, PartialEq)]
pub enum Part {
    Value(Value),
    /// It could not be read, or is larger than anything real.
    Unreadable,
}

/// Whether the whole of a file could be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ending {
    Whole,
    CutOff,
}

#[derive(Default)]
struct Scan {
    part: Vec<u8>,
    is_too_large: bool,
    depth: u32,
    in_text: bool,
    is_escaped: bool,
    has_begun: bool,
}

/// Calls `found` with every part of the list in `from`. A file that is no list has none.
pub fn each<E: From<io::Error>>(
    from: impl Read,
    largest: usize,
    mut found: impl FnMut(Part) -> Result<(), E>,
) -> Result<Ending, E> {
    let mut reader = BufReader::with_capacity(64 << 10, from);
    let mut scan = Scan::default();
    loop {
        let bytes = match reader.fill_buf() {
            Ok(bytes) => bytes,
            Err(err) if err.kind() == io::ErrorKind::InvalidData => return Ok(Ending::CutOff),
            Err(err) if err.kind() == io::ErrorKind::UnexpectedEof => return Ok(Ending::CutOff),
            Err(err) => return Err(err.into()),
        };
        if bytes.is_empty() {
            return Ok(Ending::CutOff);
        }
        let read = bytes.len();
        for &byte in bytes {
            if !scan.has_begun {
                match byte {
                    b'[' => scan.has_begun = true,
                    // Blanks, and the mark some programs put before a text.
                    b' ' | b'\n' | b'\r' | b'\t' | 0xef | 0xbb | 0xbf => {}
                    _ => return Ok(Ending::CutOff),
                }
                continue;
            }
            let is_end = scan.depth == 0 && !scan.in_text && byte == b']';
            if is_end || scan.depth == 0 && !scan.in_text && byte == b',' {
                if let Some(part) = scan.take() {
                    found(part)?;
                }
                if is_end {
                    // To the end, because only there it shows whether the file is damaged.
                    let rest = io::copy(&mut reader, &mut io::sink());
                    return Ok(rest.map_or(Ending::CutOff, |_| Ending::Whole));
                }
                continue;
            }
            scan.add(byte, largest);
        }
        reader.consume(read);
    }
}

impl Scan {
    fn add(&mut self, byte: u8, largest: usize) {
        if self.in_text {
            match byte {
                _ if self.is_escaped => self.is_escaped = false,
                b'\\' => self.is_escaped = true,
                b'"' => self.in_text = false,
                _ => {}
            }
        } else {
            match byte {
                b'"' => self.in_text = true,
                b'{' | b'[' => self.depth += 1,
                b'}' | b']' => self.depth = self.depth.saturating_sub(1),
                _ => {}
            }
        }
        if self.part.len() < largest {
            self.part.push(byte);
        } else {
            self.is_too_large = true;
        }
    }

    fn take(&mut self) -> Option<Part> {
        let is_too_large = std::mem::take(&mut self.is_too_large);
        let bytes = std::mem::take(&mut self.part);
        if bytes.iter().all(u8::is_ascii_whitespace) {
            return None;
        }
        if is_too_large {
            return Some(Part::Unreadable);
        }
        // An odd byte in somebody's name is no reason to lose what they said.
        let text = String::from_utf8_lossy(&bytes);
        Some(serde_json::from_str(&text).map_or(Part::Unreadable, Part::Value))
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn all(text: &[u8], largest: usize) -> (Vec<Part>, Ending) {
        let mut parts = Vec::new();
        let ending = each(text, largest, |part| {
            parts.push(part);
            Ok::<_, io::Error>(())
        });
        (parts, ending.unwrap())
    }

    #[test]
    fn every_part_comes_by_itself() {
        let (parts, ending) = all(br#" [ {"a":"],\"[{"}, [1,2] ,3 ] "#, 100);
        let wanted = [json!({ "a": "],\"[{" }), json!([1, 2]), json!(3)];
        assert_eq!(parts, wanted.map(Part::Value));
        assert_eq!(ending, Ending::Whole);
        assert_eq!(all(b"\xef\xbb\xbf[]", 100), (vec![], Ending::Whole));
    }

    #[test]
    fn a_broken_or_huge_part_leaves_the_others() {
        let text = br#"[{"a":1},{"b":tru},{"c":"xxxxxxxxxxxxxxxxxxxxxxxxxx"},{"d":"\xff"}]"#;
        let (parts, _) = all(text, 20);
        assert_eq!(parts[0], Part::Value(json!({ "a": 1 })));
        assert_eq!(parts[1..3], [Part::Unreadable, Part::Unreadable]);
        assert_eq!(parts[3], Part::Unreadable, "that escape is none");
        let odd = [b"[{\"d\":\"", &[0xff][..], b"\"}]"].concat();
        assert_eq!(all(&odd, 50).0, [Part::Value(json!({ "d": "\u{fffd}" }))]);
    }

    #[test]
    fn what_is_cut_off_or_no_list_says_so() {
        assert_eq!(all(br#"[{"a":1},{"b""#, 100).1, Ending::CutOff);
        assert_eq!(all(br#"{"ok":false}"#, 100), (vec![], Ending::CutOff));
        assert_eq!(all(b"", 100), (vec![], Ending::CutOff));
    }
}
