// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Slack's text in the Markdown a Space reads. People and channels become the tokens the copy
//! looks up; whatever else could mean something in Markdown is written so that it does not.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::Snowflake;

use crate::emoji;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Named {
    pub number: Snowflake,
    pub name: String,
}

/// Who and what the ids in a text stand for.
#[derive(Debug, Default)]
pub struct Names {
    pub people: HashMap<String, Named>,
    pub channels: HashMap<String, Named>,
    /// Channels whose names stay out of topics and titles, which people who are not in them read.
    pub private: HashSet<String>,
}

/// The three characters Slack writes in another way.
pub fn decoded(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
}

/// At most `longest` characters of `text`.
pub fn cut(text: String, longest: usize) -> String {
    match text.char_indices().nth(longest) {
        Some((at, _)) => text[..at].to_owned(),
        None => text,
    }
}

/// `text` so that it shows as it is. `at_start` says whether a line begins with it.
pub fn plain(text: &str, at_start: bool) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    for (n, &c) in chars.iter().enumerate() {
        let before = n.checked_sub(1).map(|n| chars[n]);
        let after = chars.get(n + 1).copied();
        let begins_line = before.map_or(at_start, |c| c == '\n');
        let is_word = |c: Option<char>| c.is_some_and(char::is_alphanumeric);
        let is_special = match c {
            '\\' => after.is_none_or(|c| c.is_ascii_punctuation()),
            '*' | '`' => true,
            '_' => !(is_word(before) && is_word(after)),
            '~' | '|' => after == Some(c) || before == Some(c),
            '@' => before != Some('<') && !is_word(before) && is_word(after),
            '[' => true,
            '<' => after.is_some_and(|c| "@#:!/at".contains(c)),
            '#' => begins_line && matches!(after, Some(' ' | '#')),
            '>' => begins_line,
            '-' | '+' => begins_line && after == Some(' '),
            _ => false,
        };
        if is_special {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// `url` without the key to the files of a workspace, which nobody who reads it may have.
pub fn without_key(url: &str) -> &str {
    match url.split_once('?') {
        Some((bare, query)) if query.contains("t=xox") => bare,
        _ => url,
    }
}

/// A link with its words, or only the address where they are the same.
pub fn link(url: &str, label: &str) -> String {
    let (url, label) = (without_key(url), without_key(label));
    let label = label.trim();
    let bare = url.strip_prefix("mailto:").unwrap_or(url);
    let is_web = url.starts_with("https://") || url.starts_with("http://");
    if !is_web || label.is_empty() || label == url {
        return match label.is_empty() || label == bare {
            true if is_web => url.to_owned(),
            true => plain(bare, false),
            false => format!("{} ({})", plain(label, false), plain(bare, false)),
        };
    }
    let url = url
        .replace('(', "%28")
        .replace(')', "%29")
        .replace(' ', "%20");
    let label = plain(label, false).replace(']', "\\]").replace('\n', " ");
    format!("[{label}]({url})")
}

pub fn person(names: &Names, id: &str, label: Option<&str>) -> String {
    match names.people.get(id) {
        Some(known) => format!("<@{}>", known.number),
        None => format!(
            "\\@{}",
            label.filter(|l| !l.is_empty()).unwrap_or("somebody")
        ),
    }
}

pub fn channel(names: &Names, id: &str, label: Option<&str>) -> String {
    match (names.channels.get(id), label.filter(|l| !l.is_empty())) {
        (Some(known), _) => format!("<#{}>", known.number),
        (None, Some(label)) => format!("#{label}"),
        (None, None) => PRIVATE.to_owned(),
    }
}

pub fn emoji(name: &str) -> String {
    let own = name.split("::").next().unwrap_or(name);
    emoji::standard(name).unwrap_or_else(|| format!(":{own}:"))
}

pub fn fenced(code: &str) -> String {
    format!(
        "```\n{}\n```",
        code.trim_matches('\n').replace("```", "`\u{200b}``")
    )
}

pub fn inline_code(code: &str) -> String {
    let code = code.replace(['`', '\n'], " ");
    match code.trim().is_empty() {
        true => code,
        false => format!("`{code}`"),
    }
}

/// Puts `mark` around `text`, outside of the blanks at its ends, where it would mean nothing.
pub fn wrapped(text: &str, mark: &str) -> String {
    let inner = text.trim();
    if inner.is_empty() {
        return text.to_owned();
    }
    let begins = text.len() - text.trim_start().len();
    let ends = text.trim_end().len();
    format!("{}{mark}{inner}{mark}{}", &text[..begins], &text[ends..])
}

/// What Slack calls mrkdwn, which people never see but which every message has.
pub fn from_mrkdwn(text: &str, names: &Names) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find("```") {
        let after = &rest[at + 3..];
        let Some(end) = after.find("```") else { break };
        lines(&mut out, &rest[..at], names);
        begin_line(&mut out);
        out.push_str(&fenced(&code(&after[..end])));
        rest = &after[end + 3..];
        if !rest.is_empty() && !rest.starts_with('\n') {
            out.push('\n');
        }
    }
    lines(&mut out, rest, names);
    out
}

fn begin_line(out: &mut String) {
    if !out.is_empty() && !out.ends_with('\n') {
        out.push('\n');
    }
}

/// Code as it was typed: a link in it is only its words.
fn code(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        let inside = rest[at + 1..].split_once('>');
        let Some((token, after)) = inside else {
            rest = &rest[at..];
            break;
        };
        let shown = token.split_once('|').map_or(token, |(_, label)| label);
        out.push_str(shown.strip_prefix("mailto:").unwrap_or(shown));
        rest = after;
    }
    out.push_str(rest);
    decoded(&out)
}

fn lines(out: &mut String, text: &str, names: &Names) {
    let mut quotes_all = false;
    for (n, line) in text.split('\n').enumerate() {
        if n > 0 {
            out.push('\n');
        }
        let mut line = line;
        if !quotes_all && let Some(rest) = line.strip_prefix("&gt;&gt;&gt;") {
            quotes_all = true;
            line = rest.trim_start();
        } else if !quotes_all && let Some(rest) = line.strip_prefix("&gt;") {
            out.push_str("> ");
            line = rest.trim_start();
        }
        if quotes_all {
            out.push_str("> ");
        }
        let bullet = line.trim_start();
        if let Some(item) = bullet
            .strip_prefix("\u{2022} ")
            .or(bullet.strip_prefix("\u{25e6} "))
        {
            out.push_str(&" ".repeat((line.len() - bullet.len()).min(8)));
            out.push_str("- ");
            line = item;
        }
        let at_start = out.is_empty() || out.ends_with('\n');
        out.push_str(&styled(line, names, at_start, 0));
    }
}

/// What Slack shows to somebody who is not in a channel.
const PRIVATE: &str = "#private-channel";
const SOMEBODY: &str = "@somebody";
const LONGEST_TITLE: usize = 60;
/// Nobody nests this deep, and a text made to does not get to use up the stack.
const DEEPEST: usize = 4;

fn styled(line: &str, names: &Names, at_start: bool, depth: usize) -> String {
    let mut out = String::with_capacity(line.len());
    let mut held = String::new();
    let mut rest = line;
    let mut before = None;
    // Marks that nothing further on ends, so that a line full of them is not read again for each.
    let mut open_ended = String::new();
    while let Some(c) = rest.chars().next() {
        let is_open = before.is_none_or(|c: char| !c.is_alphanumeric());
        let found = match c {
            _ if open_ended.contains(c) => None,
            '<' => rest[1..]
                .find('>')
                .map(|end| (token(&rest[1..=end], names), end + 2)),
            '`' => rest[1..]
                .find('`')
                .filter(|end| *end > 0)
                .map(|end| (inline_code(&code(&rest[1..=end])), end + 2)),
            ':' => emoji_at(rest),
            '*' | '_' | '~' if is_open && depth < DEEPEST => closing(rest, c).map(|end| {
                let inner = styled(&rest[1..end], names, false, depth + 1);
                let mark = match c {
                    '*' => "**",
                    '_' => "_",
                    _ => "~~",
                };
                (wrapped(&inner, mark), end + 1)
            }),
            _ => None,
        };
        let Some((written, taken)) = found else {
            let is_looked_for = match c {
                '<' => !rest.contains('>'),
                '`' => !rest[1..].contains('`'),
                ':' => !rest[1..].contains(':'),
                '*' | '_' | '~' => is_open && begins_style(rest, c) && depth < DEEPEST,
                _ => false,
            };
            if is_looked_for && !open_ended.contains(c) {
                open_ended.push(c);
            }
            held.push(c);
            before = Some(c);
            rest = &rest[c.len_utf8()..];
            continue;
        };
        flush(&mut out, &mut held, at_start);
        out.push_str(&written);
        before = Some(c);
        rest = &rest[taken..];
    }
    flush(&mut out, &mut held, at_start);
    out
}

fn flush(out: &mut String, held: &mut String, at_start: bool) {
    let text = plain(&decoded(held), at_start && out.is_empty());
    out.push_str(&text);
    held.clear();
}

fn begins_style(rest: &str, mark: char) -> bool {
    let first = rest[1..].chars().next();
    first.is_some_and(|c| !c.is_whitespace() && c != mark)
}

/// Where the style that `rest` begins with ends: the same mark after a word and before none.
fn closing(rest: &str, mark: char) -> Option<usize> {
    if !begins_style(rest, mark) {
        return None;
    }
    let mut last = mark;
    for (at, c) in rest.char_indices().skip(1) {
        let after = rest[at + c.len_utf8()..].chars().next();
        let is_end = c == mark && !last.is_whitespace();
        if is_end && after.is_none_or(|c| !c.is_alphanumeric()) {
            return Some(at);
        }
        last = c;
    }
    None
}

fn emoji_at(rest: &str) -> Option<(String, usize)> {
    let mut end = rest[1..].find(':')? + 1;
    if rest[end..].starts_with("::skin-tone-") {
        end += 2 + rest[end + 2..].find(':')?;
    }
    let name = &rest[1..end];
    let fits = |b: u8| b.is_ascii_alphanumeric() || b"_-+:'".contains(&b);
    let is_name = !name.is_empty() && name.bytes().all(fits);
    let is_number = name.bytes().all(|b| b.is_ascii_digit());
    (is_name && !is_number).then(|| (emoji(name), end + 1))
}

/// A line that is shown as it stands, such as a topic: `who` and `place` write people and channels.
fn unformatted(
    text: &str,
    who: impl Fn(&str, Option<&str>) -> String,
    place: impl Fn(&str, Option<&str>) -> String,
) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(at) = rest.find('<') {
        out.push_str(&decoded(&rest[..at]));
        let Some((inside, after)) = rest[at + 1..].split_once('>') else {
            rest = &rest[at..];
            break;
        };
        rest = after;
        let (what, label) = match inside.split_once('|') {
            Some((what, label)) => (what, Some(label)),
            None => (inside, None),
        };
        if let Some(id) = what.strip_prefix('@') {
            out.push_str(&who(id, label));
        } else if let Some(id) = what.strip_prefix('#') {
            out.push_str(&place(id, label));
        } else {
            let shown = label.unwrap_or(what);
            out.push_str(&decoded(shown.trim_start_matches("mailto:")));
        }
    }
    out.push_str(&decoded(rest));
    out
}

/// A topic, in which the copy looks people and channels up as in a message.
pub fn topic(text: &str, names: &Names) -> String {
    let who = |id: &str, label: Option<&str>| {
        person(names, id, label).trim_start_matches('\\').to_owned()
    };
    unformatted(text, who, |id, label| match names.private.contains(id) {
        true => PRIVATE.to_owned(),
        false => channel(names, id, label),
    })
}

/// What a thread is called: the first words of the message it hangs off. Nobody is named in it,
/// because a name there would outlast the person when they are removed or names are hidden.
pub fn title(text: &str, names: &Names) -> String {
    let place = |id: &str, label: Option<&str>| {
        let known = names
            .channels
            .get(id)
            .filter(|_| !names.private.contains(id));
        let label = label.filter(|_| !names.private.contains(id));
        let name = known.map(|known| known.name.as_str()).or(label);
        name.map_or_else(|| PRIVATE.to_owned(), |name| format!("#{name}"))
    };
    let who = |_: &str, _: Option<&str>| SOMEBODY.to_owned();
    let words = unformatted(text, who, place).replace(['*', '`'], "");
    let words = words
        .split_whitespace()
        .skip_while(|word| *word == SOMEBODY);
    let words: Vec<&str> = words.take(LONGEST_TITLE).collect();
    let words = words.join(" ");
    match words.chars().count() > LONGEST_TITLE {
        true => words
            .chars()
            .take(LONGEST_TITLE - 3)
            .chain("...".chars())
            .collect(),
        false => words,
    }
}

/// What stands between `<` and `>`.
fn token(inside: &str, names: &Names) -> String {
    let (what, label) = match inside.split_once('|') {
        Some((what, label)) => (what, Some(decoded(label))),
        None => (inside, None),
    };
    let label = label.as_deref();
    if let Some(id) = what.strip_prefix('@') {
        return person(names, id, label);
    }
    if let Some(id) = what.strip_prefix('#') {
        return channel(names, id, label);
    }
    let Some(special) = what.strip_prefix('!') else {
        return link(&decoded(what), label.unwrap_or(""));
    };
    if let Some(date) = special.strip_prefix("date^") {
        let seconds = date.split('^').next().and_then(|s| s.parse::<i64>().ok());
        return match seconds {
            Some(seconds) => format!("<t:{seconds}:f>"),
            None => plain(label.unwrap_or(""), false),
        };
    }
    match (special, label) {
        ("here" | "channel" | "everyone", _) => format!("@{special}"),
        (_, Some(label)) => format!("\\@{}", label.trim_start_matches('@')),
        _ => "\\@group".to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names() -> Names {
        Names {
            people: [("U1".to_owned(), named(11, "Ann"))].into(),
            channels: [
                ("C1".to_owned(), named(22, "general")),
                ("G1".to_owned(), named(33, "layoffs")),
            ]
            .into(),
            private: ["G1".to_owned()].into(),
        }
    }

    fn named(number: u64, name: &str) -> Named {
        Named {
            number: Snowflake(number),
            name: name.to_owned(),
        }
    }

    #[test]
    fn topics_and_titles_have_no_markup() {
        let text = "ask <@U1> or <@U9> in <#C1>, see <https://a.example|the *page*> &amp; :tada:";
        let topic = "ask <@11> or @somebody in <#22>, see the *page* & :tada:";
        assert_eq!(super::topic(text, &names()), topic);
        assert_eq!(
            title(text, &names()),
            "ask @somebody or @somebody in #general, see the page & :t..."
        );
        assert_eq!(title("<@U1> <@U9> which boat?", &names()), "which boat?");
        for shown in [
            super::topic("<#G1|layoffs>", &names()),
            title("<#G1|layoffs>", &names()),
        ] {
            assert_eq!(shown, "#private-channel");
        }
        assert_eq!(title(&"word ".repeat(50), &names()).chars().count(), 60);
    }

    #[test]
    fn mrkdwn_becomes_markdown() {
        for (slack, wanted) in [
            ("*bold* _it_ ~gone~ `a*b`", "**bold** _it_ ~~gone~~ `a*b`"),
            ("*both _of them_*", "**both _of them_**"),
            (
                "2 * 3 * 4 and snake_case_name",
                "2 \\* 3 \\* 4 and snake_case_name",
            ),
            ("a &lt;b&gt; &amp;amp; c", "a <b> &amp; c"),
            ("hi <@U1> and <@U9|ann>", "hi <@11> and \\@ann"),
            (
                "<#C1|general> <#C9|old> <#C8>",
                "<#22> #old #private-channel",
            ),
            (
                "<https://a.example/x_(y)|the *page*>",
                "[the \\*page\\*](https://a.example/x_%28y%29)",
            ),
            ("<https://a.example>", "https://a.example"),
            ("<mailto:a@b.example|a@b.example>", "a@b.example"),
            (
                "<!here> <!subteam^S1|@ops> <!subteam^S2>",
                "@here \\@ops \\@group",
            ),
            ("<!date^1392734382^{date}|then>", "<t:1392734382:f>"),
            ("&gt; said\nnot", "> said\nnot"),
            ("&gt;&gt;&gt; one\ntwo", "> one\n> two"),
            ("\u{2022} one\n    \u{25e6} two", "- one\n    - two"),
            (
                ":wave::skin-tone-3: :blob: at 10:30:00",
                "\u{1f44b}\u{1f3fc} :blob: at 10:30:00",
            ),
            (
                "x ```let a = &lt;<http://b.c|b.c>;``` y",
                "x \n```\nlet a = <b.c;\n```\n y",
            ),
            ("# no title\n- no list", "\\# no title\n\\- no list"),
            (
                "&lt;@11&gt; [a](b) @bob a@bob.c",
                "\\<@11> \\[a](b) \\@bob a@bob.c",
            ),
            ("*open", "\\*open"),
        ] {
            assert_eq!(from_mrkdwn(slack, &names()), wanted, "{slack}");
        }
    }

    #[test]
    fn nesting_without_end_is_not_followed() {
        let text = "*_".repeat(20_000) + "a" + &"_*".repeat(20_000);
        assert!(from_mrkdwn(&text, &names()).contains('a'));
        // Each of these begins something that never ends.
        for piece in ["*a ", "<", "`a\n", ":a ", "_a <"] {
            let text = piece.repeat(200_000);
            assert!(from_mrkdwn(&text, &names()).len() >= text.len());
        }
    }
}
