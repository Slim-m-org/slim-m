// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which stored files came with a copied server and are nobody's own.

use std::collections::HashMap;

use futures_util::TryStreamExt;
use uuid::Uuid;

use crate::store::Store;
use crate::store::discord_import::is_copied_message;

/// Rows changed in one go, so that nobody waits long to write.
const AT_ONCE: usize = 500;

impl Store {
    /// Whether a server was copied into this Space.
    pub(crate) async fn has_copied_server(&self) -> anyhow::Result<bool> {
        let has = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM discord_channels)");
        Ok(has.fetch_one(&self.pool).await?)
    }

    /// Finds the files that only copied messages carry. A file without somebody who uploaded it is
    /// not enough: it can be of an account that was deleted.
    pub(crate) async fn mark_copied_files(&self) -> anyhow::Result<()> {
        let key = self.discord_key().await?;
        let mut rows = sqlx::query_as::<_, (Vec<u8>, bool, Option<Uuid>)>(
            "SELECT a.sha256, a.is_copied, m.message_id FROM attachments a
               LEFT JOIN message_attachments m ON m.sha256 = a.sha256",
        )
        .fetch(&self.pool);
        // For each file whether it was marked, and whether every message so far is a copied one.
        let mut files: HashMap<Vec<u8>, (bool, bool)> = HashMap::new();
        while let Some((sha256, was, message)) = rows.try_next().await? {
            let is = message.is_some_and(|id| is_copied_message(id, &key));
            let file = files.entry(sha256).or_insert((was, true));
            file.1 &= is;
        }
        drop(rows);
        let changed = files.into_iter().filter(|(_, (was, is))| was != is);
        let changed: Vec<_> = changed.map(|(sha256, (_, is))| (sha256, is)).collect();
        for some in changed.chunks(AT_ONCE) {
            let mut tx = self.begin_write().await?;
            for (sha256, is_copied) in some {
                sqlx::query("UPDATE attachments SET is_copied = ? WHERE sha256 = ?")
                    .bind(is_copied)
                    .bind(sha256)
                    .execute(&mut *tx)
                    .await?;
            }
            tx.commit().await?;
        }
        Ok(())
    }
}
