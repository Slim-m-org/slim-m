// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding fenced code blocks in a message body, by the same rules the client
//! renders them with (`message_fences.dart`), so block `n` here is the block
//! a viewer sees as `n`. Both sides assert against
//! `tests/fixtures/code_fence_vectors.json`; change one and the other's test
//! fails.
//!
//! Marks on lines of their own are paired first. What is left is read as
//! Discord reads it, where a block opens and closes anywhere in a line.

const FENCE: &str = "```";

/// Whitespace as the client's regex engine reads `\s`, which is wider than
/// `char::is_whitespace` (it takes U+FEFF and leaves out U+0085).
fn is_fence_space(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\u{0B}' | '\u{0C}' | '\r' | ' ' | '\u{A0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200A}'
                | '\u{2028}'
                | '\u{2029}'
                | '\u{202F}'
                | '\u{205F}'
                | '\u{3000}'
                | '\u{FEFF}'
    )
}

fn is_language_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, '_' | '+' | '#' | '-')
}

/// The language token when `line` opens a fence, `Some("")` when unlabelled.
fn fence_open(line: &str) -> Option<&str> {
    let rest = line.strip_prefix("```")?;
    let token_len = rest
        .char_indices()
        .find(|(_, c)| !is_language_char(*c))
        .map_or(rest.len(), |(i, _)| i);
    let (token, tail) = rest.split_at(token_len);
    tail.chars().all(is_fence_space).then_some(token)
}

fn is_fence_close(line: &str) -> bool {
    line.strip_prefix("```")
        .is_some_and(|rest| rest.chars().all(is_fence_space))
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct FencedBlock {
    pub language: Option<String>,
    pub code: String,
}

/// A block and the bytes it takes up, both marks included.
struct Span {
    start: usize,
    end: usize,
    block: FencedBlock,
}

/// An opening fence with no closing fence after it is plain text, not a block.
fn fence_spans(content: &str) -> Vec<Span> {
    let mut spans = Vec::new();
    let mut from = 0;
    for whole in whole_line_spans(content) {
        inline_spans(content, from..whole.start, &mut spans);
        from = whole.end;
        spans.push(whole);
    }
    inline_spans(content, from..content.len(), &mut spans);
    spans
}

/// Whether a block that opened above ends in the text of this line.
fn ends_in_a_close(line: &str) -> bool {
    let line = line.trim_end_matches(is_fence_space);
    line.find(FENCE)
        .is_some_and(|at| at > 0 && at + FENCE.len() == line.len())
}

/// The blocks whose two marks have a line each to themselves.
fn whole_line_spans(content: &str) -> Vec<Span> {
    let mut at = 0;
    let lines = content.split('\n').map(|line| {
        let start = at;
        at += line.len() + 1;
        (start, line)
    });
    let mut spans = Vec::new();
    let mut open: Option<(usize, usize, &str)> = None;
    for (start, line) in lines {
        match open {
            None => {
                open = fence_open(line).map(|token| (start, start + line.len() + 1, token));
            }
            Some((opened, code, token)) if is_fence_close(line) => {
                spans.push(Span {
                    start: opened,
                    end: start + FENCE.len(),
                    block: FencedBlock {
                        language: (!token.is_empty()).then(|| token.to_owned()),
                        code: content[code..start.max(code + 1) - 1].to_owned(),
                    },
                });
                open = None;
            }
            // Not one of these then, but one of the others.
            Some(_) if ends_in_a_close(line) => open = None,
            Some(_) => {}
        }
    }
    spans
}

/// The blocks in `range` that share a line with other text or have only one.
fn inline_spans(content: &str, range: std::ops::Range<usize>, spans: &mut Vec<Span>) {
    let (mut at, mut text_from) = (range.start, range.start);
    // A block whose spoiler is still closed would be drawn in the open.
    let last_bars = content[range.clone()]
        .rfind("||")
        .map(|last| range.start + last);
    let (mut counted, mut in_a_spoiler) = (range.start, false);
    while let Some(step) = content[at..range.end].find('`') {
        at += step;
        let rest = &content[at..range.end];
        if is_escaped(content, at) {
            at += 1;
        } else if let Some(inside) = rest.strip_prefix(FENCE) {
            let Some(length) = inside.find(FENCE) else {
                return;
            };
            let end = at + length + 2 * FENCE.len();
            in_a_spoiler ^= content[counted..at].matches("||").count() % 2 == 1;
            counted = end;
            let is_hidden = in_a_spoiler && last_bars.is_some_and(|last| last >= end);
            let before = &content[text_from..at];
            if !is_hidden && let Some((start, block)) = inline_block(before, at, &inside[..length])
            {
                spans.push(Span { start, end, block });
                text_from = end;
                in_a_spoiler = false;
            }
            at = end;
        } else {
            at += code_span_len(rest).unwrap_or(1);
        }
    }
}

/// `before` is the text up to the mark at `at`, `inside` what stands between both marks.
fn inline_block(before: &str, at: usize, inside: &str) -> Option<(usize, FencedBlock)> {
    if inside.chars().all(is_fence_space) {
        return None;
    }
    let first = inside.split('\n').next().unwrap_or_default();
    let token = first.trim_end_matches(is_fence_space);
    let rest = &inside[first.len()..];
    let is_language =
        !rest.chars().all(is_fence_space) && token.chars().all(|c| is_language_char(c) || c == '.');
    let code = if is_language { rest } else { inside };
    let code = code.trim_matches(['\r', '\n']);
    let line = &before[before.rfind('\n').map_or(0, |end| end + 1)..];
    let is_quoted = matches!(line.trim_matches(' '), ">" | ">>>");
    let code = match is_quoted {
        true => code
            .split('\n')
            .map(unquoted)
            .collect::<Vec<_>>()
            .join("\n"),
        false => code.to_owned(),
    };
    let block = FencedBlock {
        language: (is_language && !token.is_empty()).then(|| token.to_owned()),
        code,
    };
    Some((at - if is_quoted { line.len() } else { 0 }, block))
}

fn unquoted(line: &str) -> &str {
    let inside = line.strip_prefix('>');
    inside.map_or(line, |rest| rest.strip_prefix(' ').unwrap_or(rest))
}

/// How long the code span opening `text` is, both its marks included.
fn code_span_len(text: &str) -> Option<usize> {
    let end = text[1..].find(['`', '\n'])?;
    (end > 0 && text.as_bytes()[end + 1] == b'`').then_some(end + 2)
}

/// Whether an odd run of backslashes stands before `at`.
fn is_escaped(text: &str, at: usize) -> bool {
    let before = text.as_bytes()[..at].iter().rev();
    before.take_while(|byte| **byte == b'\\').count() % 2 == 1
}

pub(crate) fn fenced_blocks(content: &str) -> Vec<FencedBlock> {
    let spans = fence_spans(content).into_iter();
    spans.map(|span| span.block).collect()
}

/// Where the fenced blocks of `content` are, in order.
pub(crate) fn fenced_ranges(content: &str) -> Vec<std::ops::Range<usize>> {
    let spans = fence_spans(content).into_iter();
    spans.map(|span| span.start..span.end).collect()
}

/// Whether cutting `content` at byte `at` would drop the closing fence of a block opened before it.
pub(crate) fn cuts_a_block(content: &str, at: usize) -> bool {
    let ranges = fenced_ranges(content);
    ranges
        .iter()
        .any(|block| block.start < at && at < block.end)
}

/// `content` with every fenced block and inline code span replaced by a space,
/// so a scan for `@name` sees only what a reader sees as prose. Inline spans
/// follow `message_inline.dart`: one pair of backticks on one line, non-empty.
pub(crate) fn prose_outside_code(content: &str) -> String {
    let mut prose = String::with_capacity(content.len());
    let mut from = 0;
    for block in fenced_ranges(content) {
        prose.push_str(&content[from..block.start]);
        prose.push(' ');
        from = block.end;
    }
    prose.push_str(&content[from..]);
    let lines: Vec<String> = prose.split('\n').map(without_inline_code).collect();
    lines.join("\n")
}

fn without_inline_code(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    while let Some(open) = rest.find('`') {
        out.push_str(&rest[..open]);
        let after = &rest[open + 1..];
        match after.find('`') {
            Some(close) if close > 0 => {
                out.push(' ');
                rest = &after[close + 1..];
            }
            _ => {
                out.push('`');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

/// The code of the `index`th fenced block, or `None` when there is no such block.
pub(crate) fn code_block(content: &str, index: usize) -> Option<String> {
    fenced_blocks(content)
        .into_iter()
        .nth(index)
        .map(|block| block.code)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    type Pair = (Option<String>, String);

    #[test]
    fn matches_the_shared_vectors_the_client_asserts() {
        let vectors: Vec<Value> =
            serde_json::from_str(include_str!("../tests/fixtures/code_fence_vectors.json"))
                .unwrap();
        assert!(vectors.len() >= 10);
        for v in vectors {
            let expected: Vec<Pair> = v["blocks"]
                .as_array()
                .unwrap()
                .iter()
                .map(|b| {
                    (
                        b["language"].as_str().map(str::to_string),
                        b["code"].as_str().unwrap().to_string(),
                    )
                })
                .collect();
            let got: Vec<Pair> = fenced_blocks(v["content"].as_str().unwrap())
                .into_iter()
                .map(|b| (b.language, b.code))
                .collect();
            assert_eq!(got, expected, "vector: {}", v["name"]);
        }
    }

    /// One search to the end per opener takes minutes on the megabyte a module may answer with.
    #[test]
    fn many_opening_fences_are_read_in_one_pass() {
        let text = "```a\n".repeat(40_000);
        let began = std::time::Instant::now();
        cuts_a_block(&text, text.len() / 2);
        // Each closes the one before it, as in Discord.
        assert_eq!(fenced_blocks(&text).len(), 20_000);
        assert!(began.elapsed() < std::time::Duration::from_secs(5));
    }

    #[test]
    fn a_missing_index_is_none() {
        assert_eq!(code_block("```\nx\n```", 0).as_deref(), Some("x"));
        assert_eq!(code_block("```\nx\n```", 1), None);
    }
}
