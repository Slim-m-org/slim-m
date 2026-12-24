// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! On whose word a copy changes. An owner's is judged again in the turn that writes the change,
//! for the Space may have another owner by then: Discord can take long to answer.

use std::sync::Arc;

use super::{Imports, Refusal};
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::Turn;

impl Imports {
    /// The same copy, changed only while `user` owns the Space. Without it, whatever is asked
    /// for counts as this server's own decision.
    pub fn asked_by_owner(&self, user: UserId) -> Self {
        Self(Arc::clone(&self.0), Some(user))
    }

    /// The turn to write what was asked for. Take it only once Discord has answered.
    pub(super) async fn turn_to_write(&self, state: &AppState) -> Result<Turn, Refusal> {
        match self.1 {
            Some(user) => crate::http::turn_of_owner(state, user)
                .await?
                .ok_or(Refusal::NotOwner),
            None => Ok(state.store.turn().await?),
        }
    }
}
