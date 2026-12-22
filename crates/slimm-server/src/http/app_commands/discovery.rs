// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The same commands in the older discovery list, which the composer completes from.

use slimm_discord::command::{CHAT, Command, CommandOption, option};

use super::offers::offered;
use crate::http::AppState;
use crate::ids::{ChannelId, UserId};
use crate::store::{BotCommand, BotCommandOption, VisibleBotCommand};

/// What that list may hold per command.
const OPTIONS_MAX: usize = 5;

pub(in crate::http) async fn composer_hints(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
) -> anyhow::Result<Vec<VisibleBotCommand>> {
    let mut hints: Vec<VisibleBotCommand> = Vec::new();
    for offer in offered(state, person, channel_id).await? {
        if offer.command.kind != CHAT {
            continue;
        }
        let username = match state.store.user_profile(offer.bot_id).await? {
            Some(profile) => profile.username,
            None => continue,
        };
        let mut command = hint(offer.command);
        // The second bot with a name is written with its own, see `offers::named`.
        if hints.iter().any(|known| known.command.name == command.name) {
            command.name = format!("{}@{username}", command.name);
        }
        hints.push(VisibleBotCommand {
            bot_user_id: offer.bot_id,
            bot_username: username,
            bot_display_name: offer.bot_name,
            prefix: "/".to_owned(),
            command,
        });
    }
    Ok(hints)
}

fn hint(command: Command) -> BotCommand {
    let options = match command.is_group() {
        true => vec![subcommands(&command.options)],
        false => command
            .options
            .iter()
            .take(OPTIONS_MAX)
            .map(argument)
            .collect(),
    };
    BotCommand {
        name: command.name,
        description: command.description,
        usage: None,
        permission: None,
        options,
    }
}

fn argument(spec: &CommandOption) -> BotCommandOption {
    let choices: Vec<String> = match spec.kind {
        option::BOOLEAN => vec!["true".to_owned(), "false".to_owned()],
        _ => spec
            .choices
            .iter()
            .map(|choice| choice.name.clone())
            .collect(),
    };
    // The list completes single words only.
    let words = choices
        .iter()
        .all(|choice| !choice.contains(char::is_whitespace));
    BotCommandOption {
        name: spec.name.clone(),
        required: spec.required,
        choices: if words { choices } else { Vec::new() },
    }
}

fn subcommands(options: &[CommandOption]) -> BotCommandOption {
    BotCommandOption {
        name: "subcommand".to_owned(),
        required: true,
        choices: options.iter().map(|sub| sub.name.clone()).collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_group_is_offered_by_its_subcommands() {
        let command = json!({"name": "role", "options": [
            {"type": 1, "name": "add"}, {"type": 1, "name": "remove"}]});
        let hint = hint(serde_json::from_value(command).unwrap());
        assert_eq!(hint.options[0].choices, ["add", "remove"]);
    }

    #[test]
    fn choices_of_several_words_are_left_to_be_typed() {
        let command = json!({"name": "ban", "options": [{"type": 4, "name": "for", "choices": [
            {"name": "One day", "value": 1}]}]});
        let hint = hint(serde_json::from_value(command).unwrap());
        assert!(hint.options[0].choices.is_empty());
    }
}
