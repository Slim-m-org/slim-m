// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Text measuring and wrapping against the bundled font, and markdown reduced to plain text.

use std::sync::LazyLock;

use ttf_parser::Face;

use crate::packed::packed;

/// The bundled font's family name, the one the SVG names.
pub const FAMILY: &str = "IBM Plex Sans";

/// IBM Plex Sans Regular, under the SIL Open Font License (see `fonts/OFL.txt`).
pub static FONT_BYTES: LazyLock<Vec<u8>> = LazyLock::new(|| packed!("IBMPlexSans-Regular.ttf"));

static FACE: LazyLock<Option<Face<'static>>> = LazyLock::new(|| Face::parse(&FONT_BYTES, 0).ok());

/// The width of a glyph the font lacks, in ems.
const MISSING_ADVANCE: f32 = 0.55;

/// How far past a mark the markdown reduction looks for what closes it, so a hostile note stays linear.
const MAX_LABEL_SCAN: usize = 200;
const MAX_URL_SCAN: usize = 500;
const MAX_EMPHASIS_SCAN: usize = 200;

/// The font's ascent and descent in ems, descent positive.
pub fn ascent_descent() -> (f32, f32) {
    FACE.as_ref().map_or((1.0, 0.25), |face| {
        let units = f32::from(face.units_per_em());
        (
            f32::from(face.ascender()) / units,
            -f32::from(face.descender()) / units,
        )
    })
}

/// The advance of `c` in ems, from a table for ASCII and the font for the rest.
fn advance(c: char) -> f32 {
    static ASCII: LazyLock<[f32; 128]> = LazyLock::new(|| {
        let mut table = [MISSING_ADVANCE; 128];
        for (code, slot) in table.iter_mut().enumerate() {
            *slot = char::from_u32(code as u32).map_or(MISSING_ADVANCE, glyph_advance);
        }
        table
    });
    ASCII
        .get(c as usize)
        .copied()
        .unwrap_or_else(|| glyph_advance(c))
}

fn glyph_advance(c: char) -> f32 {
    let Some(face) = FACE.as_ref() else {
        return MISSING_ADVANCE;
    };
    face.glyph_index(c)
        .and_then(|g| face.glyph_hor_advance(g))
        .map_or(MISSING_ADVANCE, |a| {
            f32::from(a) / f32::from(face.units_per_em())
        })
}

/// The width of `text` at `size`, with no kerning.
pub fn width(text: &str, size: f32) -> f32 {
    text.chars().map(advance).sum::<f32>() * size
}

/// `text` wrapped to `max_width` at `size`, at most `max_lines` lines, the last ending in an ellipsis when text was cut.
///
/// One pass with a running width, and it stops as soon as it holds one line more than `max_lines`.
pub fn wrap(text: &str, size: f32, max_width: f32, max_lines: usize) -> Vec<String> {
    let mut lines = Vec::new();
    for paragraph in text.split('\n') {
        wrap_paragraph(
            paragraph.trim_end_matches('\r'),
            size,
            max_width,
            max_lines,
            &mut lines,
        );
        if lines.len() > max_lines {
            break;
        }
    }
    if lines.len() > max_lines {
        lines.truncate(max_lines);
        if let Some(last) = lines.last_mut() {
            *last = fit_with_ellipsis(last, size, max_width);
        }
    }
    lines
}

/// The line being built: its text, its width, and where its last space is with the width before it.
#[derive(Default)]
struct Row {
    text: String,
    width: f32,
    space: Option<(usize, f32)>,
}

impl Row {
    fn push(&mut self, c: char, advance: f32) {
        if c == ' ' {
            self.space = Some((self.text.len(), self.width));
        }
        self.text.push(c);
        self.width += advance;
    }

    /// Ends the row at its last space, keeping what followed it as the next row; false when it has no space.
    fn break_at_space(&mut self, size: f32, lines: &mut Vec<String>) -> bool {
        let Some((at, before)) = self.space else {
            return false;
        };
        let rest = self.text[at + 1..].to_owned();
        self.text.truncate(at);
        lines.push(std::mem::take(&mut self.text));
        self.width = (self.width - before - advance(' ') * size).max(0.0);
        self.text = rest;
        self.space = None;
        true
    }
}

fn wrap_paragraph(
    paragraph: &str,
    size: f32,
    max_width: f32,
    max_lines: usize,
    lines: &mut Vec<String>,
) {
    let mut row = Row::default();
    'chars: for c in paragraph.chars() {
        let step = advance(c) * size;
        while row.width + step > max_width && !row.text.is_empty() {
            if c == ' ' {
                lines.push(std::mem::take(&mut row.text));
                row = Row::default();
                if lines.len() > max_lines {
                    return;
                }
                continue 'chars;
            }
            if !row.break_at_space(size, lines) {
                lines.push(std::mem::take(&mut row.text));
                row = Row::default();
            }
            if lines.len() > max_lines {
                return;
            }
        }
        row.push(c, step);
    }
    lines.push(row.text);
}

/// `line` cut so it and an ellipsis fit `max_width`.
fn fit_with_ellipsis(line: &str, size: f32, max_width: f32) -> String {
    let ellipsis = advance('\u{2026}') * size;
    let (mut used, mut kept) = (0.0, String::new());
    for c in line.chars() {
        let step = advance(c) * size;
        if used + step + ellipsis > max_width {
            break;
        }
        used += step;
        kept.push(c);
    }
    kept.push('\u{2026}');
    kept
}

/// Markdown as plain text: marks dropped, bullets and task boxes kept as characters.
pub fn plain(markdown: &str) -> String {
    markdown
        .lines()
        .map(plain_line)
        .collect::<Vec<_>>()
        .join("\n")
}

fn plain_line(line: &str) -> String {
    let indent = line.len() - line.trim_start().len();
    let body = line.trim_start();
    let body = body
        .trim_start_matches('#')
        .trim_start_matches('>')
        .trim_start();
    let body = body
        .strip_prefix("- [ ] ")
        .map(|rest| format!("[ ] {rest}"))
        .or_else(|| {
            let ticked = body
                .strip_prefix("- [x] ")
                .or_else(|| body.strip_prefix("- [X] "));
            ticked.map(|rest| format!("[x] {rest}"))
        })
        .or_else(|| {
            ["- ", "* ", "+ "]
                .iter()
                .find_map(|bullet| body.strip_prefix(bullet))
                .map(|rest| format!("\u{2022} {rest}"))
        })
        .unwrap_or_else(|| body.to_owned());
    let inline = strip_inline(&body);
    format!("{}{inline}", " ".repeat(indent.min(8)))
}

fn strip_inline(text: &str) -> String {
    let text = strip_links(text);
    let text = ["**", "__", "~~", "`"]
        .iter()
        .fold(text, |acc, mark| acc.replace(mark, ""));
    strip_emphasis(&strip_emphasis(&text, '*'), '_')
}

/// `[label](url)` and `![alt](url)` as their label.
fn strip_links(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '[' || (chars[i] == '!' && chars.get(i + 1) == Some(&'[')) {
            let open = if chars[i] == '!' { i + 1 } else { i };
            if let Some((label, end)) = link_at(&chars, open) {
                out.push_str(&label);
                i = end;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

fn link_at(chars: &[char], open: usize) -> Option<(String, usize)> {
    let close =
        (open + 1..chars.len().min(open + 1 + MAX_LABEL_SCAN)).find(|&j| chars[j] == ']')?;
    if chars.get(close + 1) != Some(&'(') {
        return None;
    }
    let paren =
        (close + 2..chars.len().min(close + 2 + MAX_URL_SCAN)).find(|&j| chars[j] == ')')?;
    Some((chars[open + 1..close].iter().collect(), paren + 1))
}

/// Drops a pair of single `mark` characters that wrap a word, leaving lone ones such as `snake_case`.
fn strip_emphasis(text: &str, mark: char) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut drop = vec![false; chars.len()];
    let mut i = 0;
    while i < chars.len() {
        let closing = (chars[i] == mark && opens(&chars, i, mark))
            .then(|| {
                (i + 2..chars.len().min(i + 2 + MAX_EMPHASIS_SCAN))
                    .find(|&j| chars[j] == mark && closes(&chars, j, mark))
            })
            .flatten();
        if let Some(j) = closing {
            drop[i] = true;
            drop[j] = true;
            i = j;
        }
        i += 1;
    }
    chars
        .iter()
        .zip(&drop)
        .filter(|(_, dropped)| !**dropped)
        .map(|(c, _)| *c)
        .collect()
}

fn word_char(c: Option<&char>) -> bool {
    c.is_some_and(|c| c.is_alphanumeric())
}

fn opens(chars: &[char], at: usize, mark: char) -> bool {
    let before = at.checked_sub(1).and_then(|b| chars.get(b));
    let after = chars.get(at + 1);
    after.is_some_and(|c| !c.is_whitespace() && *c != mark) && (mark == '*' || !word_char(before))
}

fn closes(chars: &[char], at: usize, mark: char) -> bool {
    let before = chars.get(at - 1);
    let after = chars.get(at + 1);
    before.is_some_and(|c| !c.is_whitespace() && *c != mark) && (mark == '*' || !word_char(after))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_bundled_font_parses_and_measures() {
        assert!(FACE.is_some());
        let narrow = width("i", 20.0);
        let wide = width("W", 20.0);
        assert!(narrow > 0.0 && wide > narrow, "{narrow} {wide}");
    }

    #[test]
    fn wrapping_breaks_at_words_and_keeps_every_line_inside_the_width() {
        let lines = wrap(
            "the quick brown fox jumps over the lazy dog",
            18.0,
            120.0,
            20,
        );
        assert!(lines.len() > 2, "{lines:?}");
        assert!(lines.iter().all(|l| width(l, 18.0) <= 120.0), "{lines:?}");
    }

    #[test]
    fn a_word_wider_than_a_line_is_broken_and_overflow_ends_in_an_ellipsis() {
        let lines = wrap(&"w".repeat(80), 18.0, 100.0, 2);
        assert_eq!(lines.len(), 2);
        assert!(lines[1].ends_with('\u{2026}'), "{lines:?}");
    }

    #[test]
    fn wrapping_four_kib_is_linear_in_the_text() {
        let long_word = "w".repeat(4_096);
        let spaced = "ab cd ".repeat(680);
        let narrow = "x".repeat(4_096);
        let started = std::time::Instant::now();
        for text in [&long_word, &spaced, &narrow] {
            for width in [4.0, 300.0, 8_000.0] {
                let lines = wrap(text, 8.0, width, usize::MAX);
                assert!(!lines.is_empty());
            }
        }
        assert!(
            started.elapsed() < std::time::Duration::from_millis(60),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn wrapping_stops_at_the_line_limit() {
        let lines = wrap(&"w ".repeat(2_000), 8.0, 4.0, 3);
        assert_eq!(lines.len(), 3);
        assert!(lines[2].ends_with('\u{2026}'));
    }

    #[test]
    fn a_hostile_markdown_note_reduces_in_linear_time() {
        let started = std::time::Instant::now();
        let _ = plain(&"[".repeat(4_000));
        let _ = plain(&"*a ".repeat(1_300));
        assert!(
            started.elapsed() < std::time::Duration::from_millis(60),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn markdown_loses_its_marks() {
        let md =
            "# Title\n- [ ] todo\n- [x] done\n* **bold** and *em* and snake_case\n[site](http://x)";
        assert_eq!(
            plain(md),
            "Title\n[ ] todo\n[x] done\n\u{2022} bold and em and snake_case\nsite"
        );
    }
}
