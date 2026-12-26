// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When a sign-in portal said who a member is, for the operator to look up.

use crate::ids::UserId;
use crate::store::{Store, now_ms};

/// Long enough to look back after a leak, and then it goes.
const KEPT_MS: i64 = 365 * 24 * 60 * 60 * 1000;

/// One proof, and the account that member has linked there now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PortalProof {
    pub proven_at: i64,
    pub provider: String,
    pub username: String,
    /// The name of the account there; `None` when the link was never finished, or was removed.
    pub linked: Option<String>,
    pub external_id: Option<String>,
}

impl Store {
    pub async fn note_portal_proof(&self, user_id: UserId, provider: &str) -> anyhow::Result<()> {
        let now = now_ms();
        let too_old = now - KEPT_MS;
        let mut tx = self.begin_write().await?;
        sqlx::query!("DELETE FROM portal_proofs WHERE proven_at < ?", too_old)
            .execute(&mut *tx)
            .await?;
        sqlx::query!(
            "INSERT OR IGNORE INTO portal_proofs (user_id, provider, proven_at) VALUES (?, ?, ?)",
            user_id,
            provider,
            now
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Every proof since then, the oldest first.
    pub async fn portal_proofs_since(&self, since: i64) -> anyhow::Result<Vec<PortalProof>> {
        let rows = sqlx::query_as!(
            PortalProof,
            r#"SELECT p.proven_at, p.provider, u.username,
                      l.username AS "linked?", l.external_id AS "external_id?"
               FROM portal_proofs p
               JOIN users u ON u.id = p.user_id
               LEFT JOIN linked_accounts l ON l.user_id = p.user_id AND l.provider = p.provider
               WHERE p.proven_at >= ? ORDER BY p.proven_at, u.username"#,
            since
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }
}
