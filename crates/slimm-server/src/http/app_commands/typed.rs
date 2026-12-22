// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A command written into the composer as text, for clients that know no other way yet.

use slimm_discord::command::{CommandOption, check, named, option, split};
use slimm_discord::interaction::OptionValue;
use uuid::Uuid;

use super::offers::{self, Offer};
use super::{refused, start, values};
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::{ChannelId, InteractionId, UserId};
use crate::store::CommandRun;

/// A command understood and checked, ready to be handed to its bot.
pub(in crate::http) struct TypedCommand {
    offer: Offer,
    run: CommandRun,
}

/// The command `content` spells, if it is one a bot registered. A command some bot registered
/// natively under the same name keeps getting its text, as before.
pub(in crate::http) async fn typed(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
    content: &str,
) -> Result<Option<TypedCommand>, ApiError> {
    let Some((name, rest)) = named(content) else {
        return Ok(None);
    };
    let Some(offer) = offers::named(state, person, channel_id, name).await? else {
        return Ok(None);
    };
    let rights = state
        .store
        .permissions_in_channel(person, channel_id)
        .await?;
    let native = state.store.visible_bot_commands(channel_id, rights).await?;
    if native
        .iter()
        .any(|one| one.prefix == "/" && one.command.name.eq_ignore_ascii_case(name))
    {
        return Ok(None);
    }
    let (path, words) = split(&offer.command, rest).map_err(refused)?;
    let mut options = Vec::with_capacity(words.len());
    for word in &words {
        let asking = (person, channel_id);
        options.push(values::from_text(state, asking, word.option, &word.text).await?);
    }
    let options = nested(&path, options);
    check(&offer.command, &options, false).map_err(refused)?;
    let run = offer.run(options);
    Ok(Some(TypedCommand { offer, run }))
}

/// Puts the values inside the subcommand they were given to.
fn nested(path: &[&CommandOption], options: Vec<OptionValue>) -> Vec<OptionValue> {
    path.iter().rev().fold(options, |inner, step| {
        debug_assert!(step.kind <= option::SUBCOMMAND_GROUP);
        vec![OptionValue {
            name: step.name.clone(),
            kind: step.kind,
            options: Some(inner),
            ..OptionValue::default()
        }]
    })
}

impl TypedCommand {
    pub(in crate::http) async fn start(
        self,
        state: &AppState,
        person: UserId,
        channel_id: ChannelId,
    ) -> Result<(), ApiError> {
        let place = (person, channel_id, InteractionId(Uuid::now_v7()));
        start(state, place, &self.offer, self.run).await.map(drop)
    }
}
