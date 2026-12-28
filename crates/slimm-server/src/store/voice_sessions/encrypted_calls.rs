// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What each running call is, kept so that a restart changes no call, and whether the Space
//! allows encrypted ones (decision 0171). Written only while they are switched on.

use anyhow::Context;
use uuid::Uuid;

use super::super::{Store, now_ms};
use crate::ids::ChannelId;
use crate::voice::{NormalBecause, RunningCall};

impl Store {
    pub async fn running_calls(&self) -> anyhow::Result<Vec<RunningCall>> {
        let rows = sqlx::query!(
            r#"SELECT channel_id AS "channel_id!: ChannelId", call_id AS "call_id!: Uuid",
                      encrypted AS "encrypted!: bool", reason
               FROM running_calls"#
        )
        .fetch_all(&self.pool)
        .await
        .context("read the running calls")?;
        Ok(rows
            .into_iter()
            .map(|row| RunningCall {
                channel_id: row.channel_id,
                call_id: row.call_id,
                mode: (!row.encrypted).then(|| {
                    let said = row.reason.as_deref().and_then(NormalBecause::parse);
                    said.unwrap_or(NormalBecause::Channel)
                }),
            })
            .collect())
    }

    /// Writes `call` down in the place of the channel's last one.
    pub async fn record_running_call(&self, call: &RunningCall) -> anyhow::Result<()> {
        let encrypted = call.is_encrypted();
        let reason = call.mode.map(NormalBecause::as_str);
        sqlx::query!(
            "INSERT INTO running_calls (channel_id, call_id, encrypted, reason)
             VALUES (?, ?, ?, ?)
             ON CONFLICT (channel_id) DO UPDATE SET
                call_id = excluded.call_id,
                encrypted = excluded.encrypted,
                reason = excluded.reason",
            call.channel_id,
            call.call_id,
            encrypted,
            reason
        )
        .execute(&self.writer)
        .await
        .context("write down a running call")?;
        Ok(())
    }

    /// Forgets `call`, unless its channel has a newer one by now.
    pub async fn forget_running_call(&self, call: &RunningCall) -> anyhow::Result<()> {
        sqlx::query!(
            "DELETE FROM running_calls WHERE channel_id = ? AND call_id = ?",
            call.channel_id,
            call.call_id
        )
        .execute(&self.writer)
        .await
        .context("forget a running call")?;
        Ok(())
    }

    pub async fn forget_all_running_calls(&self) -> anyhow::Result<()> {
        sqlx::query!("DELETE FROM running_calls")
            .execute(&self.writer)
            .await
            .context("forget the running calls")?;
        Ok(())
    }

    pub async fn encrypted_calls_allowed(&self) -> anyhow::Result<bool> {
        let allowed = sqlx::query_scalar!(
            r#"SELECT encrypted_calls_allowed AS "v!: bool" FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read whether encrypted calls are allowed")?;
        Ok(allowed.unwrap_or(true))
    }

    pub async fn set_encrypted_calls_allowed(&self, allowed: bool) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "UPDATE space_settings SET encrypted_calls_allowed = ?, updated_at = ? WHERE id = 1",
            allowed,
            now
        )
        .execute(&self.writer)
        .await
        .context("set whether encrypted calls are allowed")?;
        Ok(())
    }
}
