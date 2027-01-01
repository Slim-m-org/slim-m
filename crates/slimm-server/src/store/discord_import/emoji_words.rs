// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finds Discord's custom emoji in text that was put into slim-m's words, by what Discord had sent.

use std::ops::Range;

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::as_typed;
use slimm_discord::text::{DiscordToken, scan_discord};

use super::mentions::Found;

/// The longest name, or other thing that stands where Discord had a number.
const LONGEST: usize = 100;
/// Pieces times places: a text made to take longer than this is left alone.
const STEPS: usize = 4_000_000;
/// The piece does not fit there.
const NOWHERE: u32 = u32::MAX;

/// An emoji as Discord's text names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SentEmoji {
    pub id: Snowflake,
    pub name: String,
    pub animated: bool,
}

/// How an emoji without a picture is written: its name, in which nobody finds one of the Space's.
pub(crate) fn as_name(name: &str) -> String {
    format!("\\:{}\\:", as_typed(name))
}

/// The emoji in a text of Discord's, outside code.
pub(super) fn emoji_in(sent: &str) -> impl Iterator<Item = SentEmoji> + '_ {
    let tokens = scan_discord(sent).into_iter();
    tokens.filter_map(|(range, token)| match token {
        DiscordToken::Emoji { name, id } => Some(SentEmoji {
            id,
            name: name.to_owned(),
            animated: sent[range].starts_with("<a"),
        }),
        _ => None,
    })
}

/// `shown`, which was made of `sent`, with every emoji written as `new` says. One it has nothing
/// for stays as it is.
pub(super) fn with_emoji(
    sent: &str,
    shown: &str,
    new: &dyn Fn(&SentEmoji) -> Option<String>,
) -> Found {
    let all: Vec<SentEmoji> = emoji_in(sent).collect();
    if all.is_empty() {
        return Found::Nothing;
    }
    let Some(places) = places(sent, shown) else {
        return Found::Lost;
    };
    let mut out = String::with_capacity(shown.len());
    let mut copied = 0;
    for (emoji, at) in all.iter().zip(places) {
        if let Some(new) = new(emoji) {
            out.push_str(&shown[copied..at.start]);
            out.push_str(&new);
            copied = at.end;
        }
    }
    out.push_str(&shown[copied..]);
    match out == shown {
        true => Found::Nothing,
        false => Found::Named(out),
    }
}

enum Piece<'a> {
    Same(&'a str),
    Emoji,
    /// Something else that got other words, and what those can begin with.
    Other(&'static [&'static str]),
}

fn pieces(sent: &str) -> Vec<Piece<'_>> {
    let mut pieces = Vec::new();
    let mut read = 0;
    for (range, token) in scan_discord(sent) {
        pieces.push(Piece::Same(&sent[read..range.start]));
        read = range.end;
        pieces.push(match token {
            DiscordToken::Emoji { .. } => Piece::Emoji,
            DiscordToken::User(_) | DiscordToken::Role(_) => Piece::Other(&["\\@", "@", "<@"]),
            DiscordToken::Channel(_) => Piece::Other(&["<#", "#"]),
            DiscordToken::Time { .. } | DiscordToken::Command(_) => Piece::Other(&["<", "/"]),
        });
    }
    pieces.push(Piece::Same(&sent[read..]));
    pieces
}

/// Where the emoji stand in `shown`, when all pieces of `sent` together make it up.
///
/// It is read from the end, so that every piece is tried once at every place.
fn places(sent: &str, shown: &str) -> Option<Vec<Range<usize>>> {
    let pieces = pieces(sent);
    if pieces.len() * (shown.len() + 1) > STEPS {
        return None;
    }
    // For each piece and place, where the piece ends when it and all after it fit.
    let mut ends: Vec<Vec<u32>> = Vec::with_capacity(pieces.len());
    let mut fits = vec![false; shown.len() + 1];
    fits[shown.len()] = true;
    for piece in pieces.iter().rev() {
        let nearest = nearest_after(&fits);
        let end_at = |at: usize| -> Option<usize> {
            let rest = shown.get(at..)?;
            let end = match piece {
                Piece::Same(text) => rest.starts_with(text).then_some(at + text.len()),
                Piece::Emoji => name_len(rest).map(|len| at + len),
                Piece::Other(starts) => {
                    let start = starts.iter().find(|start| rest.starts_with(**start))?;
                    let end = nearest[at + start.len()]?;
                    (end - at <= LONGEST * 4).then_some(end)
                }
            };
            end.filter(|end| fits[*end])
        };
        let here = (0..=shown.len()).map(|at| end_at(at).map_or(NOWHERE, |end| end as u32));
        let here: Vec<u32> = here.collect();
        fits = here.iter().map(|end| *end != NOWHERE).collect();
        ends.push(here);
    }
    ends.reverse();
    let mut at = 0;
    let mut found = Vec::new();
    for (piece, ends) in pieces.iter().zip(&ends) {
        let end = Some(ends[at]).filter(|end| *end != NOWHERE)? as usize;
        if matches!(piece, Piece::Emoji) {
            found.push(at..end);
        }
        at = end;
    }
    Some(found)
}

/// For each place the nearest one from there on that fits.
fn nearest_after(fits: &[bool]) -> Vec<Option<usize>> {
    let mut nearest = None;
    let mut all = vec![None; fits.len()];
    for (at, fits) in fits.iter().enumerate().rev() {
        if *fits {
            nearest = Some(at);
        }
        all[at] = nearest;
    }
    all
}

/// How long the `:name:` or `\:name\:` is that `text` begins with.
fn name_len(text: &str) -> Option<usize> {
    let mark = match text.starts_with("\\:") {
        true => "\\:",
        false => ":",
    };
    let inside = text.strip_prefix(mark)?;
    let len = inside.find(mark).filter(|len| *len <= LONGEST)?;
    Some(len + 2 * mark.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn written(sent: &str, shown: &str) -> Option<String> {
        let new = |emoji: &SentEmoji| match emoji.id.0 {
            1 => Some(":kekw_z0123456789:".to_owned()),
            2 => Some(as_name(&emoji.name)),
            _ => None,
        };
        match with_emoji(sent, shown, &new) {
            Found::Named(text) => Some(text),
            Found::Nothing => Some(shown.to_owned()),
            Found::Lost => None,
        }
    }

    #[test]
    fn only_the_emoji_change_and_not_what_somebody_typed() {
        assert_eq!(
            written(
                ":kekw: <:kekw:1> `<:kekw:1>` <:a_b:2>:x:",
                ":kekw: :kekw: `<:kekw:1>` :a_b::x:"
            )
            .unwrap(),
            ":kekw: :kekw_z0123456789: `<:kekw:1>` \\:a\\_b\\::x:"
        );
        assert_eq!(written("<:own:3> hi", ":own_2: hi").unwrap(), ":own_2: hi");
    }

    #[test]
    fn a_second_time_finds_what_the_first_wrote() {
        let sent = "<a:kekw:1><:a_b:2> <:kekw:1>";
        let once = written(sent, ":kekw::a_b: :kekw:").unwrap();
        assert_eq!(once, ":kekw_z0123456789:\\:a\\_b\\: :kekw_z0123456789:");
        assert_eq!(written(sent, &once).unwrap(), once);
        assert_eq!(
            written("<:kekw:1>", "\\:kekw\\:").unwrap(),
            ":kekw_z0123456789:"
        );
    }

    #[test]
    fn names_of_people_and_other_things_between_do_not_mislead() {
        let sent = "<@5> <:kekw:1> <@&6><#7> <t:0:t></ban x:8> <:kekw:1>\u{1f600}";
        let shown = "\\@Ann : b :kekw: @[a role]<#0-0> <t:0:t>/ban x :kekw:\u{1f600}";
        let expected = shown.replace(":kekw:", ":kekw_z0123456789:");
        assert_eq!(written(sent, shown).unwrap(), expected);
    }

    #[test]
    fn a_text_that_is_another_one_stays() {
        assert_eq!(written("hi <:kekw:1>", "ho :kekw:"), None);
        assert_eq!(written("hi <:kekw:1>", ""), None);
    }

    #[test]
    fn whether_it_moves_is_read_from_the_text() {
        let found: Vec<_> = emoji_in("<a:x:1><:y:2>").map(|e| e.animated).collect();
        assert_eq!(found, [true, false]);
    }

    #[test]
    fn a_text_made_to_take_long_does_not() {
        let began = std::time::Instant::now();
        let sent = "<@2>".repeat(500) + &"<:a:1>".repeat(300) + "x";
        assert_eq!(written(&sent, &"\\@a:a:".repeat(700)), None);
        assert!(began.elapsed().as_secs() < 5);
    }
}
