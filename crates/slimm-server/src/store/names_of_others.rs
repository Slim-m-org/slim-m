// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What everybody here is called, for a name that must be nobody's.
//!
//! Kept in memory, since reading and folding the names of a Space of thousands takes tens of
//! milliseconds and a bot may name every message. `name_changes` says when they are stale.

use std::collections::HashMap;
use std::sync::Arc;

use tokio::sync::Mutex;

use super::Store;
use crate::ids::UserId;
use crate::look_alike::look;

/// The names kept, with the count of changes they were read at.
#[derive(Default)]
pub(super) struct TakenNames(Mutex<Option<(i64, Arc<Looks>)>>);

/// Each name as [`look`] reads it, with its one owner, or none when several go by it.
pub struct Looks(HashMap<String, Option<UserId>>);

impl Looks {
    fn of(names: impl IntoIterator<Item = (UserId, String)>) -> Self {
        let names = names.into_iter();
        let mut looks = HashMap::with_capacity(names.size_hint().0);
        for (owner, name) in names {
            let known = looks.entry(look(&name)).or_insert(Some(owner));
            if *known != Some(owner) {
                *known = None;
            }
        }
        Self(looks)
    }

    /// Whether `name` passes for that of anybody but `bot`.
    pub fn is_somebody_elses(&self, name: &str, bot: UserId) -> bool {
        self.0
            .get(&look(name))
            .is_some_and(|owner| *owner != Some(bot))
    }
}

impl Store {
    /// Every name that people and bots here go by: accounts, nicknames and whoever a move brought
    /// along. An ordinary webhook is nobody.
    pub async fn taken_names(&self) -> anyhow::Result<Arc<Looks>> {
        // Held while reading, so that sends at the same moment read once between them.
        let mut kept = self.taken_names.0.lock().await;
        // Read before the names, so a change made in between is read again next time.
        let changes = sqlx::query_scalar!("SELECT count FROM name_changes WHERE id = 1")
            .fetch_one(&self.pool)
            .await?;
        if let Some((read_at, looks)) = kept.as_ref()
            && *read_at == changes
        {
            return Ok(looks.clone());
        }
        let names = sqlx::query!(
            r#"WITH others AS (
                   SELECT id, username, display_name FROM users u
                    WHERE deleted_at IS NULL
                      AND (is_webhook = 0
                           OR EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = u.id)))
               SELECT id AS "id!: UserId", username AS "name!: String" FROM others
               UNION ALL SELECT id, display_name FROM others
               UNION ALL SELECT o.id, n.nickname FROM member_nicknames n JOIN others o ON o.id = n.user_id"#
        )
        .fetch_all(&self.pool)
        .await?;
        // Off the async workers: a large community takes tens of milliseconds to fold.
        let looks = crate::blocking::blocking(move || {
            Arc::new(Looks::of(names.into_iter().map(|row| (row.id, row.name))))
        })
        .await?;
        *kept = Some((changes, looks.clone()));
        Ok(looks)
    }
}
