// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Client filenames made safe for headers and display, and the hex form of content hashes.

/// Longest a sanitized filename may be, in characters.
const FILENAME_MAX_CHARS: usize = 200;

/// Reduces a client-supplied filename to something safe to place inside a
/// quoted `Content-Disposition` header value: printable ASCII plus space
/// only, so a control character (a `\r` or `\n` would otherwise inject a new
/// header line) or non-ASCII text cannot reach the header at all, and no
/// quote, backslash, or path separator, so nothing can break out of the
/// quoted string. The path-separator strip is defence in depth only: storage
/// never uses this value as a path component (files are keyed by content
/// hash or user id), so a `../` sequence in a filename has nowhere to escape
/// to even before sanitizing.
pub fn sanitize_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            let safe = (c.is_ascii_graphic() || c == ' ') && !matches!(c, '"' | '\\' | '/');
            if safe { c } else { '_' }
        })
        .take(FILENAME_MAX_CHARS)
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        "file".to_owned()
    } else {
        trimmed.to_owned()
    }
}

/// The filename people see: their own text, Unicode included, minus what could
/// break a header or mislead the eye - quotes, backslashes, path separators,
/// and every hidden character `hidden_chars` refuses elsewhere, bidi marks
/// that would make `cod.exe` read as `exe.doc` among them. [`sanitize_filename`] still derives the
/// ASCII fallback for the header from it.
pub fn sanitize_display_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            let unsafe_char =
                crate::hidden_chars::is_hidden_char(c) || matches!(c, '"' | '\\' | '/');
            if unsafe_char { '_' } else { c }
        })
        .take(FILENAME_MAX_CHARS)
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        "file".to_owned()
    } else {
        trimmed.to_owned()
    }
}

/// `filename` with the ending of the type its smaller file is, where it says another one.
pub fn name_for_type(filename: &str, content_type: &str) -> String {
    let endings: &[&str] = match content_type {
        "image/jpeg" => &["jpg", "jpeg", "jpe", "jfif"],
        "image/png" => &["png"],
        "video/mp4" => &["mp4", "m4v", "mov"],
        _ => return filename.to_owned(),
    };
    let (stem, ending) = filename.rsplit_once('.').unwrap_or((filename, ""));
    let ending = ending.to_ascii_lowercase();
    if endings.contains(&ending.as_str()) {
        return filename.to_owned();
    }
    let is_known =
        super::compress::supported_extensions().contains(&ending.as_str()) || ending == "webm";
    let stem = if is_known && !stem.is_empty() {
        stem
    } else {
        filename
    };
    format!("{stem}.{}", endings[0])
}

/// The bytes behind a percent-encoded text; a `%` that begins no escape stays one.
pub fn percent_decoded(text: &[u8]) -> String {
    let hex = |at: usize| {
        let digit = |at: usize| char::from(*text.get(at)?).to_digit(16);
        u8::try_from(digit(at + 1)? * 16 + digit(at + 2)?).ok()
    };
    let (mut bytes, mut at) = (Vec::with_capacity(text.len()), 0);
    while at < text.len() {
        let escaped = (text[at] == b'%').then(|| hex(at)).flatten();
        bytes.push(escaped.unwrap_or(text[at]));
        at += if escaped.is_some() { 3 } else { 1 };
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

/// RFC 5987 `ext-value` encoding for a `filename*=UTF-8''...` parameter: every
/// byte outside `attr-char` is percent-encoded, so the result is plain ASCII.
pub fn rfc5987_encode(value: &str) -> String {
    use std::fmt::Write;
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        let attr_char = byte.is_ascii_alphanumeric() || b"!#$&+-.^_`|~".contains(&byte);
        if attr_char {
            out.push(byte as char);
        } else {
            let _ = write!(out, "%{byte:02X}");
        }
    }
    out
}

/// Lowercase hex: the one encoder for content hashes, token hashes and the identity fingerprint.
pub fn to_hex(bytes: &[u8]) -> String {
    use std::fmt::Write;
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(out, "{byte:02x}");
    }
    out
}

/// Parses a lowercase (or any-case) hex string back to bytes. `None` for
/// anything that is not a well-formed even-length hex string, which a
/// caller treats as "no such attachment" rather than trying to interpret it
/// as a path or otherwise.
pub fn from_hex(s: &str) -> Option<Vec<u8>> {
    if s.is_empty() || !s.len().is_multiple_of(2) || !s.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitize_strips_header_and_path_injection() {
        assert_eq!(sanitize_filename("photo.png"), "photo.png");
        assert_eq!(sanitize_filename("my photo.png"), "my photo.png");
        assert_eq!(
            sanitize_filename("evil\r\nX-Injected: true.png"),
            "evil__X-Injected: true.png"
        );
        assert_eq!(sanitize_filename("say \"hi\".png"), "say _hi_.png");
        assert_eq!(sanitize_filename("../../etc/passwd"), ".._.._etc_passwd");
        assert_eq!(sanitize_filename(""), "file");
        assert_eq!(sanitize_filename("   "), "file");
    }

    #[test]
    fn a_display_filename_keeps_unicode_but_not_header_breakers() {
        assert_eq!(
            sanitize_display_filename("résumé 日本.pdf"),
            "résumé 日本.pdf"
        );
        assert_eq!(sanitize_display_filename("a\r\nb\".pdf"), "a__b_.pdf");
        assert_eq!(
            sanitize_display_filename("doc\u{202e}exe.txt"),
            "doc_exe.txt"
        );
        assert_eq!(sanitize_display_filename("   "), "file");
        assert_eq!(rfc5987_encode("é a.pdf"), "%C3%A9%20a.pdf");
    }

    #[test]
    fn escapes_are_decoded_and_a_lone_percent_sign_stays() {
        assert_eq!(percent_decoded(b"%C3%A9%20a.pdf"), "\u{e9} a.pdf");
        assert_eq!(percent_decoded(b"100% sure%2"), "100% sure%2");
        assert_eq!(percent_decoded(b"50%+1.txt"), "50%+1.txt");
    }

    #[test]
    fn hex_roundtrips() {
        let bytes = vec![0u8, 1, 255, 16, 128];
        let hex = to_hex(&bytes);
        assert_eq!(hex, "0001ff1080");
        assert_eq!(from_hex(&hex), Some(bytes));
        assert_eq!(from_hex("not-hex"), None);
        assert_eq!(from_hex("abc"), None, "odd length is rejected");
    }

    #[test]
    fn a_smaller_file_is_named_after_the_type_it_is_now() {
        for (name, kind, wanted) in [
            ("a.b.PNG", "image/jpeg", "a.b.jpg"),
            ("scan.tiff", "image/png", "scan.png"),
            ("a.JPEG", "image/jpeg", "a.JPEG"),
            ("v1.2", "image/jpeg", "v1.2.jpg"),
            ("noending", "image/jpeg", "noending.jpg"),
            ("clip.mp4", "video/mp4", "clip.mp4"),
            ("IMG_1.MOV", "video/mp4", "IMG_1.MOV"),
            ("clip.webm", "video/mp4", "clip.mp4"),
        ] {
            assert_eq!(name_for_type(name, kind), wanted);
        }
    }
}
