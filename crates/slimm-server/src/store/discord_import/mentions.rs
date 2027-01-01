// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finds the mentions of a person in text that was put into slim-m's words, by what Discord had
//! sent: that says which of the names in it were mentions, and somebody typed the others.

use std::collections::HashSet;
use std::ops::Range;

use slimm_discord::ids::Snowflake;
use slimm_discord::text::{DiscordToken, scan_discord};

use crate::store::DELETED_PERSON;

/// The longest name, or other thing that stands where Discord had a number.
const LONGEST: usize = 100;
/// Looking stops after so many steps, so that a text made for it holds nobody up.
const STEPS: usize = 1_000_000;
/// The same for somebody who waits to read it.
const READING: usize = 20_000;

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
    Them(&'a str, Snowflake),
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
    let pieces = pieces(sent, who.is);
    if !pieces.iter().any(|piece| matches!(piece, Piece::Them(..))) {
        return Found::Nothing;
    }
    let fit = Fit {
        shown,
        pieces,
        names: &|_| who.names,
        words,
        steps: STEPS,
        has_members: false,
        is_cut: matches!(words, Words::Topic(most) if shown.chars().count() == most),
    };
    let mut out = String::with_capacity(shown.len());
    let mut copied = 0;
    let Some(found) = fit.found() else {
        return Found::Lost;
    };
    for (_, Range { start, end }) in found {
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

/// Everybody whom a message mentions and where, in the text that was made of `sent`. Nobody
/// when it is another one, since any place in it could then mean somebody else.
pub(super) fn meant<'n>(
    sent: &str,
    shown: &str,
    names: &(dyn Fn(Snowflake) -> &'n [String] + Sync),
) -> Vec<(Snowflake, Range<usize>)> {
    let fit = Fit {
        shown,
        pieces: pieces(sent, &|_| true),
        names,
        words: Words::Message,
        steps: READING,
        has_members: true,
        is_cut: false,
    };
    fit.found().unwrap_or_default()
}

fn pieces<'a>(sent: &'a str, is_them: &dyn Fn(Snowflake) -> bool) -> Vec<Piece<'a>> {
    let mut pieces = Vec::new();
    let mut read = 0;
    for (range, token) in scan_discord(sent) {
        pieces.push(Piece::Same(&sent[read..range.start]));
        read = range.end;
        pieces.push(match token {
            DiscordToken::User(id) if is_them(id) => Piece::Them(&sent[range], id),
            DiscordToken::User(_) | DiscordToken::Role(_) => Piece::Other(&["\\@", "@", "<@"]),
            DiscordToken::Channel(_) => Piece::Other(&["<#", "#"]),
            DiscordToken::Emoji { .. } => Piece::Other(&[":", "\\:"]),
            DiscordToken::Time { .. } | DiscordToken::Command(_) => Piece::Other(&[""]),
        });
    }
    pieces.push(Piece::Same(&sent[read..]));
    pieces
}

impl Words {
    fn sign(self) -> &'static str {
        match self {
            Self::Message => "\\@",
            Self::Topic(_) => "@",
        }
    }
}

struct Fit<'a, 'n> {
    shown: &'a str,
    pieces: Vec<Piece<'a>>,
    names: &'a (dyn Fn(Snowflake) -> &'n [String] + Sync),
    words: Words,
    steps: usize,
    /// Members with an account of their own are looked for as well.
    has_members: bool,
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

impl Fit<'_, '_> {
    /// Who is named where, when all pieces together make up the text.
    fn found(&self) -> Option<Vec<(Snowflake, Range<usize>)>> {
        let mut failed = HashSet::new();
        let mut placed: Vec<Placed> = Vec::with_capacity(self.pieces.len());
        let (mut at, mut steps) = (0, 0);
        loop {
            let n = placed.len();
            let is_end = at == self.shown.len();
            if is_end && (n == self.pieces.len() || self.is_cut) {
                let all = placed.iter().zip(&self.pieces);
                let theirs = all.filter_map(|(placed, piece)| match piece {
                    Piece::Them(_, id) if placed.end.1 => Some((*id, placed.at..placed.end.0)),
                    _ => None,
                });
                return Some(theirs.collect());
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
            if steps > self.steps {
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
        let (as_sent, id) = match &self.pieces[n] {
            Piece::Same(text) => {
                return match rest.starts_with(text) {
                    true => vec![(at + text.len(), false)],
                    false if self.is_cut && text.starts_with(rest) => vec![(shown.len(), false)],
                    false => Vec::new(),
                };
            }
            Piece::Other(starts) => return grown(starts),
            Piece::Them(as_sent, id) => (*as_sent, *id),
        };
        let is_message = self.words == Words::Message;
        if is_message && rest.starts_with(as_sent) {
            return vec![(at + as_sent.len(), true)];
        }
        let mut sign = self.words.sign();
        if self.has_members && !rest.starts_with(sign) {
            sign = "@";
        }
        let Some(rest) = rest.strip_prefix(sign) else {
            // Named as a member with an account of their own, which stays.
            return if is_message {
                grown(&["@"])
            } else {
                Vec::new()
            };
        };
        let names = (self.names)(id).iter().filter(|name| !name.is_empty());
        let mut all: Vec<End> = names
            .filter_map(|name| match rest.starts_with(name.as_str()) {
                true => Some(at + sign.len() + name.len()),
                false => (self.is_cut && name.starts_with(rest)).then_some(shown.len()),
            })
            .map(|end| (end, true))
            .collect();
        if is_message {
            // Whoever reads one sees only the name in its place, so it never takes a line with it.
            let ends = ends(shown, at + sign.len())
                .take_while(|end| !self.has_members || !shown[..*end].ends_with('\n'));
            all.extend(ends.map(|end| (end, true)));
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

    fn who_is_where(sent: &str, shown: &str) -> Vec<(u64, String)> {
        let names = [
            vec!["Ann".to_owned(), "ann_here".to_owned()],
            vec!["a] *b* @c \\@d \u{1f600}".to_owned()],
        ];
        let of = |id: Snowflake| names.get(id.0 as usize - 1).map_or(&[][..], Vec::as_slice);
        let found = meant(sent, shown, &of).into_iter();
        found.map(|(id, at)| (id.0, shown[at].to_owned())).collect()
    }

    #[test]
    fn everybody_is_found_whatever_they_are_called() {
        let odd = "\\@a] *b* @c \\@d \u{1f600}";
        let of = |id, name: &str| (id, name.to_owned());
        assert_eq!(
            who_is_where("<@2><@1> <@!2>\\@Ann", &format!("{odd}\\@Ann {odd}\\@Ann")),
            [of(2, odd), of(1, "\\@Ann"), of(2, odd)]
        );
        assert_eq!(
            who_is_where("<@1><@1>s <@&5>", "\\@Ann@ann_heres @[ann_here]"),
            [of(1, "\\@Ann"), of(1, "@ann_here")]
        );
        // Called something else by now, and somebody whose number nobody knew.
        assert_eq!(
            who_is_where("<@1> asks <@7>: `<@2>`", "\\@Old Ann asks <@7>: `<@2>`"),
            [of(1, "\\@Old Ann"), of(7, "<@7>")]
        );
        assert_eq!(who_is_where("ask <@1> now", "ask \\@Ann later"), []);
        assert_eq!(who_is_where("ask <@1>", "ask \\@Old Ann\n_a note_"), []);
    }

    #[test]
    fn a_text_made_to_take_long_does_not() {
        let began = std::time::Instant::now();
        let sent = "<@2>".repeat(900) + "<@1>x";
        assert_eq!(message(&sent, &"\\@a".repeat(1300)), None);
        assert_eq!(who_is_where(&sent, &"\\@a".repeat(1300)), []);
        assert!(began.elapsed().as_secs() < 5);
    }
}
