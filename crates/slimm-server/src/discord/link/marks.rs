// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions and pins from here to Discord. The bot reacts once for everybody here together.

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::ReadError;

use super::Trouble;
use super::job::Job;
use super::outbound::Done;
use super::rights;
use super::world::ADD_REACTIONS;
use crate::ids::{ChannelId, MessageId};
use crate::store::discord_link::{Line, LinkedChannel, Pair, Side, Waiting};

/// Discord allows twenty different ones under a message.
const TOO_MANY_EMOJI: u64 = 30_010;

pub(super) async fn one(job: &Job, channel: ChannelId, waiting: &Waiting) -> Result<Done, Trouble> {
    let store = &job.state.store;
    let id = waiting.message;
    let Some(linked) = store.discord_link_channel(channel).await? else {
        return Ok(Done::Told);
    };
    if job.is_ending()
        || !linked.mode.carries_all()
        || store.message(id).await?.is_none()
        || !rights::is_open_now(job, &linked, Side::Here).await?
    {
        return Ok(Done::Told);
    }
    // Asked first, so words that land in between are found right after.
    let is_coming = store.is_waiting_for_discord(id, Line::Words).await? == Some(false);
    let there = match job.number_of(id).zip(linked.snowflake) {
        Some((there, place)) => Some((place, there)),
        None => {
            let pairs = store.discord_pairs(id).await?;
            let sent = pairs.into_iter().find(Pair::is_there);
            sent.and_then(|pair| Some((pair.place, pair.snowflake?)))
        }
    };
    let Some(there) = there else {
        // Its words go first, and without them there is nothing to put a mark on.
        return Ok(match is_coming {
            true => Done::Wait,
            false => Done::Told,
        });
    };
    match waiting.line {
        Line::Pin => pin(job, id, there).await?,
        _ => react(job, &linked, id, there).await?,
    }
    Ok(Done::Told)
}

async fn pin(
    job: &Job,
    id: MessageId,
    (place, there): (Snowflake, Snowflake),
) -> Result<(), Trouble> {
    let is_pinned = job.state.store.is_pinned(id).await?;
    match job.writer.pin(place.0, there.0, is_pinned).await {
        Ok(()) | Err(ReadError::NotFound) => Ok(()),
        Err(err) => Err(err.into()),
    }
}

/// Whether anybody who means this reaction could have made it there themselves.
async fn has_a_reactor(
    job: &Job,
    channel: &LinkedChannel,
    (id, emoji): (MessageId, &str),
) -> Result<bool, Trouble> {
    let store = &job.state.store;
    for user in store.reactors_for_discord(id, emoji).await? {
        if let Some(writer) = job.writer_of(user).await?
            && job
                .may_act_there(channel, (user, &writer), ADD_REACTIONS)
                .await?
        {
            return Ok(true);
        }
    }
    Ok(false)
}

async fn react(
    job: &Job,
    channel: &LinkedChannel,
    id: MessageId,
    (place, there): (Snowflake, Snowflake),
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let marks = store.discord_marks_due(id).await?;
    let wanted = marks.take.iter().map(|emoji| (emoji, false));
    for (emoji, is_on) in wanted.chain(marks.put.iter().map(|emoji| (emoji, true))) {
        let Some(name) = name_there(job, emoji) else {
            store.forget_discord_mark(id, emoji).await?;
            continue;
        };
        if is_on && !has_a_reactor(job, channel, (id, emoji)).await? {
            continue;
        }
        let before = if is_on { "coming" } else { "leaving" };
        store.set_discord_mark(id, emoji, before).await?;
        match job.writer.react((place.0, there.0), &name, is_on).await {
            Ok(()) if is_on => store.set_discord_mark(id, emoji, "on").await?,
            Ok(()) | Err(ReadError::NotFound) => store.forget_discord_mark(id, emoji).await?,
            // One emoji Discord does not take is no reason to try all of them for ever.
            Err(ReadError::Refused { code, .. }) => {
                tracing::debug!(
                    code,
                    is_full = code == TOO_MANY_EMOJI,
                    "a reaction was refused"
                );
                store.set_discord_mark(id, emoji, "taken").await?;
            }
            Err(err) => return Err(err.into()),
        }
    }
    Ok(())
}

/// The character itself, or `name:id` of the server's own. Others Discord cannot show.
fn name_there(job: &Job, emoji: &str) -> Option<String> {
    let Ok(id) = uuid::Uuid::parse_str(emoji) else {
        return Some(emoji.to_owned());
    };
    let known = job.hand.emoji_there();
    let (there, name) = known.get(&id)?;
    Some(format!("{name}:{there}"))
}
