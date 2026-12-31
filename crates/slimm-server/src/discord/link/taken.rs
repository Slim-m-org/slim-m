// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Takes messages back on Discord. Our own are marked first, so that hearing of it from there
//! deletes nothing here, and a crash in between does not leave them.

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{ReadError, Webhook};

use super::job::Job;
use super::outbound::Done;
use super::{Trouble, brake, lost};
use crate::store::Message;
use crate::store::discord_link::{LinkedChannel, Pair, PairState, Side, Waiting};

const NOT_ALLOWED: &str = "the bot needs Manage Messages to delete there what was deleted here";

/// Deletes cross whatever the rights and the direction of a channel say.
pub(super) async fn deleted(
    job: &Job,
    (channel, waiting): (&LinkedChannel, &Waiting),
    (message, from_there): (&Message, Option<Snowflake>),
) -> Result<Done, Trouble> {
    let store = &job.state.store;
    let mut pairs = store.discord_pairs(message.id).await?;
    pairs.retain(|pair| pair.state != PairState::Skipped);
    if from_there.is_none() && pairs.is_empty() {
        return Ok(Done::Told);
    }
    let is_free = waiting.is_free || store.is_leaving(message.author_id).await?;
    if !is_free && !brake::admit(job, Side::Here, message.id).await? {
        return Ok(Done::Park);
    }
    let result = match (from_there, channel.snowflake) {
        (Some(there), Some(place)) => match job.writer.delete(place.0, there.0).await {
            Ok(()) | Err(ReadError::NotFound) => Ok(()),
            Err(err) => Err(err.into()),
        },
        _ => all(job, &pairs).await,
    };
    match result {
        Ok(()) => Ok(Done::Told),
        Err(Trouble::There(ReadError::Forbidden)) => Ok(Done::Aside(NOT_ALLOWED)),
        Err(trouble) => Err(trouble),
    }
}

async fn all(job: &Job, pairs: &[Pair]) -> Result<(), Trouble> {
    for pair in pairs {
        part(job, pair).await?;
    }
    Ok(())
}

/// Takes one part back and forgets it.
pub(super) async fn part(job: &Job, pair: &Pair) -> Result<(), Trouble> {
    let store = &job.state.store;
    let there = match pair.snowflake {
        Some(there) => there,
        None => match lost::settle(job, pair).await? {
            Some(there) => there,
            None => return Ok(()),
        },
    };
    store.leaves_discord((pair.message, pair.part)).await?;
    // Where it is may only be known since a moment ago.
    let Some(pair) = store.discord_pair_of(there).await? else {
        return Ok(());
    };
    take_back(job, &pair, there).await?;
    store.is_gone_from_discord(&pair).await?;
    Ok(())
}

/// The thread a webhook has to name to reach a place. A channel is never named, also not one
/// the webhook does not belong to.
pub(super) fn thread_for(job: &Job, hook: &Webhook, place: Snowflake) -> Option<u64> {
    let is_channel = job.world(|world| {
        let channel = world.channels.get(&place);
        channel.is_some_and(|channel| !channel.is_thread())
    });
    (hook.channel != place.0 && !is_channel).then_some(place.0)
}

/// Its webhook can take it back when the bot may not.
async fn take_back(job: &Job, pair: &Pair, there: Snowflake) -> Result<(), Trouble> {
    if let Some(hook) = job.hooks.find(pair.webhook) {
        let thread = thread_for(job, &hook, pair.place);
        match job.writer.take_back((&hook, there.0), thread).await {
            Ok(()) => return Ok(()),
            Err(err @ (ReadError::Ended(_) | ReadError::Token | ReadError::Unavailable(_))) => {
                return Err(err.into());
            }
            Err(ReadError::Webhook) => job.hooks.gone(&job.state.store, &hook).await?,
            Err(_) => match job.source.message(pair.place.0, there.0).await {
                Err(ReadError::NotFound) => return Ok(()),
                Err(err @ (ReadError::Ended(_) | ReadError::Token | ReadError::Unavailable(_))) => {
                    return Err(err.into());
                }
                Ok(_) | Err(_) => {}
            },
        }
    }
    match job.writer.delete(pair.place.0, there.0).await {
        Ok(()) | Err(ReadError::NotFound) => Ok(()),
        Err(err) => Err(err.into()),
    }
}
