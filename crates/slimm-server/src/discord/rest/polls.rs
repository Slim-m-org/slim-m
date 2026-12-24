// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a poll early, and who voted, which this server tells nobody.

use axum::http::{Method, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;
use slimm_discord::message::Message;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::dto;
use crate::ids::{ChannelId, MessageId};
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/polls/{message}/expire", post(end))
        .route(
            "/channels/{channel}/polls/{message}/answers/{answer}",
            get(voters),
        )
}

/// A poll's message, which the bot has to see.
async fn find(caller: &Caller, channel: Snowflake, id: Snowflake) -> Answer<dto::Message> {
    let channel: ChannelId = caller.channel(channel).await?.id;
    let MessageId(id) = caller.message(id).await?;
    let found = caller.view.read_message(channel.0, id).await?;
    found.or_unknown(error::UNKNOWN_MESSAGE)
}

async fn end(
    caller: Caller,
    At((channel, id)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Message>> {
    let before = find(&caller, channel, id).await?;
    if before.poll.is_none() {
        return Err(error::NOT_A_POLL.into());
    }
    // Discord ends nobody else's poll, whatever the bot may manage here.
    if before.author_id != Some(caller.view.bot().0) {
        return Err(error::EDIT_OTHERS_MESSAGE.into());
    }
    let path = format!("/messages/{}/polls/end", before.id);
    let done = caller.native.done(Method::POST, &path, None::<&()>).await;
    done.or_unknown(error::UNKNOWN_MESSAGE)?;
    let after = caller
        .view
        .read_message(before.channel_id, before.id)
        .await?;
    let after = after.or_unknown(error::UNKNOWN_MESSAGE)?;
    Ok(Json(caller.view.message(after).await?))
}

/// The counts are everybody's, but who gave a vote is known to that person only.
async fn voters(
    caller: Caller,
    At((channel, id, _answer)): At<(Snowflake, Snowflake, u32)>,
) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    match find(&caller, channel, id).await?.poll {
        Some(_) => Err(error::VOTES_ARE_SECRET.into()),
        None => Err(error::NOT_A_POLL.into()),
    }
}
