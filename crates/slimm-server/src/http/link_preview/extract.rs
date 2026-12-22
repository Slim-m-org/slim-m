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
mod tests {
    use super::*;

    #[test]
    fn a_raw_angle_bracket_inside_a_quoted_value_stays_in_the_value() {
        let html = r#"<meta property="og:title" content="A -> B"><meta content='x > y' property='og:description'>"#;
        let p = extract(html).unwrap();
        assert_eq!(p.title.as_deref(), Some("A -> B"));
        assert_eq!(p.description.as_deref(), Some("x > y"));
    }

    #[test]
    fn reads_opengraph_in_either_attribute_order_and_quote_style() {
        let html = r#"
          <meta property="og:title" content="Hello &amp; Goodbye">
          <meta content='A description' property='og:description'>
          <meta name="og:image" content="https://cdn.example.com/a.png">
          <meta property="og:site_name" content="Example">
        "#;
        let p = extract(html).unwrap();
        assert_eq!(p.title.as_deref(), Some("Hello & Goodbye"));
        assert_eq!(p.description.as_deref(), Some("A description"));
        assert_eq!(p.image.as_deref(), Some("https://cdn.example.com/a.png"));
        assert_eq!(p.site_name.as_deref(), Some("Example"));
    }

    #[test]
    fn falls_back_to_title_and_meta_description() {
        let html = "<head><title>Plain Title</title>\
          <meta name=\"description\" content=\"Meta desc\"></head>";
        let p = extract(html).unwrap();
        assert_eq!(p.title.as_deref(), Some("Plain Title"));
        assert_eq!(p.description.as_deref(), Some("Meta desc"));
    }

    #[test]
    fn opengraph_title_wins_over_plain_title() {
        let html = "<title>Plain</title>\
          <meta property=\"og:title\" content=\"OG Wins\">";
        assert_eq!(extract(html).unwrap().title.as_deref(), Some("OG Wins"));
    }

    #[test]
    fn opengraph_description_wins_over_an_earlier_plain_one() {
        let html = "<meta name=\"description\" content=\"Listen to this episode on Spotify. A long blurb\">\
          <meta property=\"og:description\" content=\"The Show \u{b7} Episode\">";
        assert_eq!(
            extract(html).unwrap().description.as_deref(),
            Some("The Show \u{b7} Episode")
        );
    }

    #[test]
    fn first_value_wins_for_a_repeated_field() {
        let html = "<meta property=\"og:title\" content=\"First\">\
          <meta property=\"og:title\" content=\"Second\">";
        assert_eq!(extract(html).unwrap().title.as_deref(), Some("First"));
    }

    #[test]
    fn a_page_with_nothing_usable_previews_as_none() {
        assert_eq!(extract("<html><body>no meta here</body></html>"), None);
    }

    #[test]
    fn caps_a_verbose_field() {
        let long = "x".repeat(2000);
        let html = format!("<meta property=\"og:title\" content=\"{long}\">");
        assert_eq!(extract(&html).unwrap().title.unwrap().chars().count(), 500);
    }

    #[test]
    fn reads_an_og_video_url() {
        let html =
            r#"<meta property="og:video" content="https://www.youtube.com/embed/dQw4w9WgXcQ">"#;
        assert_eq!(
            extract(html).unwrap().video_url.as_deref(),
            Some("https://www.youtube.com/embed/dQw4w9WgXcQ")
        );
    }

    #[test]
    fn a_page_with_only_an_og_video_url_still_previews() {
        let html =
            r#"<meta property="og:video:url" content="https://www.youtube.com/embed/dQw4w9WgXcQ">"#;
        assert!(extract(html).is_some());
    }

    #[test]
    fn a_title_that_never_closes_does_not_hide_the_tags_after_it() {
        let html = "<title>never closed <meta property=\"og:title\" content=\"Still here\">";
        assert_eq!(extract(html).unwrap().title.as_deref(), Some("Still here"));
    }

    #[test]
    fn a_stray_quote_in_one_tag_does_not_hide_the_tags_after_it() {
        let html = r#"<meta property="og:title" content="27" monitor"><meta property="og:description" content="Sharp"><meta property="og:image" content="https://example.com/a.png">"#;
        let p = extract(html).unwrap();
        assert_eq!(p.title.as_deref(), Some("27"));
        assert_eq!(p.description.as_deref(), Some("Sharp"));
        assert_eq!(p.image.as_deref(), Some("https://example.com/a.png"));
    }

    #[test]
    fn many_tags_with_unclosed_quotes_scan_in_linear_time() {
        let html = "<meta \"=\">".repeat(26_214);
        let started = std::time::Instant::now();
        let _ = extract(&html);
        assert!(started.elapsed() < std::time::Duration::from_secs(2));
    }

    #[test]
    fn a_tag_that_never_closes_ends_the_scan() {
        let html = "<meta property=\"og:title\" content=\"Fine\"><meta property=\"og:description";
        let p = extract(html).unwrap();
        assert_eq!(p.title.as_deref(), Some("Fine"));
        assert_eq!(p.description, None);
    }

    #[test]
    fn reads_a_plausible_music_duration() {
        let track = r#"<meta name="music:duration" content="336"/><title>t</title>"#;
        assert_eq!(extract(track).unwrap().duration_s, Some(336));
        for bad in ["0", "-5", "86401", "3.5", "soon", ""] {
            let html = format!(r#"<meta name="music:duration" content="{bad}"/><title>t</title>"#);
            assert_eq!(extract(&html).unwrap().duration_s, None, "{bad}");
        }
    }

    #[test]
    fn decodes_numeric_entities_in_one_pass() {
        assert_eq!(decode_entities("Don&#x27;t"), "Don't");
        assert_eq!(decode_entities("Don&#X27;t &#8217;"), "Don't \u{2019}");
        assert_eq!(decode_entities("&amp;#39;"), "&#39;");
        assert_eq!(
            decode_entities("&lt;b&gt; &quot;x&quot; &apos;"),
            "<b> \"x\" '"
        );
    }

    #[test]
    fn a_malformed_entity_stays_literal() {
        for raw in [
            "&#xZZ;",
            "&#;",
            "&#x;",
            "&#0;",
            "&#xD800;",
            "&#x110000;",
            "&#+65;",
            "&#99999999999;",
            "&nbsp;",
            "AT&T",
            "&amp",
            "&",
        ] {
            assert_eq!(decode_entities(raw), raw);
        }
    }

    #[test]
    fn an_entity_beside_multibyte_text_decodes() {
        assert_eq!(
            decode_entities("Caf\u{e9}&amp;\u{e9}t\u{e9}"),
            "Caf\u{e9}&\u{e9}t\u{e9}"
        );
        assert_eq!(
            decode_entities("&\u{e9}\u{e9}\u{e9}\u{e9};"),
            "&\u{e9}\u{e9}\u{e9}\u{e9};"
        );
    }

    #[test]
    fn spotify_writes_apostrophes_as_hex_entities() {
        let html = r#"<meta property="og:title" content="Don&#x27;t Stop"/>"#;
        assert_eq!(extract(html).unwrap().title.as_deref(), Some("Don't Stop"));
    }

    /// Hostile pages fill the whole 256 KiB fetch bound; each must scan in linear time.
    fn assert_scans_quickly(html: &str) {
        let started = std::time::Instant::now();
        let _ = extract(html);
        let took = started.elapsed();
        assert!(
            took < std::time::Duration::from_millis(500),
            "scan took {took:?}"
        );
    }

    #[test]
    fn a_tag_of_repeated_attribute_names_scans_in_linear_time() {
        let filler = "property ".repeat(28_000);
        assert_scans_quickly(&format!("<meta {filler}>"));
    }

    #[test]
    fn repeated_unclosed_titles_scan_in_linear_time() {
        assert_scans_quickly(&"<title>".repeat(37_000));
    }
}
