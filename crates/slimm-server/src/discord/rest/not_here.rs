// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Following and publishing, which on Discord are for announcement channels only. There are none
//! here, so a bot is told what it is told there of any other channel.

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
    Router::new()
        .route("/channels/{channel}/followers", post(follow))
        .route(
            "/channels/{channel}/messages/{message}/crosspost",
            post(crosspost),
        )
}

async fn follow(caller: Caller, At(channel): At<Snowflake>) -> Answer<StatusCode> {
    refuse(&caller, channel).await
}

async fn crosspost(
    caller: Caller,
    At((channel, _message)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    refuse(&caller, channel).await
}

/// A channel the bot does not see is answered as one that is not there.
async fn refuse(caller: &Caller, channel: Snowflake) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    Spot::at(caller, channel).await?;
    Err(error::WRONG_CHANNEL_TYPE.into())
}
