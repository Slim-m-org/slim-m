// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pulls the preview fields out of a page's HTML head: OpenGraph and Twitter
//! card tags first, then the plain `<title>`/`<meta name="description">`.
//!
//! A focused scanner over `<meta>` and `<title>`, not a full HTML parse:
//! these tags are a flat shape, the input is already bounded to a head-sized
//! slice by the fetcher, and this keeps the dependency surface small (decision
//! 0019). It handles the real-world variation that trips a naive regex -
//! either attribute order, single or double quotes, and HTML entities in the
//! extracted values - and takes the first value seen for each field.

use super::video::VideoInfo;

/// The metadata a preview card is built from. Every field is optional: a page
/// with only a `<title>` still previews, and a page with nothing usable
/// previews as nothing rather than an error.
#[derive(Debug, Default, PartialEq, Eq)]
pub(super) struct Preview {
    pub title: Option<String>,
    pub description: Option<String>,
    pub image: Option<String>,
    pub site_name: Option<String>,
    /// A raw `og:video` URL, if the page declared one - not yet resolved to
    /// an absolute URL or checked against the SSRF guard. [`super::fetch`]
    /// does both before handing it to [`super::video::detect`], which fills
    /// in [`Self::video`].
    pub video_url: Option<String>,
    /// The playable video this page was recognized as, if any. Always `None`
    /// straight out of [`extract`]; [`super::fetch::fetch_preview`] fills it
    /// in once it has this page's final, redirect-resolved URL to check.
    pub video: Option<VideoInfo>,
    /// The page's author or publisher, if known - a YouTube video's channel
    /// name today, from oembed rather than this bounded HTML scan. Always
    /// `None` straight out of [`extract`]; [`super::fetch::youtube_preview`]
    /// fills it in for a recognized video.
    pub author_name: Option<String>,
    /// The author's own page, paired with [`Self::author_name`] - a channel
    /// name a reader cannot click is less useful. Always `None` straight out
    /// of [`extract`].
    pub author_url: Option<String>,
    /// A track's or episode's length from `music:duration`, in seconds.
    pub duration_s: Option<u32>,
}

impl Preview {
    fn is_empty(&self) -> bool {
        self.title.is_none()
            && self.description.is_none()
            && self.image.is_none()
            && self.site_name.is_none()
            && self.video_url.is_none()
    }
}

/// Longest field values kept; a verbose page cannot make an unbounded card.
/// `pub(super)` so [`super::fetch`] can bound the oembed-sourced author
/// fields the same way, rather than duplicating the constant.
pub(super) const MAX_FIELD_CHARS: usize = 500;

/// Extracts a [`Preview`] from [html], or `None` if nothing usable was found.
pub(super) fn extract(html: &str) -> Option<Preview> {
    let mut p = Preview::default();
    let mut plain_title: Option<String> = None;
    let mut plain_description: Option<String> = None;

    for tag in MetaTags::new(html) {
        match tag {
            Tag::Title(text) => plain_title = plain_title.or(Some(text)),
            Tag::Meta { key, content } => match key.as_str() {
                "og:title" => set(&mut p.title, content),
                "og:description" => set(&mut p.description, content),
                "og:image" | "og:image:url" => set(&mut p.image, content),
                "og:site_name" => set(&mut p.site_name, content),
                "og:video" | "og:video:url" | "og:video:secure_url" => {
                    set(&mut p.video_url, content)
                }
                "twitter:title" => set(&mut p.title, content),
                "twitter:description" => set(&mut p.description, content),
                "twitter:image" | "twitter:image:src" => set(&mut p.image, content),
                "description" => set(&mut plain_description, content),
                "music:duration" => {
                    p.duration_s = p.duration_s.or_else(|| duration(&content));
                }
                _ => {}
            },
        }
    }
    // Only fall back to <title> and the plain description when OpenGraph/Twitter gave none.
    if p.title.is_none() {
        p.title = plain_title;
    }
    if p.description.is_none() {
        p.description = plain_description;
    }
    if p.is_empty() { None } else { Some(p) }
}

fn set(field: &mut Option<String>, value: String) {
    if field.is_none() {
        let trimmed = value.trim();
        if !trimmed.is_empty() {
            field.replace(cap(trimmed));
        }
    }
}

/// The longest `music:duration` believed, a day; anything else is a typo or a lie.
const MAX_DURATION_S: u32 = 86_400;

fn duration(content: &str) -> Option<u32> {
    content
        .trim()
        .parse::<u32>()
        .ok()
        .filter(|s| (1..=MAX_DURATION_S).contains(s))
}

pub(super) fn cap(s: &str) -> String {
    s.chars().take(MAX_FIELD_CHARS).collect()
}

enum Tag {
    Title(String),
    Meta { key: String, content: String },
}

/// Walks the `<meta>` and `<title>` tags in document order. `<meta>` yields a
/// key (the lowercased `property` or `name`) and its decoded `content`; the
/// first `<title>`'s text is yielded once.
struct MetaTags<'a> {
    rest: &'a str,
    title_done: bool,
    /// Set once a quoted scan found no end, so every later tag ends at its first `>` in linear time.
    plain_ends: bool,
}

impl<'a> MetaTags<'a> {
    fn new(html: &'a str) -> Self {
        Self {
            rest: html,
            title_done: false,
            plain_ends: false,
        }
    }
}

impl MetaTags<'_> {
    fn tag_close(&mut self, after: &str) -> Option<usize> {
        if !self.plain_ends {
            if let Some(end) = tag_end(after) {
                return Some(end);
            }
            self.plain_ends = true;
        }
        after.find('>')
    }
}

impl Iterator for MetaTags<'_> {
    type Item = Tag;

    fn next(&mut self) -> Option<Tag> {
        loop {
            let lt = self.rest.find('<')?;
            let after = &self.rest[lt + 1..];
            let lower = after
                .get(..5.min(after.len()))
                .unwrap_or("")
                .to_ascii_lowercase();

            if !self.title_done && lower.starts_with("title") {
                // No `>` after this point means no later tag can end either.
                let open_end = after.find('>')?;
                let content_start = lt + 1 + open_end + 1;
                if let Some(close) = self.rest[content_start..].find("</title") {
                    let text = &self.rest[content_start..content_start + close];
                    self.rest = &self.rest[content_start + close..];
                    self.title_done = true;
                    return Some(Tag::Title(decode_entities(text.trim())));
                }
                // Nothing after this point closes a title, so searching again would rescan the page.
                self.title_done = true;
            }

            let is_meta = lower.starts_with("meta ")
                || lower.starts_with("meta\t")
                || lower.starts_with("meta\n")
                || lower.starts_with("meta>");
            if is_meta {
                let close = self.tag_close(after)?;
                let inner = &after[4..close];
                self.rest = &after[close + 1..];
                if let Some(tag) = parse_meta(inner) {
                    return Some(tag);
                }
                continue;
            }

            // Not a tag we care about; step past this `<` and keep scanning.
            self.rest = after;
        }
    }
}

/// The offset of the `>` that ends the tag text in [after], skipping any inside a quoted value.
///
/// A quote opens a value only straight after `=`, as an HTML tokenizer reads it, so a stray one in
/// the text cannot flip the quoting of every tag after it. None means no end outside quotes.
fn tag_end(after: &str) -> Option<usize> {
    let mut quote = None;
    let mut previous = b' ';
    for (at, byte) in after.bytes().enumerate() {
        match (quote, byte) {
            (None, b'>') => return Some(at),
            (None, b'"' | b'\'') if previous == b'=' => quote = Some(byte),
            (Some(open), _) if open == byte => quote = None,
            _ => {}
        }
        if !byte.is_ascii_whitespace() {
            previous = byte;
        }
    }
    None
}

fn parse_meta(inner: &str) -> Option<Tag> {
    let key = attr(inner, "property").or_else(|| attr(inner, "name"))?;
    let content = attr(inner, "content")?;
    Some(Tag::Meta {
        key: key.to_ascii_lowercase(),
        content: decode_entities(&content),
    })
}

/// The value of attribute [name] in a tag's attribute text, single- or
/// double-quoted. Matches on a word boundary so `property` does not also
/// match inside another attribute's name.
fn attr(inner: &str, name: &str) -> Option<String> {
    let bytes = inner.as_bytes();
    // ASCII lowercasing keeps every byte offset, and doing it per match made a long tag quadratic.
    let lower = inner.to_ascii_lowercase();
    let mut from = 0;
    while let Some(rel) = lower[from..].find(name) {
        let at = from + rel;
        let before_ok = at == 0 || !bytes[at - 1].is_ascii_alphanumeric();
        let mut i = at + name.len();
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if before_ok && i < bytes.len() && bytes[i] == b'=' {
            i += 1;
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < bytes.len() && (bytes[i] == b'"' || bytes[i] == b'\'') {
                let quote = bytes[i];
                let start = i + 1;
                let end = inner[start..].find(quote as char)? + start;
                return Some(inner[start..end].to_owned());
            }
        }
        from = at + name.len();
    }
    None
}

/// The longest entity name decoded, `#x10FFFF`; anything longer stays literal text.
const MAX_ENTITY_NAME: usize = 8;

/// Decodes the named entities that show up in OG values plus numeric ones,
/// in one pass so a decoded `&` is never read as the start of another entity.
fn decode_entities(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let tail = &rest[amp..];
        match decode_entity(tail) {
            Some((ch, len)) => {
                out.push(ch);
                rest = &tail[len..];
            }
            None => {
                out.push('&');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// The character [tail]'s leading entity stands for, and how many bytes it spans.
fn decode_entity(tail: &str) -> Option<(char, usize)> {
    let semi = tail
        .bytes()
        .skip(1)
        .take(MAX_ENTITY_NAME + 1)
        .position(|b| b == b';')?
        + 1;
    let ch = match &tail[1..semi] {
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "amp" => '&',
        name => numeric_entity(name)?,
    };
    Some((ch, semi + 1))
}

/// `#NNN` or `#xHH`, refusing NUL, surrogates and anything past Unicode's range.
fn numeric_entity(name: &str) -> Option<char> {
    let digits = name.strip_prefix('#')?;
    let (digits, radix) = match digits.strip_prefix(['x', 'X']) {
        Some(hex) => (hex, 16),
        None => (digits, 10),
    };
    if digits.is_empty() || !digits.chars().all(|c| c.is_digit(radix)) {
        return None;
    }
    let code = u32::from_str_radix(digits, radix).ok()?;
    char::from_u32(code).filter(|&c| c != '\0')
}

#[cfg(test)]
mod tests;
