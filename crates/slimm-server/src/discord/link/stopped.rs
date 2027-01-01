// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The owner of the Discord server ends the sync there.

use slimm_discord_reader::{End, ReadError};

use super::Links;
use crate::discord::import::IN_TIME;
use crate::state::AppState;
use crate::store::discord_link::LinkState;

impl Links {
    /// Whether a link with `guild` was agreed to and is over now; `None` when that could not be
    /// written down in time.
    pub(in crate::discord) async fn owner_stopped(
        &self,
        state: &AppState,
        guild: i64,
    ) -> Option<bool> {
        let ended = async {
            let link = state.store.latest_discord_link().await?;
            let why = ReadError::Ended(End::Stopped).to_string();
            let Some(link) = link.filter(|link| link.guild_id == Some(guild)) else {
                return Ok(false);
            };
            if link.state == LinkState::Ended {
                return anyhow::Ok(link.problem.as_deref() == Some(&why));
            }
            self.end(state, link.id, Some(&why)).await?;
            Ok(true)
        };
        match tokio::time::timeout(IN_TIME, ended).await {
            Ok(Ok(was_open)) => Some(was_open),
            Ok(Err(err)) => {
                tracing::error!(error = %err, "a stop of a Discord link could not be written down");
                None
            }
            Err(_) => None,
        }
    }
}
