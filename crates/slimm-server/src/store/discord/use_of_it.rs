// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a Space has anything to do with Discord at all; most have not.

use crate::store::Store;

/// Each copy leaves its row, and taking one out again leaves the other.
const HAS_COPY: &str =
    "EXISTS (SELECT 1 FROM discord_imports) OR EXISTS (SELECT 1 FROM discord_removals)";

impl Store {
    /// Whether a Discord server was ever copied into this Space, or began to be.
    pub(crate) async fn has_had_discord_copy(&self) -> anyhow::Result<bool> {
        let sql = format!("SELECT {HAS_COPY}");
        let has = sqlx::query_scalar(sqlx::AssertSqlSafe(sql));
        Ok(has.fetch_one(&self.pool).await?)
    }

    /// Whether anybody can hold a token, a webhook's address or a link for the compatible API. A
    /// bot or a webhook that is gone counts, as links to its pictures may still be shown.
    pub(crate) async fn may_have_discord_callers(&self) -> anyhow::Result<bool> {
        let sql = format!(
            "SELECT EXISTS (SELECT 1 FROM users WHERE is_bot = 1 OR is_webhook = 1) OR {HAS_COPY}"
        );
        let may = sqlx::query_scalar(sqlx::AssertSqlSafe(sql));
        Ok(may.fetch_one(&self.pool).await?)
    }
}
