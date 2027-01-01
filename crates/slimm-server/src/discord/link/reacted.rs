// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions from Discord to here.

use std::time::Instant;

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::Event;

use super::Trouble;
use super::inbound::{local, note, open_channel};
use super::job::Job;
use crate::http;
use crate::store::discord_link::{Cursor, Reacted};

pub(super) async fn one(
    job: &Job,
    place: Snowflake,
    (event, came): (&Event, Option<Instant>),
    cursor: &Cursor,
) -> Result<(), Trouble> {
    let data = &event.data;
    let store = &job.state.store;
    let ids = (
        inbound::id(&data["message_id"]),
        inbound::id(&data["user_id"]),
    );
    let (Some(there), Some(user)) = ids else {
        return Ok(());
    };
    let is_on = event.name == "MESSAGE_REACTION_ADD";
    let Some(emoji) = job.hand.emoji(&data["emoji"]) else {
        return Ok(());
    };
    let message = local(job, there).await?;
    if user == job.bot {
        if !is_on {
            store.discord_mark_taken(message, &emoji).await?;
        }
        return Ok(());
    }
    if job.hand.is_blocked(user) {
        return Ok(());
    }
    let Some(channel) = open_channel(job, place).await? else {
        return Ok(());
    };
    // The message itself is still to come, and its reactions are counted then.
    if channel.behind_to.is_some() && there > channel.read_to {
        return Ok(note(job, place, Some(there)).await?);
    }
    // Counted by asking, or about to be: this one may be in that count.
    let is_counted = job.may_be_counted(there, came) || store.is_noted_from_discord(there).await?;
    let by = job.hand.member(user);
    if is_counted && by.is_none() {
        return Ok(note(job, place, Some(there)).await?);
    }
    // Who is not known here is only a number, now and whenever Discord is asked for the count.
    let is_barred = is_on && by.is_some() && job.is_silenced_here(user).await?;
    let reacted = Reacted {
        message,
        emoji: &emoji,
        by,
        is_on,
        is_barred,
        is_counted,
    };
    if store.react_from_discord(job.id, cursor, &reacted).await? {
        http::publish_reactions_now(&job.state, (channel.id, message)).await?;
    }
    if is_counted {
        note(job, place, Some(there)).await?;
    }
    Ok(())
}

pub(super) async fn clear(job: &Job, place: Snowflake, data: &Value) -> Result<(), Trouble> {
    let (Some(channel), Some(there)) =
        (job.channel(place).await?, inbound::id(&data["message_id"]))
    else {
        return Ok(());
    };
    let emoji = match data["emoji"].is_object() {
        true => match job.hand.emoji(&data["emoji"]) {
            Some(emoji) => Some(emoji),
            None => return Ok(()),
        },
        false => None,
    };
    let message = local(job, there).await?;
    let store = &job.state.store;
    store
        .clear_reactions_from_discord(message, emoji.as_deref())
        .await?;
    http::publish_reactions_now(&job.state, (channel.id, message)).await?;
    Ok(())
}
