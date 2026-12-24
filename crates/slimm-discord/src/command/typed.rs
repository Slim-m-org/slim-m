// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A command typed as plain text, split into its options.
//!
//! Two forms are read: Discord's own `/ban user:@bob reason:too loud`, and
//! values in order, `/ban @bob too loud`. Quotes keep words together.

use super::{Command, CommandOption, Refused, option};

/// One value still as text. The caller turns it into an id or a literal.
#[derive(Debug, Clone, PartialEq)]
pub struct Typed<'a> {
    pub option: &'a CommandOption,
    pub text: String,
}

/// The command name `text` opens with, and what follows it.
pub fn named(text: &str) -> Option<(&str, &str)> {
    let body = text.trim().strip_prefix('/')?;
    let end = body.find(char::is_whitespace).unwrap_or(body.len());
    (end > 0).then(|| (&body[..end], body[end..].trim()))
}

/// The subcommand path and the values in `rest`, the text after the command name.
pub fn split<'a>(
    command: &'a Command,
    rest: &str,
) -> Result<(Vec<&'a CommandOption>, Vec<Typed<'a>>), Refused> {
    let mut path = Vec::new();
    let (mut level, mut rest) = (command.options.as_slice(), rest.trim());
    while level.iter().any(|o| o.kind <= option::SUBCOMMAND_GROUP) {
        let end = rest.find(char::is_whitespace).unwrap_or(rest.len());
        let Some(sub) = level.iter().find(|o| o.name == rest[..end].to_lowercase()) else {
            let names: Vec<_> = level.iter().map(|o| o.name.as_str()).collect();
            return Err(Refused(format!("Pick one of: {}.", names.join(", "))));
        };
        path.push(sub);
        level = &sub.options;
        rest = rest[end..].trim();
    }
    let values = if key_at(level, rest).is_some() {
        keyed(level, rest)
    } else {
        in_order(level, rest)?
    };
    Ok((path, values))
}

/// The option whose `name:` stands at the start of `text`.
fn key_at<'a>(level: &'a [CommandOption], text: &str) -> Option<&'a CommandOption> {
    level.iter().find(|o| {
        text.strip_prefix(o.name.as_str())
            .is_some_and(|t| t.starts_with(':'))
    })
}

fn keyed<'a>(level: &'a [CommandOption], text: &str) -> Vec<Typed<'a>> {
    let mut values: Vec<Typed<'a>> = Vec::new();
    let mut rest = text;
    while let Some(spec) = key_at(level, rest) {
        let value = &rest[spec.name.len() + 1..];
        let end = value
            .char_indices()
            .find(|(at, c)| c.is_whitespace() && key_at(level, value[*at..].trim_start()).is_some())
            .map_or(value.len(), |(at, _)| at);
        values.push(Typed {
            option: spec,
            text: unquoted(value[..end].trim()).to_owned(),
        });
        rest = value[end..].trim_start();
    }
    values
}

fn in_order<'a>(level: &'a [CommandOption], text: &str) -> Result<Vec<Typed<'a>>, Refused> {
    let mut values = Vec::new();
    let mut rest = text;
    for (index, spec) in level.iter().enumerate() {
        if rest.is_empty() {
            break;
        }
        let takes_rest = index + 1 == level.len() && spec.kind == option::STRING;
        let (word, after) = if takes_rest {
            (unquoted(rest), "")
        } else {
            word(rest)
        };
        values.push(Typed {
            option: spec,
            text: word.to_owned(),
        });
        rest = after;
    }
    if !rest.is_empty() {
        return Err(Refused(format!("Nothing here takes \"{rest}\".")));
    }
    Ok(values)
}

fn unquoted(text: &str) -> &str {
    let inside = text.strip_prefix('"').and_then(|t| t.strip_suffix('"'));
    inside.filter(|t| !t.contains('"')).unwrap_or(text)
}

/// The next word: a quoted run, a bracketed role mention, or up to the next space.
fn word(text: &str) -> (&str, &str) {
    let quoted = text
        .strip_prefix('"')
        .and_then(|t| t.find('"').map(|end| (&t[..end], &t[end + 1..])));
    let role = text
        .starts_with("@[")
        .then(|| text.find(']').map(|end| text.split_at(end + 1)))
        .flatten();
    let plain = || text.split_at(text.find(char::is_whitespace).unwrap_or(text.len()));
    let (word, rest) = quoted.or(role).unwrap_or_else(plain);
    (word, rest.trim_start())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn ban() -> Command {
        serde_json::from_value(json!({"name": "ban", "options": [
            {"type": 6, "name": "user"}, {"type": 4, "name": "days"}, {"type": 3, "name": "reason"},
        ]}))
        .unwrap()
    }

    fn texts(command: &Command, rest: &str) -> Vec<(String, String)> {
        let (_, values) = split(command, rest).unwrap();
        values
            .into_iter()
            .map(|v| (v.option.name.clone(), v.text))
            .collect()
    }

    fn pairs(list: &[(&str, &str)]) -> Vec<(String, String)> {
        list.iter()
            .map(|(a, b)| ((*a).to_owned(), (*b).to_owned()))
            .collect()
    }

    #[test]
    fn the_name_and_the_rest() {
        assert_eq!(named("/ban @bob"), Some(("ban", "@bob")));
        assert_eq!(named(" /ban"), Some(("ban", "")));
        assert_eq!(named("ban"), None);
        assert_eq!(named("/ ban"), None);
    }

    #[test]
    fn values_in_order_and_the_last_takes_the_rest() {
        let full = pairs(&[
            ("user", "@bob"),
            ("days", "3"),
            ("reason", "too loud, again"),
        ]);
        assert_eq!(texts(&ban(), "@bob 3 too loud, again"), full);
        assert_eq!(texts(&ban(), "@bob"), pairs(&[("user", "@bob")]));
        assert_eq!(
            texts(&ban(), "\"@big bob\" 3"),
            pairs(&[("user", "@big bob"), ("days", "3")])
        );
        assert_eq!(
            texts(&ban(), "@[Core Team] 3"),
            pairs(&[("user", "@[Core Team]"), ("days", "3")])
        );
    }

    #[test]
    fn values_by_name_in_any_order() {
        let mixed = pairs(&[("reason", "too loud: really"), ("user", "@bob")]);
        assert_eq!(texts(&ban(), "reason:too loud: really user: @bob"), mixed);
    }

    #[test]
    fn subcommands_come_first() {
        let role: Command = serde_json::from_value(json!({"options": [
            {"type": 2, "name": "edit", "options": [{"type": 1, "name": "add", "options": [{"type": 6, "name": "who"}]}]},
        ]}))
        .unwrap();
        let (path, values) = split(&role, "edit add @bob").unwrap();
        assert_eq!(
            path.iter().map(|o| o.name.as_str()).collect::<Vec<_>>(),
            ["edit", "add"]
        );
        assert_eq!(values[0].text, "@bob");
        assert!(split(&role, "remove @bob").is_err());
    }

    #[test]
    fn too_many_values_are_refused() {
        let one: Command =
            serde_json::from_value(json!({"options": [{"type": 4, "name": "n"}]})).unwrap();
        assert!(split(&one, "1 2").is_err());
    }
}
