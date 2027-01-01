// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Makes a stretch of a channel here the same as what Discord returned for it.
//!
//! Only the stretch between the first and the last message of an answer is compared. What is
//! known here just outside of it is asked for by itself. An error, an empty answer or a right
//! that was taken away is never read as deletes.

use std::collections::{HashMap, HashSet};
use std::time::Instant;

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};
use tokio::sync::MutexGuard;

use super::job::{Job, Told};
use super::{Trouble, arrive, inbound as events};
use crate::arrange::Arrange as _;
use crate::http;
use crate::ids::{ChannelId, MessageId};
use crate::store::discord_import::written_at;
use crate::store::discord_link::{LinkedChannel, Side};

/// An answer of Discord: the newest messages of a channel, or the newest before one.
pub(super) struct Page<'a> {
    pub values: &'a [Value],
    pub before: Option<Snowflake>,
    /// Also takes over reactions, votes and pins, which costs more.
    pub with_marks: bool,
}

pub(super) async fn stretch(
    job: &Job,
    channel: &LinkedChannel,
    page: &Page<'_>,
) -> Result<(), Trouble> {
    let Page {
        values,
        before,
        with_marks,
    } = *page;
    let store = &job.state.store;
    let place = channel.snowflake.unwrap_or_default();
    let ids: HashSet<Snowflake> = values
        .iter()
        .filter_map(|m| inbound::id(&m["id"]))
        .collect();
    let (Some(first), Some(last)) = (ids.iter().min().copied(), ids.iter().max().copied()) else {
        return Ok(());
    };
    // A short answer reaches down to the first message there is.
    let from = match values.len() < super::catch_up::PAGE {
        true => Snowflake(0),
        false => first,
    };
    let to = before.map_or(Snowflake(i64::MAX as u64), |before| Snowflake(before.0 - 1));
    let times = (written_at(from) - 1, written_at(to) + 1);
    let mut here: HashMap<Snowflake, Option<i64>> = HashMap::new();
    for (message, edited_at) in store.copied_between(channel.id, times).await? {
        here.extend(job.number_of(message).map(|number| (number, edited_at)));
    }
    let ours = store.discord_pairs_between(place, (from, to)).await?;
    let known = here.keys().chain(ours.iter().map(|(there, _)| there));
    let gone: Vec<_> = known
        .filter(|id| (from..=to).contains(id) && !ids.contains(id))
        .copied()
        .collect();
    for id in gone {
        if (first..=last).contains(&id) {
            events::delete(job, (place, id), false).await?;
        } else {
            store.note_from_discord(place, id, false).await?;
            job.noted.notify_one();
        }
    }
    if !super::rights::is_open_now(job, channel, Side::Discord).await? {
        return Ok(());
    }
    // The page may have been on its way for a while.
    let now = store.discord_link_channel(channel.id).await?;
    let channel = now.as_ref().unwrap_or(channel);
    // What came at once and waits is brought in its order by the one who reads on.
    let is_waiting = |id: Snowflake| channel.behind_to.is_some() && id > channel.read_to;
    let is_old = |id: Snowflake| written_at(id) < channel.open_since;
    let withheld = store
        .withheld_discord_stretches(channel.id, (from, to))
        .await?;
    let is_withheld = |id: Snowflake| {
        let mut all = withheld.iter();
        all.any(|(first, last)| (*first..=*last).contains(&id))
    };
    let ours: HashSet<_> = ours.into_iter().map(|(there, _)| there).collect();
    let mut missing = Vec::new();
    let mut from_before = Vec::new();
    for value in values {
        let Some(id) = inbound::id(&value["id"]) else {
            continue;
        };
        let edited = inbound::text(&value["edited_timestamp"]);
        let edited = edited.as_deref().and_then(slimm_discord::time::parse);
        match here.get(&id) {
            Some(known) if edited > *known => events::update(job, channel, value).await?,
            None if ours.contains(&id) || is_withheld(id) || is_waiting(id) => {}
            None if is_old(id) => from_before.push(id),
            None => missing.push(value.clone()),
            _ => {}
        }
        if with_marks && (here.contains_key(&id) || ours.contains(&id)) {
            marks(job, channel.id, (id, value)).await?;
        }
    }
    // Said before the way in was opened. A later link does not know when that was.
    if let (Some(first), Some(last)) = (from_before.iter().min(), from_before.iter().max()) {
        let store = &job.state.store;
        store
            .withhold_discord_range(channel.id, (*first, *last))
            .await?;
    }
    // The walk brings what it has not reached yet, and puts it where it belongs.
    if !missing.is_empty() && store.is_discord_channel_walked(place).await? {
        missing.arrange_by_key(|value| inbound::id(&value["id"]));
        events::create(job, channel, &missing).await?;
    }
    Ok(())
}

/// Reactions, votes and the pin of one message, as Discord counts them.
pub(super) async fn marks(
    job: &Job,
    channel: ChannelId,
    (there, value): (Snowflake, &Value),
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let message = events::local(job, there).await?;
    let mut counts = Vec::new();
    for reaction in inbound::list(&value["reactions"]) {
        // The bot's own stands for people here, who are counted by themselves.
        let own = i64::from(reaction["me"] == true);
        let count = reaction["count"].as_i64().unwrap_or(0) - own;
        if let Some(emoji) = job.hand.emoji(&reaction["emoji"]).filter(|_| count > 0) {
            counts.push((emoji, count));
        }
    }
    job.has_counted(there);
    if store.set_discord_counts(message, &counts).await? {
        http::publish_reactions_now(&job.state, (channel, message)).await?;
    }
    if let Some(votes) = votes_of(value)
        && store.set_discord_votes(message, &votes).await?
    {
        arrive::announce_votes(job, channel, message).await?;
    }
    if let Some(is_pinned) = value["pinned"].as_bool() {
        events::pin(job, (channel, message), is_pinned).await?;
    }
    Ok(())
}

/// The votes for each answer, in the order of the answers.
fn votes_of(value: &Value) -> Option<Vec<i64>> {
    let poll = value["poll"].as_object()?;
    let counts = inbound::list(&poll.get("results")?["answer_counts"]);
    let count_of = |answer: &Value| {
        let of = counts
            .iter()
            .find(|count| count["id"] == answer["answer_id"]);
        of.and_then(|count| count["count"].as_i64()).unwrap_or(0)
    };
    Some(
        inbound::list(poll.get("answers")?)
            .iter()
            .map(count_of)
            .collect(),
    )
}

/// Brings one message that should be here and is not, because its event did not fit.
pub(super) async fn bring(
    job: &Job,
    channel: &LinkedChannel,
    there: Snowflake,
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let place = channel.snowflake.unwrap_or_default();
    let (answer, _applying) = asked(job, (place, there)).await;
    let value = match answer {
        Ok(value) => value,
        Err(ReadError::NotFound | ReadError::Forbidden) => return Ok(()),
        Err(err) => return Err(err.into()),
    };
    let Some(channel) = events::open_channel(job, place).await? else {
        return Ok(());
    };
    // Whoever is kept out is noted as well, when somebody votes or reacts under their message.
    if written_at(there) < channel.open_since
        || store.is_discord_message_withheld(channel.id, there).await?
        || store
            .message(events::local(job, there).await?)
            .await?
            .is_some()
    {
        return Ok(());
    }
    events::create(job, &channel, std::slice::from_ref(&value)).await?;
    marks(job, channel.id, (there, &value)).await
}

/// Discord's answer about one message, asked again until nothing newer was heard of it
/// meanwhile, and the turn in which it is applied.
async fn asked(
    job: &Job,
    (place, there): (Snowflake, Snowflake),
) -> (Result<Value, ReadError>, MutexGuard<'_, Told>) {
    loop {
        let asked = Instant::now();
        let answer = job.source.message(place.0, there.0).await;
        let applying = job.applying.lock().await;
        if !applying.is_told_since(there, asked) {
            return (answer, applying);
        }
    }
}

/// Reads one message again, until nothing newer was heard of it meanwhile. When Discord does not
/// have it, its neighbours have to be there to prove that it is gone and not only out of sight.
pub(super) async fn again(
    job: &Job,
    channel: &LinkedChannel,
    there: Snowflake,
) -> Result<(), Trouble> {
    let place = channel.snowflake.unwrap_or_default();
    let (answer, applying) = asked(job, (place, there)).await;
    match answer {
        Ok(value) => {
            events::update(job, channel, &value).await?;
            let id: MessageId = events::local(job, there).await?;
            if job.state.store.message(id).await?.is_some() {
                marks(job, channel.id, (there, &value)).await?;
            }
            Ok(())
        }
        Err(ReadError::NotFound) => {
            // It asks Discord again, and nothing that is said meanwhile makes a delete old.
            drop(applying);
            match is_gone(job, place, there).await? {
                true => events::delete(job, (place, there), false).await,
                false => Ok(()),
            }
        }
        Err(ReadError::Forbidden) => Ok(()),
        Err(err) => Err(err.into()),
    }
}

async fn is_gone(job: &Job, place: Snowflake, there: Snowflake) -> Result<bool, Trouble> {
    let sides = [
        Cursor::Before(there.0 + 1),
        Cursor::After(there.0.saturating_sub(1)),
    ];
    for side in sides {
        match job.source.page(place.0, side, u64::MAX).await {
            Ok(page) if !page.is_empty() => {
                let is_there = page.iter().any(|m| inbound::id(&m["id"]) == Some(there));
                return Ok(!is_there);
            }
            Ok(_) | Err(ReadError::NotFound | ReadError::Forbidden) => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(false)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn votes_come_in_the_order_of_the_answers() {
        let poll = json!({ "poll": {
            "answers": [{ "answer_id": 1 }, { "answer_id": 2 }, { "answer_id": 3 }],
            "results": { "answer_counts": [{ "id": 3, "count": 4 }, { "id": 1, "count": 2 }] },
        }});
        assert_eq!(votes_of(&poll), Some(vec![2, 0, 4]));
        assert_eq!(votes_of(&json!({ "poll": null })), None);
        assert_eq!(votes_of(&json!({ "poll": { "answers": [] } })), None);
    }
}
