// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The session behind a socket that is taken up again without a ticket.

use super::Store;
use super::sessions::SessionContext;
use crate::ids::{DeviceId, SessionId, UserId};

impl Store {
    /// The session `session_id` as a ticket would give it, or `None` once it is over. Writes nothing.
    pub async fn live_session(
        &self,
        session_id: SessionId,
    ) -> anyhow::Result<Option<SessionContext>> {
        let found: Option<(UserId, DeviceId)> = sqlx::query_as(
            "SELECT user_id, device_id FROM sessions WHERE id = ? AND revoked_at IS NULL",
        )
        .bind(session_id)
        .fetch_optional(&self.pool)
        .await?;
        let Some((user_id, device_id)) = found else {
            return Ok(None);
        };
        Ok(Some(SessionContext {
            user_id,
            session_id,
            device_id,
            connector: self.connector_grant_for(user_id).await?,
            held: false,
        }))
    }

    /// Seals what only this server may read back, bound to `context`.
    pub(crate) fn seal_for_door(&self, context: &str, plaintext: &str) -> anyhow::Result<String> {
        self.data_key.seal_prefixed(SEALED, context, plaintext)
    }

    pub(crate) fn open_from_door(&self, context: &str, sealed: &str) -> anyhow::Result<String> {
        self.data_key.open_prefixed(SEALED, context, sealed)
    }
}

const SEALED: &str = "park1:";
