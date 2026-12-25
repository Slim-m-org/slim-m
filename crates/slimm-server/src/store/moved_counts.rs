// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a move asks of the store: its key, and how much the Space holds.

use super::Store;

impl Store {
    /// The key of the database files, for writing one more; `None` when they are not encrypted.
    pub(crate) fn database_key(&self) -> Option<&crate::data_key::DataKey> {
        self.encrypted_modules.then_some(&*self.data_key)
    }

    /// For what is sealed outside of the database under the same key.
    pub(crate) fn data_key(&self) -> &crate::data_key::DataKey {
        &self.data_key
    }

    /// Accounts of people that are not deleted, neither programs nor names that an import brought.
    pub async fn people_who_joined(&self) -> anyhow::Result<i64> {
        let sql = "SELECT count(*) FROM users WHERE is_bot = 0 AND is_webhook = 0 AND connector_principal = 0 AND deleted_at IS NULL
                   AND id NOT IN (SELECT user_id FROM imported_people)";
        Ok(sqlx::query_scalar(sql).fetch_one(&self.pool).await?)
    }

    pub async fn messages_kept(&self) -> anyhow::Result<i64> {
        let sql = "SELECT count(*) FROM messages WHERE deleted_at IS NULL";
        Ok(sqlx::query_scalar(sql).fetch_one(&self.pool).await?)
    }

    pub(crate) async fn files_on_messages(&self) -> anyhow::Result<i64> {
        let sql = "SELECT count(DISTINCT sha256) FROM message_attachments";
        Ok(sqlx::query_scalar(sql).fetch_one(&self.pool).await?)
    }
}
