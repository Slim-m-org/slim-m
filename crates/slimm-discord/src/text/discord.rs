// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's markup found and written the way slim-m does.

use std::ops::Range;

use super::{AllowedMentions, NativeNames, code_end, escaped};
use crate::ids::Snowflake;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiscordToken<'a> {
    User(Snowflake),
    Role(Snowflake),
    Channel(Snowflake),
    Emoji {
        name: &'a str,
        id: Snowflake,
    },
    Time {
        unix: i64,
        style: &'a str,
    },
    /// `</name sub:id>`: a link to a command.
    Command(&'a str),
}

/// Every piece of Discord markup outside code, in order.
pub fn scan_discord(text: &str) -> Vec<(Range<usize>, DiscordToken<'_>)> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(step) = text[at..].find(['<', '`']) {
        at += step;
        if let Some(end) = code_end(text, at) {
            at = end;
            continue;
        }
        let token = text[at..].find('>').and_then(|len| {
            let inside = text[at..at + len].strip_prefix('<')?;
            read(inside).map(|token| (at..at + len + 1, token))
        });
        match token {
            Some((range, token)) => {
                at = range.end;
                found.push((range, token));
            }
            None => at += 1,
        }
    }
    found
}

fn read(inside: &str) -> Option<DiscordToken<'_>> {
    if let Some(id) = inside.strip_prefix("@&") {
        return Snowflake::parse(id).map(DiscordToken::Role);
    }
    if let Some(id) = inside.strip_prefix('@') {
        let id = id.strip_prefix('!').unwrap_or(id);
        return Snowflake::parse(id).map(DiscordToken::User);
    }
    if let Some(id) = inside.strip_prefix('#') {
        return Snowflake::parse(id).map(DiscordToken::Channel);
    }
    if let Some(rest) = inside.strip_prefix("t:") {
        let (unix, style) = rest.split_once(':').unwrap_or((rest, "f"));
        return unix
            .parse()
            .ok()
            .map(|unix| DiscordToken::Time { unix, style });
    }
    if let Some(command) = inside.strip_prefix('/') {
        let (name, id) = command.rsplit_once(':')?;
        return Snowflake::parse(id).map(|_| DiscordToken::Command(name));
    }
    let (name, id) = inside
        .strip_prefix('a')
        .unwrap_or(inside)
        .strip_prefix(':')?
        .split_once(':')?;
    Snowflake::parse(id).map(|id| DiscordToken::Emoji { name, id })
}

/// `text` as slim-m stores it. Whoever `allowed` leaves out is written so that nobody is pinged.
pub fn to_native(text: &str, names: &NativeNames, allowed: Option<&AllowedMentions>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    for (range, token) in scan_discord(text) {
        let Some(written) = write(&token, names, allowed) else {
            continue;
        };
        plain(&mut out, &text[copied..range.start], allowed);
        out.push_str(&written);
        copied = range.end;
    }
    plain(&mut out, &text[copied..], allowed);
    out
}

fn write(
    token: &DiscordToken<'_>,
    names: &NativeNames,
    allowed: Option<&AllowedMentions>,
) -> Option<String> {
    let quiet = |pings: bool| if pings { "" } else { "\\" };
    match token {
        DiscordToken::User(id) => {
            let pings = allowed.is_none_or(|a| a.user(*id));
            Some(format!("{}@{}", quiet(pings), names.users.get(id)?))
        }
        DiscordToken::Role(id) => {
            let name = names.roles.get(id)?;
            let pings = allowed.is_none_or(|a| a.role(*id));
            Some(match name.contains([']', '\n']) {
                true => format!("\\@{name}"),
                false => format!("{}@[{name}]", quiet(pings)),
            })
        }
        DiscordToken::Channel(id) => Some(format!("<#{}>", names.channels.get(id)?)),
        DiscordToken::Emoji { name, id } => {
            let known = names.emoji.get(id).map_or(*name, String::as_str);
            Some(format!(":{known}:"))
        }
        DiscordToken::Time { unix, style } => Some(clock(*unix, style)),
        DiscordToken::Command(name) => Some(format!("/{name}")),
    }
}

/// Copies text between tokens, taking the ping out of a bare `@name` that may not have one.
fn plain(out: &mut String, text: &str, allowed: Option<&AllowedMentions>) {
    let Some(allowed) = allowed else {
        out.push_str(text);
        return;
    };
    let mut at = 0;
    while let Some(step) = text[at..].find(['@', '`']) {
        let next = at + step;
        out.push_str(&text[at..next]);
        if let Some(end) = code_end(text, next) {
            out.push_str(&text[next..end]);
            at = end;
            continue;
        }
        if text.as_bytes()[next] == b'@' && !escaped(text, next) {
            let rest = &text[next + 1..];
            let everyone = ["everyone", "here"]
                .iter()
                .any(|word| rest.starts_with(word));
            let pings = if everyone {
                allowed.everyone()
            } else {
                allowed.any_user()
            };
            if !pings {
                out.push('\\');
            }
        }
        out.push_str(&text[next..=next]);
        at = next + 1;
    }
    out.push_str(&text[at..]);
}

/// slim-m has no live clock in text, so a timestamp is written out, always in UTC.
fn clock(unix: i64, style: &str) -> String {
    let iso = crate::time::iso(unix.clamp(-62_135_596_800, 253_402_300_799) * 1000);
    let (date, time) = (&iso[..10], &iso[11..19]);
    match style {
        "d" | "D" => date.to_owned(),
        "t" => format!("{} UTC", &time[..5]),
        "T" => format!("{time} UTC"),
        _ => format!("{date} {} UTC", &time[..5]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names() -> NativeNames {
        NativeNames {
            users: [(Snowflake(1), "bob".to_owned())].into(),
            roles: [
                (Snowflake(2), "Core Team".to_owned()),
                (Snowflake(4), "a]b".to_owned()),
            ]
            .into(),
            channels: [(Snowflake(3), "0190".to_owned())].into(),
            emoji: [(Snowflake(8), "blob_9f".to_owned())].into(),
        }
    }

    fn plainly(text: &str) -> String {
        to_native(text, &names(), None)
    }

    #[test]
    fn ids_become_names() {
        assert_eq!(
            plainly("hi <@1> and <@!1>, <@&2> in <#3>"),
            "hi @bob and @bob, @[Core Team] in <#0190>"
        );
        assert_eq!(
            plainly("<:blob:9> <a:wave:9> </play song:5>"),
            ":blob: :wave: /play song"
        );
        assert_eq!(plainly("<:blob:8>"), ":blob_9f:");
    }

    #[test]
    fn a_role_name_the_grammar_cannot_hold_is_plain_text() {
        assert_eq!(plainly("<@&4>"), "\\@a]b");
    }

    #[test]
    fn what_nobody_knows_and_what_is_code_stays() {
        for text in [
            "<@99>",
            "<b>",
            "a < b > c",
            "`<@1>`",
            "```\n<@1>\n```",
            "<",
            "`",
        ] {
            assert_eq!(plainly(text), text);
        }
    }

    #[test]
    fn a_timestamp_is_written_out() {
        assert_eq!(plainly("<t:1462015105>"), "2016-04-30 11:18 UTC");
        assert_eq!(
            plainly("<t:1462015105:d> <t:1462015105:T>"),
            "2016-04-30 11:18:25 UTC"
        );
        assert!(!plainly("<t:99999999999999999:R>").is_empty());
    }

    #[test]
    fn only_allowed_mentions_ping() {
        let none = AllowedMentions {
            parse: Some(vec![]),
            ..Default::default()
        };
        assert_eq!(
            to_native("<@1> <@&2> @everyone @bob `@here`", &names(), Some(&none)),
            "\\@bob \\@[Core Team] \\@everyone \\@bob `@here`"
        );
        let bob = AllowedMentions {
            users: Some(vec![Snowflake(1)]),
            ..none
        };
        assert_eq!(
            to_native("<@1> @here", &names(), Some(&bob)),
            "@bob \\@here"
        );
    }

    #[test]
    fn text_in_other_scripts_is_not_cut() {
        assert_eq!(
            plainly("\u{65e5}\u{672c}<@1>\u{1f600}"),
            "\u{65e5}\u{672c}@bob\u{1f600}"
        );
    }
}
