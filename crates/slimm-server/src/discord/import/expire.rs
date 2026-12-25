// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy nobody goes on with ends, because it holds the token of somebody's bot.

use std::time::Duration;

use super::problem::EXPIRED;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::now_ms;

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// How long a copy may wait for somebody to go on with it.
pub(crate) const RESTS_AT_MOST_MS: i64 = 14 * DAY_MS;
const LOOK_EVERY: Duration = Duration::from_secs(60 * 60);
const WHY: &str = "nothing happened for 14 days, so the copy ended and the bot's token was deleted; what was copied is still here, and a new copy goes on from it";

pub(super) fn spawn(state: AppState) {
    tokio::spawn(async move {
        loop {
            let pass = work::pass().await;
            if let Err(err) = expire(&state).await {
                tracing::error!(error = %err, "could not look for a Discord import nobody goes on with");
            }
            drop(pass);
            tokio::time::sleep(LOOK_EVERY).await;
        }
    });
}

/// Ends the copy if it waited for too long. What it copied stays.
pub async fn expire(state: &AppState) -> anyhow::Result<bool> {
    // Under the lock nobody starts it again meanwhile.
    let mut live = state.discord_imports.0.live.lock().await;
    let store = &state.store;
    let Some(import) = store.latest_discord_import().await? else {
        return Ok(false);
    };
    let live_one = live.as_ref().filter(|live| live.id == import.id);
    if import.state.is_over() || live_one.is_some_and(super::Live::is_working) {
        return Ok(false);
    }
    let since = now_ms() - RESTS_AT_MOST_MS;
    let is_over = store
        .expire_discord_import(import.id, since, (EXPIRED, WHY))
        .await?;
    if is_over && live_one.is_some() {
        *live = None;
    }
    Ok(is_over)
}
