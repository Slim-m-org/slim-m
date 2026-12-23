// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Forms whose lines end with a bare line feed, as DiscordPHP sends them and Discord takes them.
//!
//! The form's reader knows only the ending the standard asks for. So the lines around the parts
//! are given that ending while they pass, and what is in the parts is passed on as it is. The
//! first line says which kind of form it is; one with the right endings is not touched.

use axum::body::Bytes;

enum At {
    /// Before the end of the first line.
    Start,
    /// In a line of the kind a header is, and whether anything is in it yet.
    Line { is_empty: bool, after_return: bool },
    /// In what a part holds.
    Part,
    /// In a form that needs nothing.
    Whole,
}

pub(super) struct LineEnds {
    /// What ends a part: a line feed and the boundary.
    end: Vec<u8>,
    at: At,
    /// What may be the beginning of `end`, or of the first line.
    held: Vec<u8>,
}

impl LineEnds {
    pub(super) fn new(boundary: &str) -> Self {
        Self {
            end: format!("\n--{boundary}").into_bytes(),
            at: At::Start,
            held: Vec::new(),
        }
    }

    /// The next piece of the form as its reader wants it. What is held back at the end of the
    /// form belongs to one that is cut off, which the reader refuses in any case.
    pub(super) fn pass(&mut self, piece: Bytes) -> Bytes {
        if matches!(self.at, At::Whole) {
            return piece;
        }
        let mut left = std::mem::take(&mut self.held);
        left.extend_from_slice(&piece);
        let mut out = Vec::with_capacity(left.len() + self.end.len());
        let mut left = left.as_slice();
        while !left.is_empty() {
            left = match self.at {
                At::Start => self.start(left, &mut out),
                At::Line { .. } => self.line(left, &mut out),
                At::Part => self.part(left, &mut out),
                At::Whole => {
                    out.extend_from_slice(left);
                    &[]
                }
            };
        }
        out.into()
    }

    fn start<'a>(&mut self, left: &'a [u8], out: &mut Vec<u8>) -> &'a [u8] {
        let first = &self.end[1..];
        if left.len() <= first.len() && first.starts_with(left) {
            self.held = left.to_vec();
            return &[];
        }
        let is_bare = left.starts_with(first) && left[first.len()] == b'\n';
        if !is_bare {
            self.at = At::Whole;
            return left;
        }
        out.extend_from_slice(first);
        self.at = At::Line {
            is_empty: false,
            after_return: false,
        };
        &left[first.len()..]
    }

    /// Up to the end of the line. An empty one is the last before what the part holds.
    fn line<'a>(&mut self, left: &'a [u8], out: &mut Vec<u8>) -> &'a [u8] {
        let At::Line {
            mut is_empty,
            mut after_return,
        } = self.at
        else {
            return left;
        };
        let Some(feed) = left.iter().position(|&byte| byte == b'\n') else {
            after_return = left.ends_with(b"\r");
            is_empty &= left == b"\r";
            out.extend_from_slice(left);
            self.at = At::Line {
                is_empty,
                after_return,
            };
            return &[];
        };
        let line = &left[..feed];
        out.extend_from_slice(line);
        let has_return = line.ends_with(b"\r") || line.is_empty() && after_return;
        out.extend_from_slice(if has_return { b"\n" } else { b"\r\n" });
        self.at = match is_empty && (line.is_empty() || line == b"\r") {
            true => At::Part,
            false => At::Line {
                is_empty: true,
                after_return: false,
            },
        };
        &left[feed + 1..]
    }

    /// Up to the next boundary. Every other line feed is the part's own.
    fn part<'a>(&mut self, left: &'a [u8], out: &mut Vec<u8>) -> &'a [u8] {
        let feeds = left.iter().enumerate().filter(|(_, byte)| **byte == b'\n');
        for (at, _) in feeds {
            let rest = &left[at..];
            if rest.starts_with(&self.end) {
                out.extend_from_slice(&left[..at]);
                out.push(b'\r');
                out.extend_from_slice(&self.end);
                self.at = At::Line {
                    is_empty: false,
                    after_return: false,
                };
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
        let pieces = pieces.map(|piece| ends.pass(Bytes::copy_from_slice(piece)));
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
    fn what_is_no_form_passes_as_it_is() {
        for other in [&b"{}\n"[..], b"----c\nA: 1\n\n", b"----b--"] {
            assert_eq!(passed(other, 100), other);
        }
    }
}
