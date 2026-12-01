// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Text measuring and wrapping against the bundled font, and markdown reduced to plain text.

use std::sync::LazyLock;

use ttf_parser::Face;

/// The bundled font's family name, the one the SVG names.
pub const FAMILY: &str = "IBM Plex Sans";

/// IBM Plex Sans Regular, under the SIL Open Font License (see `fonts/OFL.txt`).
pub const FONT_BYTES: &[u8] = include_bytes!("fonts/IBMPlexSans-Regular.ttf");

static FACE: LazyLock<Option<Face<'static>>> = LazyLock::new(|| Face::parse(FONT_BYTES, 0).ok());

/// The width of a glyph the font lacks, in ems.
const MISSING_ADVANCE: f32 = 0.55;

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

/// The width of `text` at `size`, with no kerning.
pub fn width(text: &str, size: f32) -> f32 {
    let Some(face) = FACE.as_ref() else {
        return text.chars().count() as f32 * size * MISSING_ADVANCE;
    };
    let units = f32::from(face.units_per_em());
    text.chars()
        .map(|c| {
            face.glyph_index(c)
                .and_then(|g| face.glyph_hor_advance(g))
                .map_or(MISSING_ADVANCE, |a| f32::from(a) / units)
        })
        .sum::<f32>()
        * size
}

/// `text` wrapped to `max_width` at `size`, at most `max_lines` lines, the last ending in an ellipsis when text was cut.
pub fn wrap(text: &str, size: f32, max_width: f32, max_lines: usize) -> Vec<String> {
    let mut lines = Vec::new();
    for paragraph in text.split('\n') {
        wrap_paragraph(
            paragraph.trim_end_matches('\r'),
            size,
            max_width,
            &mut lines,
        );
    }
    if lines.len() > max_lines {
        lines.truncate(max_lines);
        if let Some(last) = lines.last_mut() {
            *last = fit_with_ellipsis(last, size, max_width);
        }
    }
    lines
}

fn wrap_paragraph(paragraph: &str, size: f32, max_width: f32, lines: &mut Vec<String>) {
    let mut line = String::new();
    for word in paragraph.split(' ') {
        let candidate = if line.is_empty() {
            word.to_owned()
        } else {
            format!("{line} {word}")
        };
        if width(&candidate, size) <= max_width {
            line = candidate;
            continue;
        }
        if !line.is_empty() {
            lines.push(std::mem::take(&mut line));
        }
        line = break_long_word(word, size, max_width, lines);
    }
    lines.push(line);
}

/// Pushes the full rows of a word wider than a line and returns its remainder.
fn break_long_word(word: &str, size: f32, max_width: f32, lines: &mut Vec<String>) -> String {
    let mut row = String::new();
    for c in word.chars() {
        let mut next = row.clone();
        next.push(c);
        if !row.is_empty() && width(&next, size) > max_width {
            lines.push(std::mem::take(&mut row));
        }
        row.push(c);
    }
    row
}

fn fit_with_ellipsis(line: &str, size: f32, max_width: f32) -> String {
    let mut kept: Vec<char> = line.chars().collect();
    loop {
        let candidate: String = kept.iter().collect::<String>() + "\u{2026}";
        if kept.is_empty() || width(&candidate, size) <= max_width {
            return candidate;
        }
        kept.pop();
    }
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
    let close = (open + 1..chars.len()).find(|&j| chars[j] == ']')?;
    if chars.get(close + 1) != Some(&'(') {
        return None;
    }
    let paren = (close + 2..chars.len()).find(|&j| chars[j] == ')')?;
    Some((chars[open + 1..close].iter().collect(), paren + 1))
}

/// Drops a pair of single `mark` characters that wrap a word, leaving lone ones such as `snake_case`.
fn strip_emphasis(text: &str, mark: char) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut drop = vec![false; chars.len()];
    let mut i = 0;
    while i < chars.len() {
        let closing = (chars[i] == mark && opens(&chars, i, mark))
            .then(|| (i + 2..chars.len()).find(|&j| chars[j] == mark && closes(&chars, j, mark)))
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
    fn markdown_loses_its_marks() {
        let md =
            "# Title\n- [ ] todo\n- [x] done\n* **bold** and *em* and snake_case\n[site](http://x)";
        assert_eq!(
            plain(md),
            "Title\n[ ] todo\n[x] done\n\u{2022} bold and em and snake_case\nsite"
        );
    }
}
