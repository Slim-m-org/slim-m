// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What everybody here is called, for a name that must be nobody's.

use super::Store;
use crate::ids::UserId;

impl Store {
    /// Every name that people and bots here go by, other than `bot` itself: accounts, nicknames
    /// and whoever a move brought along. An ordinary webhook is nobody.
    pub async fn names_of_others(&self, bot: UserId) -> anyhow::Result<Vec<String>> {
        let names = sqlx::query_scalar!(
            r#"WITH others AS (
                   SELECT id, username, display_name FROM users u
                    WHERE deleted_at IS NULL AND id != ?1
                      AND (is_webhook = 0
                           OR EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = u.id)))
               SELECT username AS "name!: String" FROM others
               UNION SELECT display_name FROM others
               UNION SELECT n.nickname FROM member_nicknames n JOIN others o ON o.id = n.user_id"#,
            bot
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(names)
    }
}
