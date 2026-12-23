// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What stands around the parts of a form, while it passes: how its lines end and how long it is.
//!
//! DiscordPHP ends lines with a bare line feed and Discord takes that, but the form's reader knows
//! only the ending the standard asks for, so those lines are given it. What is in the parts is
//! passed on as it is, and what is around them is as short as libraries make it.

use axum::body::Bytes;

/// The most that may stand before the first boundary, or between one and what the part holds.
const AROUND_MAX: usize = 16 * 1024;
/// Ten files and the body, and room for a few more fields.
const PARTS_MAX: usize = 32;

/// There is more of the form than any library sends.
#[derive(Debug, PartialEq, Eq)]
pub(super) struct TooMuch;

enum At {
    /// Before the first boundary.
    Start,
    /// In the line of a boundary or in one of a header.
    Line(Line),
    /// In what a part holds.
    Part,
}

#[derive(Clone, Copy)]
struct Line {
    /// How many came after the boundary's own.
    number: usize,
    seen: Seen,
}

/// What was in a line until the last piece ended.
#[derive(Clone, Copy, PartialEq)]
enum Seen {
    Nothing,
    Return,
    Text { ends_in_return: bool },
}

pub(super) struct LineEnds {
    boundary: Vec<u8>,
    /// What ends a part: the form's own line ending and the boundary. Empty until the first line
    /// has shown how lines end.
    end: Vec<u8>,
    at: At,
    /// What may be the beginning of `end`, or of the first boundary.
    held: Vec<u8>,
    /// How much has passed since the last part.
    around: usize,
    boundaries: usize,
}

impl LineEnds {
    pub(super) fn new(boundary: &str) -> Self {
        Self {
            boundary: format!("--{boundary}").into_bytes(),
            end: Vec::new(),
            at: At::Start,
            held: Vec::new(),
            around: 0,
            boundaries: 0,
        }
    }

    /// The next piece of the form as its reader wants it. What is held back at the end of the
    /// form belongs to one that is cut off, which the reader refuses in any case.
    pub(super) fn pass(&mut self, piece: &[u8]) -> Result<Bytes, TooMuch> {
        let mut left = std::mem::take(&mut self.held);
        left.extend_from_slice(piece);
        let mut out = Vec::with_capacity(left.len() + self.end.len() + 1);
        let mut left = left.as_slice();
        while !left.is_empty() {
            let before = left.len();
            left = match self.at {
                At::Start => self.start(left, &mut out),
                At::Line(line) => self.line(left, line, &mut out),
                At::Part => {
                    self.around = 0;
                    left = self.part(left, &mut out);
                    continue;
                }
            };
            self.around += before - left.len() - self.held.len();
            // The last boundary begins no part.
            if self.around > AROUND_MAX || self.boundaries > PARTS_MAX + 1 {
                return Err(TooMuch);
            }
        }
        Ok(out.into())
    }

    fn after_boundary(&mut self) {
        self.boundaries += 1;
        self.at = At::Line(Line {
            number: 0,
            seen: Seen::Text {
                ends_in_return: false,
            },
        });
    }

    /// Up to the first boundary, wherever it stands, as the form's reader looks for it.
    fn start<'a>(&mut self, left: &'a [u8], out: &mut Vec<u8>) -> &'a [u8] {
        let size = self.boundary.len();
        let mut places = left.windows(size);
        if let Some(at) = places.position(|some| some == self.boundary) {
            out.extend_from_slice(&left[..at + size]);
            self.after_boundary();
            return &left[at + size..];
        }
        let (sure, open) = left.split_at(left.len().saturating_sub(size - 1));
        out.extend_from_slice(sure);
        self.held = open.to_vec();
        &[]
    }

    /// Up to the end of the line. An empty one is the last before what the part holds.
    fn line<'a>(&mut self, left: &'a [u8], at: Line, out: &mut Vec<u8>) -> &'a [u8] {
        let feed = left.iter().position(|&byte| byte == b'\n');
        let line = &left[..feed.unwrap_or(left.len())];
        out.extend_from_slice(line);
        let seen = match (at.seen, line) {
            (seen, []) => seen,
            (Seen::Nothing, b"\r") => Seen::Return,
            _ => Seen::Text {
                ends_in_return: line.ends_with(b"\r"),
            },
        };
        let Some(feed) = feed else {
            self.at = At::Line(Line { seen, ..at });
            return &[];
        };
        let ends_in_return = matches!(
            seen,
            Seen::Return
                | Seen::Text {
                    ends_in_return: true
                }
        );
        out.extend_from_slice(if ends_in_return { b"\n" } else { b"\r\n" });
        if self.end.is_empty() {
            let ending: &[u8] = if ends_in_return { b"\r\n" } else { b"\n" };
            self.end = [ending, &self.boundary].concat();
        }
        let is_empty = matches!(seen, Seen::Nothing | Seen::Return);
        // The reader looks for two endings after the boundary's own: an empty first line ends nothing.
        self.at = match is_empty && at.number > 1 {
            true => At::Part,
            false => At::Line(Line {
                number: at.number + 1,
                seen: Seen::Nothing,
            }),
        };
        &left[feed + 1..]
    }

    /// Up to the next boundary. Every other line ending is the part's own.
    fn part<'a>(&mut self, left: &'a [u8], out: &mut Vec<u8>) -> &'a [u8] {
        let first = self.end[0];
        let starts = left.iter().enumerate().filter(|(_, byte)| **byte == first);
        for (at, _) in starts {
            let rest = &left[at..];
            if rest.starts_with(&self.end) {
                out.extend_from_slice(&left[..at]);
                out.extend_from_slice(b"\r\n");
                out.extend_from_slice(&self.boundary);
                self.after_boundary();
                return &rest[self.end.len()..];
            }
            if self.end.starts_with(rest) {
                out.extend_from_slice(&left[..at]);
                self.held = rest.to_vec();
                return &[];
            }
        }
        out.extend_from_slice(left);
        &[]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn passed(form: &[u8], step: usize) -> Vec<u8> {
        let mut ends = LineEnds::new("--b");
        let pieces = form.chunks(step);
        let pieces = pieces.map(|piece| ends.pass(piece).unwrap());
        pieces.collect::<Vec<_>>().concat()
    }

    #[test]
    fn only_the_lines_around_the_parts_change_however_the_form_is_cut() {
        let file = b"one\n\ntwo\r\n\n--\n----a\r\r";
        let build = |end: &str| {
            let mut form = format!("----b{end}A: 1{end}B: 2{end}{end}").into_bytes();
            form.extend_from_slice(file);
            form.extend_from_slice(
                format!("{end}----b{end}C: 3{end}{end}{end}----b--{end}").as_bytes(),
            );
            form
        };
        let (bare, right) = (build("\n"), build("\r\n"));
        for step in 1..=bare.len() {
            assert_eq!(passed(&bare, step), right, "in pieces of {step}");
            assert_eq!(passed(&right, step), right, "in pieces of {step}");
        }
    }

    #[test]
    fn a_header_that_ends_right_in_a_form_that_does_not_stays() {
        for step in 1..9 {
            let mixed = passed(b"----b\nA: 1\r\n\r\nx\n----b--", step);
            assert_eq!(mixed, b"----b\r\nA: 1\r\n\r\nx\r\n----b--", "{step}");
        }
    }

    #[test]
    fn a_bare_line_feed_before_the_boundary_ends_no_part_of_a_right_form() {
        let form = b"----b\r\nA: 1\r\n\r\nx\n----b\ny\r\n----b--\r\n";
        for step in 1..=form.len() {
            assert_eq!(passed(form, step), form, "in pieces of {step}");
        }
    }

    #[test]
    fn what_is_around_the_parts_is_limited_and_what_is_in_them_is_not() {
        let long = "x".repeat(AROUND_MAX);
        for end in ["\n", "\r\n"] {
            let header = format!("----b{end}A: {long}");
            let lines = format!("----b{end}{}", format!("A: 1{end}").repeat(AROUND_MAX / 5));
            for form in [
                format!("{long}{long}"),
                format!("----b{long}"),
                header,
                lines,
            ] {
                for step in [7, 1000, form.len()] {
                    let mut ends = LineEnds::new("--b");
                    let mut pieces = form.as_bytes().chunks(step);
                    let is_refused = pieces.any(|piece| ends.pass(piece).is_err());
                    assert!(is_refused, "{:?} in pieces of {step}", &form[..12]);
                }
            }
            let tiny = format!("----b{end}A:{end}{end}{end}");
            let mut ends = LineEnds::new("--b");
            let full = tiny.repeat(PARTS_MAX) + "----b--";
            assert!(ends.pass(full.as_bytes()).is_ok(), "{PARTS_MAX} parts");
            for step in [7, 1000, 1 << 20] {
                let mut ends = LineEnds::new("--b");
                let many = tiny.repeat(PARTS_MAX + 2);
                let is_refused = many.as_bytes().chunks(step).any(|p| ends.pass(p).is_err());
                assert!(is_refused, "too many parts in pieces of {step}");
            }
            let part = format!("----b{end}A: 1{end}{end}{long}{end}");
            let form = format!("{}----b--", part.repeat(9));
            let right = form.replace(end, "\r\n");
            assert_eq!(passed(form.as_bytes(), 999), right.as_bytes());
        }
    }

    /// What the form's reader takes for the parts, or `None` for what it refuses.
    async fn as_read(form: Vec<Bytes>) -> Option<usize> {
        let form = futures_util::stream::iter(form.into_iter().map(Ok::<_, std::io::Error>));
        let (mut form, mut size) = (multer::Multipart::new(form, "b"), 0);
        while let Some(part) = form.next_field().await.ok()? {
            size += part.bytes().await.ok()?.len();
        }
        Some(size)
    }

    /// The two have to agree on where a part is.
    #[tokio::test]
    async fn a_part_begins_and_ends_here_where_it_does_for_the_reader() {
        let words = [
            "\r", "\n", "\r\n", "\r\n\r\n", "\n\n", "--b", "--b", "A: 1", "x", "--", " ",
        ];
        let (mut state, mut read) = (7_u64, 0);
        for _ in 0..200_000 {
            let mut form = b"--b".to_vec();
            for _ in 0..14 {
                state = state
                    .wrapping_mul(6_364_136_223_846_793_005)
                    .wrapping_add(1);
                form.extend_from_slice(words[(state >> 33) as usize % words.len()].as_bytes());
            }
            form.extend_from_slice(b"\r\n--b--");
            let (mut ends, mut passed, mut in_parts) = (LineEnds::new("b"), Vec::new(), 0);
            for (at, byte) in form.chunks(1).enumerate() {
                let was_in_part = matches!(ends.at, At::Part);
                let piece = ends.pass(byte).unwrap();
                if was_in_part {
                    in_parts += piece.len();
                    if !matches!(ends.at, At::Part) {
                        in_parts -= "\r\n--b".len();
                    }
                }
                passed.push(piece);
                // The last boundary, behind which the reader reads nothing.
                let is_behind_boundary = form[..=at].ends_with(b"--b") && ends.held.is_empty();
                let is_last = is_behind_boundary && form[at + 1..].starts_with(b"--");
                if is_last && matches!(ends.at, At::Line(Line { number: 0, .. })) {
                    passed.push(Bytes::from_static(b"--"));
                    break;
                }
            }
            if let Some(size) = as_read(passed).await {
                read += 1;
                assert_eq!(size, in_parts, "{:?}", String::from_utf8_lossy(&form));
            }
        }
        assert!(read > 1000, "only {read} forms could be read");
    }
}
