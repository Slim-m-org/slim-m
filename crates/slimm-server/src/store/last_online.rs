// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When each account was last connected, the groundwork for seeing who has gone quiet.
//!
//! Stamped when a device's last socket closes, and backed by the newest device sign-in, refresh
//! or socket open, so an account whose stamp predates the column or a restart still has a time.

use anyhow::Context;

use super::Store;
use crate::ids::UserId;

impl Store {
    /// Records that `user_id` was connected until `at_ms`; never moves the stamp backwards.
    pub async fn stamp_last_online(&self, user_id: UserId, at_ms: i64) -> anyhow::Result<()> {
        sqlx::query!(
            "UPDATE users SET last_online_at = MAX(COALESCE(last_online_at, 0), ?) \
             WHERE id = ? AND deleted_at IS NULL",
            at_ms,
            user_id
        )
        .execute(&mut *self.loose_writer().await?)
        .await
        .context("stamp last online")?;
        Ok(())
    }

    /// Each live, non-bot account's latest known connection time in Unix milliseconds, `None` for
    /// one that has never connected. Whoever waits to be let in is left out.
    pub async fn last_online_all(&self) -> anyhow::Result<Vec<(UserId, Option<i64>)>> {
        let rows = sqlx::query!(
            r#"SELECT u.id AS "id: UserId",
                      MAX(COALESCE(u.last_online_at, 0),
                          COALESCE((SELECT MAX(d.last_seen_at) FROM devices d WHERE d.user_id = u.id), 0))
                          AS "seen!: i64"
               FROM users u WHERE u.deleted_at IS NULL AND u.is_bot = 0
                 AND NOT EXISTS (SELECT 1 FROM pending_members pm
                                 WHERE pm.user_id = u.id AND pm.held = 1)"#
        )
        .fetch_all(&self.pool)
        .await
        .context("read last online")?;
        Ok(rows
            .into_iter()
            .map(|r| (r.id, (r.seen > 0).then_some(r.seen)))
            .collect())
    }
}
