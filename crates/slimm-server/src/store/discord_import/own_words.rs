// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a Space holds anything that a copy cannot bring back. Whoever hosts it asks before it
//! takes one away, so a doubt counts as a yes.

use slimm_discord::ids::Kind;
use uuid::Uuid;

use super::removal::is_copied;
use crate::store::Store;

/// Ids looked at in one go. The newest come first, because a copy is made before anybody writes.
const PAGE: i64 = 1000;

/// Everybody a message is from who is neither copied nor the server itself.
const AUTHORS: &str = "SELECT u.id FROM users u
     WHERE u.id IS NOT (SELECT welcome_author_id FROM space_settings WHERE id = 1)
       AND NOT EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = u.id)
       AND NOT EXISTS (SELECT 1 FROM imported_people_claims c WHERE c.imported_id = u.id)
       AND EXISTS (SELECT 1 FROM messages m WHERE m.author_id = u.id)";
const BY_ONE: &str = "SELECT fts_rowid, id FROM messages
     WHERE author_id = ?1 AND fts_rowid < ?2 ORDER BY fts_rowid DESC LIMIT ?3";
/// Reads the whole table, so it is asked only where an account was deleted.
const BY_NOBODY: &str = "SELECT fts_rowid, id FROM messages
     WHERE author_id IS ?1 AND fts_rowid < ?2 ORDER BY fts_rowid DESC LIMIT ?3";

impl Store {
    /// The accounts ever made besides the owner's: waiting, removed and deleted ones as well, but
    /// no bots and nobody who was only copied.
    pub(crate) async fn others_ever(&self) -> anyhow::Result<i64> {
        let owner = self.space_owner().await?;
        let others = sqlx::query_scalar(
            "SELECT COUNT(*) FROM users WHERE is_bot = 0 AND is_webhook = 0 AND id IS NOT ?",
        );
        Ok(others.bind(owner).fetch_one(&self.pool).await?)
    }

    /// Whether anybody but the copy and the server itself ever wrote a message.
    pub(crate) async fn is_written_in(&self) -> anyhow::Result<bool> {
        let key = self.discord_key().await?;
        let authors: Vec<Uuid> = sqlx::query_scalar(AUTHORS).fetch_all(&self.pool).await?;
        for author in authors {
            if self.has_own_words(&key, BY_ONE, Some(author)).await? {
                return Ok(true);
            }
        }
        let somebody_left = "SELECT EXISTS (SELECT 1 FROM users u WHERE u.deleted_at IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = u.id))";
        let somebody_left: bool = sqlx::query_scalar(somebody_left)
            .fetch_one(&self.pool)
            .await?;
        Ok(somebody_left && self.has_own_words(&key, BY_NOBODY, None).await?)
    }

    /// The copied words of somebody who claimed them carry their name, so the ids decide.
    async fn has_own_words(
        &self,
        key: &[u8; 32],
        sql: &'static str,
        author: Option<Uuid>,
    ) -> anyhow::Result<bool> {
        let mut below = i64::MAX;
        loop {
            let page: Vec<(i64, Uuid)> = sqlx::query_as(sql)
                .bind(author)
                .bind(below)
                .bind(PAGE)
                .fetch_all(&self.pool)
                .await?;
            let Some((last, _)) = page.last() else {
                return Ok(false);
            };
            below = *last;
            if page
                .iter()
                .any(|(_, id)| !is_copied(*id, Kind::Message, key))
            {
                return Ok(true);
            }
        }
    }
}
