// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Rows whose secret needs the data key to open: whether any exist, sealing the two-factor secrets
//! stored in the clear before the key existed, and which of them a key cannot open, for the start
//! gate and the admin alerts.

use crate::data_key::DataKey;
use crate::data_key::source::Probe;
use crate::ids::UserId;

use super::Store;

/// The sealed rows of one kind, and the ones a key cannot open, named as an operator knows them.
#[derive(Debug, Default)]
pub(crate) struct SealedRows {
    pub(crate) sealed: usize,
    pub(crate) unopened: Vec<String>,
}

impl SealedRows {
    pub(crate) fn probe(&self) -> Probe {
        if self.sealed == 0 {
            Probe::NoRows
        } else if self.unopened.is_empty() {
            Probe::Opens
        } else {
            Probe::Fails
        }
    }
}

impl Store {
    /// Whether any two-factor secret is already sealed, so a missing data key would lock it.
    pub async fn has_sealed_totp_secrets(&self) -> anyhow::Result<bool> {
        let found = sqlx::query_scalar!(
            r#"SELECT EXISTS(SELECT 1 FROM user_totp_factors WHERE secret LIKE 'enc1:%') AS "found!: bool""#
        )
        .fetch_one(&self.pool)
        .await?;
        Ok(found)
    }

    /// Whether any value in the database needs the data key to open: a sealed two-factor secret,
    /// a sealed module secret, the sealed identity seed, a sealed blob or a sealed profile picture.
    pub async fn has_sealed_secrets(&self) -> anyhow::Result<bool> {
        Ok(self.has_sealed_totp_secrets().await?
            || self.has_sealed_module_secrets().await?
            || self.has_sealed_identity_seed().await?
            || self.has_sealed_blobs().await?
            || self.has_sealed_pictures().await?)
    }

    /// Seals every two-factor secret still stored in the clear, from before the data key
    /// existed, and warns about any the current key cannot open. Safe to run on every start.
    pub async fn seal_totp_secrets(&self) -> anyhow::Result<()> {
        let rows =
            sqlx::query!(r#"SELECT user_id AS "user_id!: UserId", secret FROM user_totp_factors"#)
                .fetch_all(&self.pool)
                .await?;
        let mut unreadable = 0usize;
        for row in rows {
            let context = row.user_id.to_string();
            if DataKey::is_sealed(&row.secret) {
                unreadable += usize::from(self.data_key.open(&context, &row.secret).is_err());
                continue;
            }
            let sealed = self.data_key.seal(&context, &row.secret)?;
            sqlx::query!(
                "UPDATE user_totp_factors SET secret = ? WHERE user_id = ? AND secret = ?",
                sealed,
                row.user_id,
                row.secret
            )
            .execute(&self.writer)
            .await?;
        }
        if unreadable > 0 {
            tracing::error!(
                unreadable,
                "two-factor secrets the data key cannot open; restore the key file that was \
                 backed up with this database, or clear those members' two-factor"
            );
        }
        Ok(())
    }

    /// The sealed two-factor secrets, naming each member whose secret `key` cannot open.
    pub(super) async fn totp_secrets_against(&self, key: &DataKey) -> anyhow::Result<SealedRows> {
        let rows = sqlx::query!(
            r#"SELECT f.user_id AS "user_id!: UserId", f.secret, u.username AS "username?"
               FROM user_totp_factors f LEFT JOIN users u ON u.id = f.user_id
               WHERE f.secret LIKE 'enc1:%'
               ORDER BY u.username"#
        )
        .fetch_all(&self.pool)
        .await?;
        let sealed = rows.len();
        let unopened = rows
            .into_iter()
            .filter(|row| key.open(&row.user_id.to_string(), &row.secret).is_err())
            .map(|row| row.username.unwrap_or_else(|| row.user_id.to_string()))
            .collect();
        Ok(SealedRows { sealed, unopened })
    }
}
