// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy nobody goes on with ends, because it holds the token of somebody's bot.

use std::time::Duration;

use super::problem::EXPIRED;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::discord_import::Origin;
use crate::store::now_ms;

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// How long a copy may wait for somebody to go on with it.
pub(crate) const RESTS_AT_MOST_MS: i64 = 14 * DAY_MS;
/// A file with everything somebody's workspace said lies here for less long.
pub(crate) const A_FILE_RESTS_MS: i64 = 7 * DAY_MS;
const LOOK_EVERY: Duration = Duration::from_secs(60 * 60);
const WHY: &str = "nothing happened for 14 days, so the copy ended and the bot's token was deleted; what was copied is still here, and a new copy continues from it";
const WHY_FILE: &str = "nothing happened for 7 days, so the copy ended and the export was deleted; what was copied is still here, and a new copy continues from it";

pub(super) fn spawn(state: AppState) {
    crate::blocking::detached(async move {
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
    let (rests, why) = match import.origin {
        Origin::Discord => (RESTS_AT_MOST_MS, WHY),
        Origin::Slack => (A_FILE_RESTS_MS, WHY_FILE),
    };
    let since = now_ms() - rests;
    let is_over = store
        .expire_discord_import(import.id, since, (EXPIRED, why))
        .await?;
    if is_over && live_one.is_some() {
        *live = None;
    }
    drop(live);
    if is_over {
        super::slack::tidy(state).await;
        super::tell::owner(state, import.id);
    }
    Ok(is_over)
}
