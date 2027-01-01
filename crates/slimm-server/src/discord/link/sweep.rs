// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The slow second look behind the live link: deletes and edits of a gap that lie further back.

use std::time::Duration;

use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};

use super::catch_up::PAGE;
use super::job::Job;
use super::{Trouble, compare};
use crate::store::discord_link::LinkedChannel;

/// Between two pages, and while something live waits.
const PAUSE: Duration = Duration::from_millis(250);
const REST: Duration = Duration::from_secs(5);

/// Reads every channel once more, from its newest message down, whenever nothing else is to do.
pub(super) async fn run(job: &Job) -> Result<(), Trouble> {
    let store = &job.state.store;
    loop {
        job.until_live().await;
        if job.is_ending() {
            return Ok(());
        }
        let all = store.discord_link_channels().await?;
        let open = all
            .into_iter()
            .find(|channel| !channel.is_swept && channel.snowflake.is_some());
        let Some(channel) = open else {
            tokio::time::sleep(REST).await;
            continue;
        };
        if job.is_busy() || store.discord_backlog().await?.messages > 0 {
            tokio::time::sleep(PAUSE).await;
            continue;
        }
        look(job, &channel).await?;
        tokio::time::sleep(PAUSE).await;
    }
}

async fn look(job: &Job, channel: &LinkedChannel) -> Result<(), Trouble> {
    let store = &job.state.store;
    let place = channel.snowflake.unwrap_or_default();
    // Its posts are threads, and those are looked at by themselves.
    if job.world(|world| world.is_forum(place)) {
        store.discord_link_swept(channel.id, None, true).await?;
        return Ok(());
    }
    let from = match channel.swept_to {
        Some(before) => Cursor::Before(before.0),
        None => Cursor::Newest,
    };
    let page = match job.source.page(place.0, from, 0).await {
        Ok(page) => page,
        Err(ReadError::Forbidden | ReadError::NotFound) => {
            store.discord_link_swept(channel.id, None, true).await?;
            return Ok(());
        }
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(err) => {
            tracing::warn!(error = %err, "the second look waits for Discord");
            tokio::time::sleep(REST).await;
            return Ok(());
        }
    };
    let oldest = page
        .iter()
        .filter_map(|value| inbound::id(&value["id"]))
        .min();
    let answer = compare::Page {
        values: &page,
        before: channel.swept_to,
        with_marks: false,
    };
    compare::stretch(job, channel, &answer).await?;
    let is_done = page.len() < PAGE;
    store
        .discord_link_swept(channel.id, oldest.or(channel.swept_to), is_done)
        .await?;
    Ok(())
}
