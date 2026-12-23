// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding copied people by name.

use crate::ids::UserId;
use crate::store::Store;

impl Store {
    /// Whoever is called like `text` and has no account here, names that begin with it first.
    /// Nobody while the names are hidden: a match would tell one.
    pub(crate) async fn find_imported_people(
        &self,
        text: &str,
        people_only: bool,
        limit: usize,
    ) -> anyhow::Result<Vec<UserId>> {
        if !self.imported_names_shown().await? {
            return Ok(Vec::new());
        }
        let known: Vec<(UserId, String, String)> = sqlx::query_as(
            "SELECT u.id, u.display_name, u.username FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE u.deleted_at IS NULL AND u.is_webhook = 1 AND p.is_webhook = 0
                AND (NOT ? OR p.is_bot = 0)
                AND NOT EXISTS (SELECT 1 FROM imported_people_claims c WHERE c.imported_id = p.user_id)",
        )
        .bind(people_only)
        .fetch_all(&self.pool)
        .await?;
        // SQLite knows upper and lower case of a to z alone.
        let text = text.to_lowercase();
        let mut found: Vec<_> = known
            .into_iter()
            .filter_map(|(id, name, username)| {
                let (name, username) = (name.to_lowercase(), username.to_lowercase());
                let begins = name.starts_with(&text) || username.starts_with(&text);
                let has = begins || name.contains(&text) || username.contains(&text);
                has.then_some((!begins, name, id))
            })
            .collect();
        found.sort_by(|a, b| (a.0, &a.1, a.2.0).cmp(&(b.0, &b.1, b.2.0)));
        Ok(found.into_iter().take(limit).map(|(.., id)| id).collect())
    }
}
