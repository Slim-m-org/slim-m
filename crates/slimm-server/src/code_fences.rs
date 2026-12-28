// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding fenced code blocks in a message body, by the same rules the client
//! renders them with (`message_fences.dart`), so block `n` here is the block
//! a viewer sees as `n`. Both sides assert against
//! `tests/fixtures/code_fence_vectors.json`; change one and the other's test
//! fails.
//!
//! Marks are read from left to right, as Discord does, and a block opens and closes anywhere in
//! a line. Two marks that each begin a line belong together, whatever is in the lines between.

use std::collections::HashMap;
use std::ops::Range;

const FENCE: &str = "```";
const MESSAGE_LINK: &str = "slimm://message?";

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

/// Where a line of its own closes a block that a line above it opened.
struct OwnClose<'a> {
    language: &'a str,
    code: usize,
    close: usize,
}

/// Where `line` closes a block: at a mark that nothing follows but the mark of the next one.
fn closes_at(line: &str) -> Option<usize> {
    let at = line.find(FENCE)?;
    let rest = &line[at + FENCE.len()..];
    (rest.chars().all(is_fence_space) || fence_open(rest).is_some()).then_some(at)
}

/// The blocks whose two marks each begin a line, by where they open.
fn own_line_blocks(content: &str) -> HashMap<usize, OwnClose<'_>> {
    let mut found = HashMap::new();
    let mut next = None;
    let mut end = content.len();
    for line in content.rsplit('\n') {
        let start = end - line.len();
        if let (Some(language), Some((close, 0))) = (fence_open(line), next) {
            let code = end + 1;
            let block = OwnClose {
                language,
                code,
                close,
            };
            found.insert(start, block);
        }
        if let Some(at) = closes_at(line) {
            next = Some((start, at));
        }
        end = start.saturating_sub(1);
    }
    found
}

/// Reads the marks from left to right. One that nothing closes is plain text, not a block.
fn fence_spans(content: &str) -> Vec<Span> {
    let mut spans = Vec::new();
    if !content.contains(FENCE) {
        return spans;
    }
    let own_lines = own_line_blocks(content);
    let last_bars = content.rfind("||");
    let mut emphasis = Emphasis::default();
    let (mut at, mut text_from) = (0, 0);
    // A block whose spoiler is still closed would be drawn in the open.
    let (mut counted, mut in_a_spoiler) = (0, false);
    while let Some(step) = content[at..].find('`') {
        at += step;
        let rest = &content[at..];
        if is_escaped(content, at) {
            at += 1;
            continue;
        }
        let Some(inside) = rest.strip_prefix(FENCE) else {
            at += code_span_len(rest).unwrap_or(1);
            continue;
        };
        let found = if let Some(own) = own_lines.get(&at) {
            Some(own.span(content, at))
        } else {
            let Some(length) = inside.find(FENCE) else {
                break;
            };
            let close = at + FENCE.len() + length;
            if own_lines.contains_key(&close) && is_in_passing(content, at) {
                at += FENCE.len();
                continue;
            }
            let end = close + FENCE.len();
            in_a_spoiler ^= content[counted..at].matches("||").count() % 2 == 1;
            counted = end;
            let is_hidden = in_a_spoiler && last_bars.is_some_and(|last| last >= end);
            let is_kept = is_hidden || emphasis.is_around(content, text_from, (at, end));
            at = end;
            let before = &content[text_from..close - length - FENCE.len()];
            (!is_kept)
                .then(|| inline_block(before, close - length - FENCE.len(), &inside[..length]))
                .flatten()
                .map(|(start, block)| Span { start, end, block })
        };
        if let Some(span) = found {
            (at, text_from, counted) = (span.end, span.end, span.end);
            in_a_spoiler = false;
            spans.push(span);
        }
    }
    spans
}

impl OwnClose<'_> {
    fn span(&self, content: &str, start: usize) -> Span {
        Span {
            start,
            end: self.close + FENCE.len(),
            block: FencedBlock {
                language: (!self.language.is_empty()).then(|| self.language.to_owned()),
                code: content[self.code..self.close.max(self.code + 1) - 1].to_owned(),
            },
        }
    }
}

/// Whether the mark at `at` stands between the words of a line and so may only be spoken of.
fn is_in_passing(content: &str, at: usize) -> bool {
    let is_first = at == 0 || content.as_bytes()[at - 1] == b'\n';
    let line = content[at..].split('\n').next().unwrap_or_default();
    !is_first && fence_open(line).is_none()
}

/// Where the marks for bold and struck through words are, in one line at a time.
#[derive(Default)]
struct Emphasis {
    line: Range<usize>,
    marks: [Vec<usize>; 2],
}

impl Emphasis {
    /// Whether the block from `at` to `end` stands on one line in words that are bold or struck
    /// through, which would come apart around it. The words begin after `from`.
    fn is_around(&mut self, content: &str, from: usize, (at, end): (usize, usize)) -> bool {
        if content[at..end].contains('\n') {
            return false;
        }
        if !self.line.contains(&at) {
            let start = content[..at].rfind('\n').map_or(0, |line| line + 1);
            let length = content[start..].find('\n');
            self.line = start..length.map_or(content.len(), |length| start + length);
            let line = &content[self.line.clone()];
            self.marks = ["**", "~~"].map(|mark| {
                let found = line.match_indices(mark);
                found.map(|(position, _)| start + position).collect()
            });
        }
        self.marks.iter().any(|marks| {
            let before = |place: usize| marks.partition_point(|mark| *mark < place);
            (before(at) - before(from.min(at))) % 2 == 1 && before(end) < marks.len()
        })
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
pub(crate) fn fenced_ranges(content: &str) -> Vec<Range<usize>> {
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

/// `content` with every fenced block replaced by a line break, as the client draws the text on
/// either side apart, and every inline code span by a space, so a scan for `@name` sees only what
/// a reader sees as prose.
pub(crate) fn prose_outside_code(content: &str) -> String {
    let prose = prose_outside_blocks(content);
    let lines: Vec<String> = prose.split('\n').map(without_inline_code).collect();
    lines.join("\n")
}

/// [`prose_outside_code`] for a refusal, which must miss no link the client draws. Styling around a
/// role mention or a message link can move the backtick in it, so such a line counts whole.
pub(crate) fn prose_with_every_link(content: &str) -> String {
    let prose = prose_outside_blocks(content);
    let lines = prose
        .split('\n')
        .map(|line| match has_loose_backtick(line) {
            true => line.to_owned(),
            false => without_inline_code(line),
        });
    lines.collect::<Vec<_>>().join("\n")
}

/// Whether what could be a role mention or a message link in `line` holds a backtick.
fn has_loose_backtick(line: &str) -> bool {
    let in_role = line.split("@[").skip(1).any(|rest| {
        let name = rest.split_once(']').map_or(rest, |(name, _)| name);
        name.contains('`')
    });
    let in_link = line.split(MESSAGE_LINK).skip(1).any(|rest| {
        let address = rest.split(is_fence_space).next();
        address.is_some_and(|address| address.contains('`'))
    });
    in_role || in_link
}

fn prose_outside_blocks(content: &str) -> String {
    let mut prose = String::with_capacity(content.len());
    let mut from = 0;
    for block in fenced_ranges(content) {
        prose.push_str(&content[from..block.start]);
        prose.push('\n');
        from = block.end;
    }
    prose.push_str(&content[from..]);
    prose
}

fn without_inline_code(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut from = 0;
    for span in inline_code(line) {
        out.push_str(&line[from..span.start]);
        out.push(' ');
        from = span.end;
    }
    out.push_str(&line[from..]);
    out
}

/// The inline code spans of `line`, as `message_inline.dart` reads them: one pair of backticks,
/// non-empty. A backtick inside a role mention or a message link belongs to that.
fn inline_code(line: &str) -> Vec<Range<usize>> {
    let mut spans = Vec::new();
    let last_bracket = line.rfind(']').unwrap_or(0);
    let mut at = 0;
    while let Some(found) = line[at..].find(['`', '@', 's']) {
        at += found;
        let rest = &line[at..];
        let whole = match rest.as_bytes()[0] {
            b's' => message_link_len(line, at),
            _ if is_escaped(line, at) => None,
            b'@' if at < last_bracket => role_mention_len(rest),
            b'`' => code_span_len(rest).inspect(|length| spans.push(at..at + length)),
            _ => None,
        };
        at += whole.unwrap_or(1);
    }
    spans
}

/// How long the `@[Name]` opening `text` is; the name holds more than whitespace.
fn role_mention_len(text: &str) -> Option<usize> {
    let name = text.strip_prefix("@[")?;
    let end = name.find(']')?;
    let is_blank = |c: char| c.is_whitespace() || c == '\u{FEFF}';
    (!name[..end].chars().all(is_blank)).then_some("@[".len() + end + 1)
}

/// How long the message link at `at` is, which starts no link in the middle of a word.
fn message_link_len(line: &str, at: usize) -> Option<usize> {
    let before = line.as_bytes()[..at].last();
    if before.is_some_and(|byte| byte.is_ascii_alphanumeric() || *byte == b'_') {
        return None;
    }
    let address = line[at..].strip_prefix(MESSAGE_LINK)?;
    let length = address.find(is_fence_space).unwrap_or(address.len());
    (length > 0).then_some(MESSAGE_LINK.len() + length)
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

    #[test]
    fn inline_code_matches_the_shared_vectors_the_client_asserts() {
        let vectors: Vec<Value> =
            serde_json::from_str(include_str!("../tests/fixtures/code_fence_vectors.json"))
                .unwrap();
        let mut checked = 0;
        for v in vectors.iter().filter(|v| v.get("inline").is_some()) {
            let prose = prose_outside_blocks(v["content"].as_str().unwrap());
            let mut got = Vec::new();
            for line in prose.split('\n') {
                let spans = inline_code(line).into_iter();
                got.extend(spans.map(|span| line[span.start + 1..span.end - 1].to_owned()));
            }
            assert_eq!(serde_json::json!(got), v["inline"], "vector: {}", v["name"]);
            checked += 1;
        }
        assert!(checked >= 8);
    }

    /// One search to the end per opener takes minutes on the megabyte a module may answer with.
    #[test]
    fn many_opening_fences_are_read_in_one_pass() {
        let text = "```a\n".repeat(40_000);
        let began = std::time::Instant::now();
        cuts_a_block(&text, text.len() / 2);
        // Each closes the one before it, as in Discord.
        assert_eq!(fenced_blocks(&text).len(), 20_000);
        let line = "**```a``` ".repeat(40_000);
        assert!(!fenced_blocks(&line).is_empty());
        for part in ["@[", "@[`", "s`", "slimm://message?` "] {
            assert!(!prose_outside_code(&part.repeat(200_000)).is_empty());
        }
        assert!(began.elapsed() < std::time::Duration::from_secs(5));
    }

    #[test]
    fn a_missing_index_is_none() {
        assert_eq!(code_block("```\nx\n```", 0).as_deref(), Some("x"));
        assert_eq!(code_block("```\nx\n```", 1), None);
    }
}
