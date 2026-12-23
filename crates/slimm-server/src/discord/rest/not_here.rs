// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Following a channel, which on Discord is for announcement channels only. There are none here,
//! so a bot is told what it is told there of any other channel.

use axum::Router;
use axum::http::StatusCode;
use axum::routing::post;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/channels/{channel}/followers", post(follow))
}

/// A channel the bot does not see is answered as one that is not there.
async fn follow(caller: Caller, At(channel): At<Snowflake>) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    Spot::at(&caller, channel).await?;
    Err(error::WRONG_CHANNEL_TYPE.into())
}
