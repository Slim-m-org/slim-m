// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Slack's names of the standard emoji. Most are those of this app; the rest is in
//! `emoji_names.txt`, made from emoji-datasource (MIT, Cal Henderson), whose names Slack uses.

use std::collections::HashMap;
use std::sync::LazyLock;

static MORE: LazyLock<HashMap<&str, String>> = LazyLock::new(|| {
    let lines = include_str!("emoji_names.txt").lines();
    let pairs = lines.filter_map(|line| line.split_once(' '));
    pairs.map(|(name, points)| (name, drawn(points))).collect()
});

/// The characters behind `1f468-200d-1f9b0`.
pub fn drawn(points: &str) -> String {
    let points = points.split('-');
    let points = points.filter_map(|hex| u32::from_str_radix(hex, 16).ok());
    points.filter_map(char::from_u32).collect()
}

fn flag(name: &str) -> Option<String> {
    let country = name.strip_prefix("flag-")?;
    let is_country = country.len() == 2 && country.bytes().all(|b| b.is_ascii_lowercase());
    let letter = |b: u8| char::from_u32(0x1f1e6 + u32::from(b - b'a'));
    is_country.then(|| country.bytes().filter_map(letter).collect())
}

/// A workspace's own emoji as a Space names it, where `-` and blanks are `_`. A name a Space
/// could not have, such as one in Japanese, stays as sent.
pub fn own_name(name: &str) -> String {
    let fits = |c: char| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | ' ');
    match name.chars().all(fits) {
        true => name.to_ascii_lowercase().replace(['-', ' '], "_"),
        false => name.to_owned(),
    }
}

/// The emoji called `name`, which may end in `::skin-tone-3`. `None` for a workspace's own.
pub fn standard(name: &str) -> Option<String> {
    let (name, tone) = match name.split_once("::skin-tone-") {
        Some((name, tone)) => (name, tone.parse::<u32>().ok()),
        None => (name, None),
    };
    let plain = MORE.get(name).cloned();
    let plain = plain.or_else(|| slimm_discord::text::standard_emoji(name).map(str::to_owned));
    let plain = plain.or_else(|| flag(name))?;
    let tone = tone.filter(|tone| (2..=6).contains(tone));
    let Some(tone) = tone.and_then(|tone| char::from_u32(0x1f3f9 + tone)) else {
        return Some(plain);
    };
    let mut points = plain.chars();
    let mut toned: String = points.next().into_iter().chain([tone]).collect();
    // The colour takes the place of the mark that asks for a picture.
    toned.extend(points.skip_while(|c| *c == '\u{fe0f}'));
    Some(toned)
}

#[cfg(test)]
mod tests {
    use super::{own_name, standard};

    #[test]
    fn an_own_name_is_never_emptied() {
        assert_eq!(own_name("Party-parrot 2"), "party_parrot_2");
        for name in ["\u{3042}\u{308a}", "\u{3042}_a", "\u{4e86}\u{89e3}"] {
            assert_eq!(own_name(name), name);
        }
    }

    #[test]
    fn slack_names_become_emoji() {
        for (name, wanted) in [
            ("+1", "\u{1f44d}"),
            ("thumbsup::skin-tone-4", "\u{1f44d}\u{1f3fd}"),
            ("slightly_smiling_face", "\u{1f642}"),
            ("flag-at", "\u{1f1e6}\u{1f1f9}"),
            ("point_up::skin-tone-2", "\u{261d}\u{1f3fb}"),
        ] {
            assert_eq!(standard(name).as_deref(), Some(wanted), "{name}");
        }
        assert_eq!(standard("party-parrot"), None);
        assert_eq!(standard("flag-xyz"), None);
    }
}
