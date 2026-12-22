// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Standard emoji by name. A bot may write `:tada:`, and wherever text is drawn
//! plainly, such as on a button, only the character itself shows as an emoji.

use std::collections::HashMap;
use std::sync::LazyLock;

use super::{NativeToken, scan_native};

/// Each line is a name and its code points in hex, from the client's emoji catalogue.
static BY_NAME: LazyLock<HashMap<&str, String>> = LazyLock::new(|| {
    let lines = include_str!("shortcodes.txt").lines();
    let pair = lines.filter_map(|line| line.split_once(' '));
    pair.map(|(name, points)| {
        let points = points
            .split('-')
            .filter_map(|hex| u32::from_str_radix(hex, 16).ok());
        (name, points.filter_map(char::from_u32).collect())
    })
    .collect()
});

pub fn standard_emoji(name: &str) -> Option<&'static str> {
    BY_NAME.get(name).map(String::as_str)
}

/// `text` with every standard `:name:` outside code written as the emoji itself.
/// A custom emoji cannot take a standard name, so none is lost.
pub fn with_standard_emoji(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    for (range, token) in scan_native(text) {
        if let NativeToken::Emoji(name) = token
            && let Some(emoji) = standard_emoji(name)
        {
            out.push_str(&text[copied..range.start]);
            out.push_str(emoji);
            copied = range.end;
        }
    }
    out.push_str(&text[copied..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_standard_name_becomes_the_emoji_and_nothing_else_changes() {
        assert_eq!(
            with_standard_emoji(":white_check_mark: done :blobcat: at 10:30:00 `:tada:`"),
            "\u{2705} done :blobcat: at 10:30:00 `:tada:`"
        );
    }

    #[test]
    fn the_short_spelling_of_a_thumb_is_known() {
        assert_eq!(with_standard_emoji(":+1:"), "\u{1f44d}");
    }
}
