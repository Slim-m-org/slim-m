// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When a sign-in portal said who a member is, for the operator to look up.

use jiff::Timestamp;

use crate::hidden_chars::written_out;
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

impl PortalProof {
    /// For a terminal: when (UTC), the service, the member and the account linked now.
    pub fn line(&self) -> anyhow::Result<String> {
        let at = Timestamp::from_millisecond(self.proven_at)?.strftime("%Y-%m-%d %H:%M");
        let now = match (&self.linked, &self.external_id) {
            (Some(name), Some(id)) => format!("{}\t{}", written_out(name), written_out(id)),
            _ => "not linked".to_owned(),
        };
        let member = written_out(&self.username);
        Ok(format!("{at}\t{}\t{member}\t{now}", self.provider))
    }
}

impl Store {
    pub async fn note_portal_proof(&self, user_id: UserId, provider: &str) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "INSERT OR IGNORE INTO portal_proofs (user_id, provider, proven_at) VALUES (?, ?, ?)",
            user_id,
            provider,
            now
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Forgets the proofs that are too old; returns how many.
    pub(crate) async fn sweep_portal_proofs(&self) -> anyhow::Result<u64> {
        let too_old = now_ms() - KEPT_MS;
        let swept = sqlx::query!("DELETE FROM portal_proofs WHERE proven_at < ?", too_old)
            .execute(&self.writer)
            .await?;
        Ok(swept.rows_affected())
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_that_was_stored_before_cannot_make_up_a_line() {
        let proof = PortalProof {
            proven_at: 0,
            provider: "discord".to_owned(),
            username: "ada".to_owned(),
            linked: Some("x\r\n1970\t\u{1b}[2J\u{202E}".to_owned()),
            external_id: Some("7".to_owned()),
        };
        let expected = "1970-01-01 00:00\tdiscord\tada\t\
                        x\\u{d}\\u{a}1970\\u{9}\\u{1b}[2J\\u{202e}\t7";
        assert_eq!(proof.line().unwrap(), expected);
    }
}
