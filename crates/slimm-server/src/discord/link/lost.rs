// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What became of a message whose answer got lost: Discord is asked before it is sent again.

use std::time::Duration;

use sha2::{Digest, Sha256};
use slimm_discord::ids::{EPOCH_MS, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};

use super::Trouble;
use super::job::Job;
use crate::store::discord_link::Pair;
use crate::store::now_ms;

/// A request whose answer got lost may still be on its way for a moment.
const SETTLE_AFTER: Duration = Duration::from_secs(5);
const BEFORE_IT_MS: i64 = 2 * 60 * 1000;
const AFTER_IT_MS: i64 = 5 * 60 * 1000;
const PAGE: usize = 100;

fn id_at(ms: i64) -> u64 {
    (ms as u64).saturating_sub(EPOCH_MS) << 22
}

/// Whether a message there is the one that `pair` sent: webhooks have no nonce, and somebody
/// who manages webhooks can write through ours, so the name and the words have to fit.
pub(super) fn is_it(pair: &Pair, value: &serde_json::Value) -> bool {
    let text = |field: &serde_json::Value| field.as_str().unwrap_or("").to_owned();
    let mark = mark_of(
        &text(&value["author"]["username"]),
        &text(&value["content"]),
    );
    inbound::id(&value["webhook_id"]) == Some(pair.webhook) && pair.mark == Some(mark)
}

/// Discord cuts the space around a text.
pub(super) fn mark_of(name: &str, words: &str) -> Vec<u8> {
    let mut hash = Sha256::new();
    hash.update(name.trim());
    hash.update([0]);
    hash.update(words.trim());
    hash.finalize().to_vec()
}

/// Finds out whether a message arrived whose answer got lost. `None` means that Discord was
/// asked and does not have it, so it may be sent again; an error means that nobody knows.
pub(super) async fn settle(job: &Job, pair: &Pair) -> Result<Option<Snowflake>, Trouble> {
    let store = &job.state.store;
    let id = (pair.message, pair.part);
    // The request of a process that died a moment ago may only arrive now.
    let since = Duration::from_millis((now_ms() - pair.at).max(0) as u64);
    tokio::time::sleep(SETTLE_AFTER.saturating_sub(since)).await;
    let found = match job.world(|world| world.is_forum(pair.place)) {
        true => find_post(job, pair).await?,
        false => find(job, pair).await?,
    };
    match found {
        Some((place, there)) => {
            store.sent_to_discord(id, (place, there)).await?;
            Ok(Some(there))
        }
        None => {
            if let Some(there) = strayed(job, pair).await? {
                return Ok(Some(there));
            }
            // Its event may have come while the pages were read.
            let now = store.discord_pairs(pair.message).await?;
            let now = now.iter().find(|one| one.part == pair.part);
            if let Some(there) = now.and_then(|one| one.snowflake) {
                return Ok(Some(there));
            }
            store.forget_discord_pair(id).await?;
            Ok(None)
        }
    }
}

type Found = Option<(Snowflake, Snowflake)>;

/// Somebody may have moved the webhook just before, and then it is in another channel, where it
/// must not stay.
async fn strayed(job: &Job, pair: &Pair) -> Result<Option<Snowflake>, Trouble> {
    let Some(hook) = job.hooks.find(pair.webhook) else {
        return Ok(None);
    };
    let place = match job.writer.place_of(&hook).await {
        Ok(place) if place != hook.channel => Snowflake(place),
        Ok(_) | Err(ReadError::Webhook | ReadError::NotFound) => return Ok(None),
        Err(err) => return Err(err.into()),
    };
    let elsewhere = Pair {
        place,
        ..pair.clone()
    };
    let Some((place, there)) = find(job, &elsewhere).await? else {
        return Ok(None);
    };
    let id = (pair.message, pair.part);
    let store = &job.state.store;
    store.strayed_on_discord(id, (place, there)).await?;
    Ok(Some(there))
}

async fn find(job: &Job, pair: &Pair) -> Result<Found, Trouble> {
    let mut after = id_at(pair.at - BEFORE_IT_MS);
    let end = id_at(pair.at + AFTER_IT_MS);
    loop {
        let page = job
            .source
            .page(pair.place.0, Cursor::After(after), u64::MAX);
        let page = page.await?;
        for value in page.iter().filter(|value| is_it(pair, value)) {
            let Some(there) = inbound::id(&value["id"]) else {
                continue;
            };
            if job.state.store.discord_pair_of(there).await?.is_none() {
                return Ok(Some((pair.place, there)));
            }
        }
        let newest = page
            .iter()
            .filter_map(|value| inbound::id(&value["id"]))
            .max();
        match newest {
            Some(newest) if page.len() == PAGE && newest.0 < end => after = newest.0,
            _ => return Ok(None),
        }
    }
}

/// A post in a forum is a thread whose first message has the thread's number.
async fn find_post(job: &Job, pair: &Pair) -> Result<Found, Trouble> {
    let from = id_at(pair.at - BEFORE_IT_MS);
    for thread in job.source.active_threads().await? {
        let id = inbound::id(&thread["id"]).filter(|id| id.0 > from);
        let Some(id) = id.filter(|_| inbound::id(&thread["parent_id"]) == Some(pair.place)) else {
            continue;
        };
        match job.source.message(id.0, id.0).await {
            Ok(first) if is_it(pair, &first) => return Ok(Some((id, id))),
            Ok(_) | Err(ReadError::NotFound) => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(None)
}
