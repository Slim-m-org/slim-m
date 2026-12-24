// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finds the mentions of a person in text that was put into slim-m's words, by what Discord had
//! sent: that says which of the names in it were mentions, and somebody typed the others.

use std::collections::HashSet;

use slimm_discord::ids::Snowflake;
use slimm_discord::text::{DiscordToken, scan_discord};

use crate::store::DELETED_PERSON;

/// The longest name, or other thing that stands where Discord had a number.
const LONGEST: usize = 100;
/// Looking stops after so many steps, so that a text made for it holds nobody up.
const STEPS: usize = 1_000_000;

/// Who is to be taken out of texts.
pub(super) struct Who<'a> {
    pub is: &'a (dyn Fn(Snowflake) -> bool + Sync),
    /// What they are known to be called.
    pub names: &'a [String],
}

/// Which words a text was put into.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Words {
    /// A message nobody here changed, so any name that stands in the right place is theirs.
    Message,
    /// A topic, cut after so many characters. Somebody here may have written another name into it.
    Topic(usize),
}

enum Piece<'a> {
    Same(&'a str),
    /// A mention of them, as it was sent.
    Them(&'a str),
    /// Something else that got other words, and what those can begin with.
    Other(&'static [&'static str]),
}

/// What became of the mentions of somebody in a text.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum Found {
    /// The text with every mention of them naming nobody.
    Named(String),
    /// They are not named in it, or not any more.
    Nothing,
    /// They were mentioned, but the text is not what was made of what Discord had sent.
    Lost,
}

/// Takes every mention of them out of `shown`, which was made of `sent`.
pub(super) fn without(sent: &str, shown: &str, who: &Who<'_>, words: Words) -> Found {
    let mut pieces = Vec::new();
    let mut read = 0;
    for (range, token) in scan_discord(sent) {
        pieces.push(Piece::Same(&sent[read..range.start]));
        read = range.end;
        pieces.push(match token {
            DiscordToken::User(id) if (who.is)(id) => Piece::Them(&sent[range]),
            DiscordToken::User(_) | DiscordToken::Role(_) => Piece::Other(&["\\@", "@", "<@"]),
            DiscordToken::Channel(_) => Piece::Other(&["<#", "#"]),
            DiscordToken::Emoji { .. } => Piece::Other(&[":"]),
            DiscordToken::Time { .. } | DiscordToken::Command(_) => Piece::Other(&[""]),
        });
    }
    if !pieces.iter().any(|piece| matches!(piece, Piece::Them(_))) {
        return Found::Nothing;
    }
    pieces.push(Piece::Same(&sent[read..]));
    let fit = Fit {
        shown,
        pieces,
        names: who.names,
        words,
        is_cut: matches!(words, Words::Topic(most) if shown.chars().count() == most),
    };
    let mut out = String::with_capacity(shown.len());
    let mut copied = 0;
    let Some(found) = fit.found() else {
        return Found::Lost;
    };
    for (start, end) in found {
        out.push_str(&shown[copied..start]);
        out.push_str(words.sign());
        out.push_str(DELETED_PERSON);
        copied = end;
    }
    out.push_str(&shown[copied..]);
    if let Words::Topic(most) = words {
        out = out.chars().take(most).collect();
    }
    match out == shown {
        true => Found::Nothing,
        false => Found::Named(out),
    }
}

impl Words {
    fn sign(self) -> &'static str {
        match self {
            Self::Message => "\\@",
            Self::Topic(_) => "@",
        }
    }
}

struct Fit<'a> {
    shown: &'a str,
    pieces: Vec<Piece<'a>>,
    names: &'a [String],
    words: Words,
    /// The end is missing, so the rest of what was sent need not be there.
    is_cut: bool,
}

/// Where a piece could end, and whether it is a mention of them.
type End = (usize, bool);

/// A piece that stands somewhere for now.
struct Placed {
    at: usize,
    end: End,
    others: std::vec::IntoIter<End>,
}

impl Fit<'_> {
    /// Where they are named, when all pieces together make up the text.
    fn found(&self) -> Option<Vec<(usize, usize)>> {
        let mut failed = HashSet::new();
        let mut placed: Vec<Placed> = Vec::with_capacity(self.pieces.len());
        let (mut at, mut steps) = (0, 0);
        loop {
            let n = placed.len();
            let is_end = at == self.shown.len();
            if is_end && (n == self.pieces.len() || self.is_cut) {
                let theirs = placed.iter().filter(|piece| piece.end.1);
                return Some(theirs.map(|piece| (piece.at, piece.end.0)).collect());
            }
            let ends = match n < self.pieces.len() && !failed.contains(&(n, at)) {
                true => self.ends(n, at),
                false => Vec::new(),
            };
            steps += ends.len() + 1;
            let mut others = ends.into_iter();
            let mut next = others.next().map(|end| Placed { at, end, others });
            // Nothing fits here, so the last piece that could end elsewhere does.
            while next.is_none() {
                failed.insert((placed.len(), at));
                let mut last = placed.pop()?;
                at = last.at;
                next = last.others.next().map(|end| Placed { end, ..last });
            }
            if steps > STEPS {
                return None;
            }
            let next = next?;
            at = next.end.0;
            placed.push(next);
        }
    }

    /// Where a piece that begins at `at` could end, the likeliest first.
    fn ends(&self, n: usize, at: usize) -> Vec<End> {
        let (shown, rest) = (self.shown, &self.shown[at..]);
        let grown = |starts: &[&str]| -> Vec<End> {
            let begun = starts.iter().filter(|start| rest.starts_with(**start));
            begun
                .flat_map(|start| ends(shown, at + start.len()))
                .map(|end| (end, false))
                .collect()
        };
        let as_sent = match &self.pieces[n] {
            Piece::Same(text) => {
                return match rest.starts_with(text) {
                    true => vec![(at + text.len(), false)],
                    false if self.is_cut && text.starts_with(rest) => vec![(shown.len(), false)],
                    false => Vec::new(),
                };
            }
            Piece::Other(starts) => return grown(starts),
            Piece::Them(as_sent) => as_sent,
        };
        let is_message = self.words == Words::Message;
        if is_message && rest.starts_with(as_sent) {
            return vec![(at + as_sent.len(), true)];
        }
        let sign = self.words.sign();
        let Some(rest) = rest.strip_prefix(sign) else {
            // Named as a member with an account of their own, which stays.
            return if is_message {
                grown(&["@"])
            } else {
                Vec::new()
            };
        };
        let names = self.names.iter().filter(|name| !name.is_empty());
        let mut all: Vec<End> = names
            .filter_map(|name| match rest.starts_with(name.as_str()) {
                true => Some(at + sign.len() + name.len()),
                false => (self.is_cut && name.starts_with(rest)).then_some(shown.len()),
            })
            .map(|end| (end, true))
            .collect();
        if is_message {
            all.extend(ends(shown, at + sign.len()).map(|end| (end, true)));
        }
        all
    }
}

/// Every place where something could end that begins at `at`, the nearest first.
fn ends(text: &str, at: usize) -> impl Iterator<Item = usize> {
    let chars = text[at..].char_indices().take(LONGEST);
    chars.map(move |(n, c)| at + n + c.len_utf8())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn named(found: Found) -> Option<String> {
        match found {
            Found::Named(text) => Some(text),
            _ => None,
        }
    }

    fn message(sent: &str, shown: &str) -> Option<String> {
        let names = ["Ann".to_owned()];
        let who = Who {
            is: &|id| id.0 == 1,
            names: &names,
        };
        named(without(sent, shown, &who, Words::Message))
    }

    fn topic(sent: &str, shown: &str, most: usize) -> Option<String> {
        let names = ["Ann Lee".to_owned()];
        let who = Who {
            is: &|id| id.0 == 1,
            names: &names,
        };
        named(without(sent, shown, &who, Words::Topic(most)))
    }

    #[test]
    fn only_the_mention_goes_and_not_the_name_somebody_typed() {
        assert_eq!(
            message("\\@Ann Ann <@1> Ann", "\\@Ann Ann \\@Ann Ann").unwrap(),
            "\\@Ann Ann \\@Deleted user Ann"
        );
        assert_eq!(message("\\@Ann", "\\@Ann"), None);
        assert_eq!(message("`<@1>` \\@Ann", "`<@1>` \\@Ann"), None);
    }

    #[test]
    fn of_two_people_with_one_name_the_right_one_goes() {
        assert_eq!(
            message("<@2> and <@!1>, <@2>", "\\@Ann and \\@Ann, \\@Ann").unwrap(),
            "\\@Ann and \\@Deleted user, \\@Ann"
        );
        assert_eq!(
            message("<@2><@1>", "\\@Ann\\@Ann").unwrap(),
            "\\@Ann\\@Deleted user"
        );
    }

    #[test]
    fn a_name_from_before_and_other_things_do_not_mislead() {
        let shown = "\\@Old Ann: @[a role] <#00000000-0000-0000-0000-000000000000> :x: 12:00 hi";
        assert_eq!(
            message("<@1>: <@&5> <#6> <:x:7> <t:0:t> hi", shown).unwrap(),
            shown.replace("Old Ann", "Deleted user")
        );
        assert_eq!(message("ask <@1>", "ask @ann_here"), None);
        assert_eq!(
            message("ask <@1>", "ask <@1>").unwrap(),
            "ask \\@Deleted user"
        );
    }

    #[test]
    fn text_that_was_changed_stays() {
        assert_eq!(message("ask <@1> now", "ask \\@Ann later"), None);
        assert_eq!(topic("ask <@1>", "ask @Bob", 256), None);
        assert_eq!(
            topic("ask <@1>", "ask @Ann Lee", 256).unwrap(),
            "ask @Deleted user"
        );
    }

    #[test]
    fn a_topic_that_was_cut_loses_the_name_as_well() {
        assert_eq!(topic("ask <@1> now", "ask @An", 7).unwrap(), "ask @De");
        assert_eq!(
            topic("ask <@1> now", "ask @Ann Lee n", 14).unwrap(),
            "ask @Deleted u"
        );
        assert_eq!(topic("ask <@1> now", "ask @An", 256), None);
    }

    #[test]
    fn a_text_made_to_take_long_does_not() {
        let began = std::time::Instant::now();
        let sent = "<@2>".repeat(900) + "<@1>x";
        assert_eq!(message(&sent, &"\\@a".repeat(1300)), None);
        assert!(began.elapsed().as_secs() < 5);
    }
}
