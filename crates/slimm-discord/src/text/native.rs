// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! slim-m's mention grammar found and written the way Discord does.

use std::ops::Range;

use super::{DiscordNames, code_end, escaped, time};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NativeToken<'a> {
    User(&'a str),
    Role(&'a str),
    Channel(&'a str),
    Emoji(&'a str),
}

/// Every mention and custom emoji outside code, in order; `@everyone` and `@here` read as names.
pub fn scan_native(text: &str) -> Vec<(Range<usize>, NativeToken<'_>)> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(step) = text[at..].find(['@', '<', ':', '`']) {
        at += step;
        if let Some(end) = code_end(text, at) {
            at = end;
            continue;
        }
        // The number in it is no emoji, whatever one is called.
        if let Some(length) = time::length(&text[at..]) {
            at += length;
            continue;
        }
        match (!escaped(text, at)).then(|| read(&text[at..])).flatten() {
            Some((len, token)) => {
                found.push((at..at + len, token));
                at += len;
            }
            None => at += 1,
        }
    }
    found
}

fn read(rest: &str) -> Option<(usize, NativeToken<'_>)> {
    if let Some(name) = rest.strip_prefix("@[") {
        let end = name.find([']', '\n'])?;
        let whole = name.as_bytes()[end] == b']' && !name[..end].trim().is_empty();
        return whole.then(|| (end + 3, NativeToken::Role(name[..end].trim())));
    }
    if let Some(name) = rest.strip_prefix('@') {
        let run = |b: &u8| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-');
        let len = name.bytes().take_while(|b| run(b)).count();
        let name = name[..len].trim_end_matches(['.', '-']);
        let opens = name.starts_with(|c: char| c.is_ascii_alphanumeric() || c == '_');
        return opens.then_some((name.len() + 1, NativeToken::User(name)));
    }
    if let Some(id) = rest.strip_prefix("<#") {
        let end = id.find('>')?;
        let uuid = (32..=36).contains(&end)
            && id[..end]
                .bytes()
                .all(|b| b.is_ascii_hexdigit() || b == b'-');
        return uuid.then(|| (end + 3, NativeToken::Channel(&id[..end])));
    }
    let name = rest.strip_prefix(':')?;
    let len = name
        .bytes()
        .take_while(|b| b.is_ascii_alphanumeric() || matches!(*b, b'_' | b'+' | b'-'))
        .count();
    let closed = (1..=32).contains(&len) && name.as_bytes().get(len) == Some(&b':');
    closed.then(|| (len + 2, NativeToken::Emoji(&name[..len])))
}

/// `text` as Discord writes it, with every name that `names` knows.
pub fn to_discord(text: &str, names: &DiscordNames) -> String {
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    for (range, token) in scan_native(text) {
        let written = match token {
            NativeToken::User(name) => names
                .users
                .get(&name.to_lowercase())
                .map(|id| format!("<@{id}>")),
            NativeToken::Role(name) => names
                .roles
                .get(&name.to_lowercase())
                .map(|id| format!("<@&{id}>")),
            NativeToken::Channel(id) => names.channels.get(id).map(|id| format!("<#{id}>")),
            NativeToken::Emoji(name) => names.emoji.get(&name.to_lowercase()).map(|emoji| {
                let a = if emoji.animated { "a" } else { "" };
                format!("<{a}:{}:{}>", emoji.name, emoji.id)
            }),
        };
        let Some(written) = written else { continue };
        out.push_str(&text[copied..range.start]);
        out.push_str(&written);
        copied = range.end;
    }
    out.push_str(&text[copied..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::Snowflake;
    use crate::text::NamedEmoji;

    const CHANNEL: &str = "01900000-0000-7000-8000-000000000001";

    fn emoji(native: &str, name: &str, id: u64) -> (String, NamedEmoji) {
        let emoji = NamedEmoji {
            id: Snowflake(id),
            name: name.to_owned(),
            animated: native != name,
        };
        (native.to_owned(), emoji)
    }

    fn names() -> DiscordNames {
        DiscordNames {
            users: [("bob".to_owned(), Snowflake(1))].into(),
            roles: [("core team".to_owned(), Snowflake(2))].into(),
            channels: [(CHANNEL.to_owned(), Snowflake(3))].into(),
            emoji: [emoji("blob", "blob", 4), emoji("wave_9f", "Wave", 5)].into(),
        }
    }

    #[test]
    fn names_become_ids() {
        let text = format!("hi @Bob, @[Core Team] in <#{CHANNEL}> :blob: :wave_9f:");
        assert_eq!(
            to_discord(&text, &names()),
            "hi <@1>, <@&2> in <#3> <:blob:4> <a:Wave:5>"
        );
        assert_eq!(to_discord("thanks @bob.", &names()), "thanks <@1>.");
    }

    #[test]
    fn what_is_no_mention_stays() {
        for text in [
            "@",
            "@[",
            "@[]",
            "@nobody",
            "\\@bob",
            "`@bob`",
            ":nope:",
            "12:30:45",
            "<#zz>",
            "@[Core\nTeam]",
        ] {
            assert_eq!(to_discord(text, &names()), text);
        }
    }

    #[test]
    fn a_time_holds_no_emoji() {
        let mut names = names();
        let five = NamedEmoji {
            id: Snowflake(6),
            name: "5".to_owned(),
            animated: false,
        };
        names.emoji.insert("5".to_owned(), five);
        let text = "<t:5:R> :5: <t:100:R>";
        assert_eq!(to_discord(text, &names), "<t:5:R> <:5:6> <t:100:R>");
        let shown = super::super::with_standard_emoji("<t:100:R> :100:");
        assert_eq!(shown, "<t:100:R> \u{1f4af}");
    }

    #[test]
    fn both_ways_give_the_text_back() {
        let there = super::super::NativeNames {
            users: [(Snowflake(1), "bob".to_owned())].into(),
            roles: [(Snowflake(2), "Core Team".to_owned())].into(),
            channels: [(Snowflake(3), CHANNEL.to_owned())].into(),
            emoji: [(Snowflake(4), "blob".to_owned())].into(),
        };
        let sent = "<@1> \u{65e5} <@&2> <#3> <:blob:4>";
        assert_eq!(
            to_discord(&super::super::to_native(sent, &there, None), &names()),
            sent
        );
    }
}
