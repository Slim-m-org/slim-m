// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The threads of the server and of one channel.

use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::{Channel as WireChannel, PRIVATE_THREAD};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::caller::{Ask, At, Caller};
use super::spot::Spot;
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::discord::view::is_archived;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::Channel;

const PAGE: usize = 50;
const PAGE_MAX: usize = 100;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}/threads/active", get(active))
        .route("/channels/{channel}/threads/archived/public", get(public))
        .route("/channels/{channel}/threads/archived/private", get(private))
        .route(
            "/channels/{channel}/users/@me/threads/archived/private",
            get(own),
        )
}

/// The threads with the bot's own place in each it is in.
async fn answer(
    caller: &Caller,
    threads: Vec<(Channel, WireChannel)>,
    has_more: bool,
) -> Answer<Json<Value>> {
    let mut members = Vec::new();
    for (thread, _) in &threads {
        members.extend(caller.view.own_place(thread).await?);
    }
    let threads: Vec<WireChannel> = threads.into_iter().map(|(_, shown)| shown).collect();
    Ok(Json(json!({
        "threads": threads, "members": members, "has_more": has_more,
    })))
}

async fn active(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    let mut threads = caller.view.threads().await?;
    threads.retain(|(_, shown)| !is_archived(shown));
    // The newest first, as there.
    threads.reverse();
    answer(&caller, threads, false).await
}

/// `before` is the moment a thread was put away; libraries also send the number of one.
#[derive(Deserialize)]
struct Page {
    before: Option<String>,
    limit: Option<usize>,
}

#[derive(Clone, Copy, PartialEq)]
enum Which {
    Public,
    Private,
    /// The private ones the bot is in.
    Own,
}

async fn put_away(
    caller: &Caller,
    channel: Snowflake,
    page: Page,
    which: Which,
) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let spot = Spot::at(caller, channel).await?;
    let Spot::Channel(parent) = spot else {
        return Err(error::WRONG_CHANNEL_TYPE.into());
    };
    if which == Which::Private {
        let (store, bot) = (caller.view.store(), caller.view.bot());
        let manages = store.has_permission(bot, parent.id, Permissions::MANAGE_CHANNELS);
        if !manages.await? {
            return Err(error::MISSING_PERMISSIONS.into());
        }
    }
    let limit = page.limit.unwrap_or(PAGE);
    if !(1..=PAGE_MAX).contains(&limit) {
        let said = "int value should be between 2 and 100.";
        return Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into());
    }
    let mut threads = caller.view.threads().await?;
    threads.retain(|(_, shown)| {
        let is_private = shown.kind == PRIVATE_THREAD;
        shown.parent_id == Some(channel)
            && is_archived(shown)
            && is_private == (which != Which::Public)
    });
    if which == Which::Own {
        let mut own = Vec::new();
        for one in threads {
            if caller.view.own_place(&one.0).await?.is_some() {
                own.push(one);
            }
        }
        threads = own;
    }
    let since = |shown: &WireChannel| {
        let metadata = shown.thread_metadata.as_ref();
        metadata.and_then(|metadata| metadata.archive_timestamp.clone())
    };
    if let Some(before) = &page.before {
        let number = Snowflake::parse(before);
        let before = moment(before)?;
        threads.retain(|(_, shown)| match number {
            Some(number) => shown.id < number,
            None => since(shown).and_then(|at| moment(&at).ok()) < Some(before),
        });
    }
    threads.arrange_by_key(|(_, shown)| std::cmp::Reverse(since(shown)));
    let has_more = threads.len() > limit;
    threads.truncate(limit);
    answer(caller, threads, has_more).await
}

/// The millisecond a written moment stands for.
fn moment(text: &str) -> Answer<i64> {
    if Snowflake::parse(text).is_some() {
        return Ok(0);
    }
    slimm_discord::time::parse(text).ok_or_else(|| {
        let said = format!("Could not parse {text}. Should be ISO8601.");
        FieldErrors::one("before", "DATE_TIME_TYPE_PARSE", said).into()
    })
}

async fn public(
    caller: Caller,
    At(channel): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Value>> {
    put_away(&caller, channel, page, Which::Public).await
}

async fn private(
    caller: Caller,
    At(channel): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Value>> {
    put_away(&caller, channel, page, Which::Private).await
}

async fn own(
    caller: Caller,
    At(channel): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Value>> {
    put_away(&caller, channel, page, Which::Own).await
}
