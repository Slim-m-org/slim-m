// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `/move stop`: the owner of the Discord server takes their agreement back. It is over in the
//! database before they hear so, whoever listens and whatever Discord does at that moment.

use std::time::Duration;

use slimm_discord_reader::End;

use super::Imports;
use super::problem::{OWNER_STOPPED, Problem};
use crate::state::AppState;
use crate::store::discord_import::ImportState;

/// Discord waits three seconds for an answer, and asking it who the owner is took some of them.
pub(in crate::discord) const IN_TIME: Duration = Duration::from_secs(2);
const LOOK_EVERY: Duration = Duration::from_millis(20);

impl Imports {
    /// Whether a copy of `guild` was open and is over now; `None` when that could not be written down in time.
    pub(in crate::discord) async fn owner_stopped(
        &self,
        state: &AppState,
        guild: i64,
        was_known: bool,
    ) -> Option<bool> {
        // As the server itself, whoever began the copy.
        let imports = Self(self.0.clone(), None);
        let ended = imports.end_agreement(state, guild, was_known);
        match tokio::time::timeout(IN_TIME, ended).await {
            Ok(Ok(was_open)) => Some(was_open),
            Ok(Err(err)) => {
                tracing::error!(error = %err, "a stop of a Discord import could not be written down");
                None
            }
            Err(_) => None,
        }
    }

    /// Ends the copy of `guild` and says whether one was open, or stopped like this before. An agreement that `was_known` at
    /// Discord may still be on its way into the database, and is waited for.
    async fn end_agreement(
        &self,
        state: &AppState,
        guild: i64,
        was_known: bool,
    ) -> anyhow::Result<bool> {
        let import = loop {
            match state.store.latest_discord_import().await? {
                Some(import) if import.state.is_over() => {
                    let is_stopped = import.problem_code.as_deref() == Some(OWNER_STOPPED);
                    return Ok(is_stopped && import.guild_id == Some(guild));
                }
                Some(import) if import.guild_id == Some(guild) => break import,
                Some(import) if was_known && import.state == ImportState::Waiting => {}
                _ => return Ok(false),
            }
            tokio::time::sleep(LOOK_EVERY).await;
        };
        let why = Some(Problem::from(End::Stopped));
        let end = self.finish(state, import.id, (ImportState::Failed, why));
        // Whoever ends it already may wait for its last write, and then so does this one.
        tokio::select! {
            ended = end => ended.map_err(|refusal| anyhow::anyhow!("{refusal:?}"))?,
            looked = self.is_over(state, import.id) => looked?,
        }
        Ok(true)
    }

    async fn is_over(&self, state: &AppState, id: uuid::Uuid) -> anyhow::Result<()> {
        loop {
            let import = state.store.discord_import(id).await?;
            if import.is_none_or(|import| import.state.is_over()) {
                return Ok(());
            }
            tokio::time::sleep(LOOK_EVERY).await;
        }
    }
}
