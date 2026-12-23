// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Announcement channels and stages, which this server has none of. Bots ask for these often enough
//! that they get the answer Discord gives for a channel of another kind, not an unknown address.

use axum::http::StatusCode;
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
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
        .route("/stage-instances", post(start_stage))
        .route(
            "/stage-instances/{channel}",
            get(no_stage).patch(no_stage).delete(no_stage),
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

#[derive(Deserialize)]
struct Stage {
    channel_id: Snowflake,
}

async fn start_stage(caller: Caller, Json(stage): Json<Stage>) -> Answer<StatusCode> {
    refuse(&caller, stage.channel_id).await
}

/// A channel the bot does not see is answered as one that is not there.
async fn refuse(caller: &Caller, channel: Snowflake) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    Spot::at(caller, channel).await?;
    Err(error::WRONG_CHANNEL_TYPE.into())
}

async fn no_stage(caller: Caller, At(channel): At<Snowflake>) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    Spot::at(&caller, channel).await?;
    Err(error::UNKNOWN_STAGE.into())
}
