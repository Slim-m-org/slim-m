// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Numbers for the places and roles that were here before anything had a number.
//!
//! A client could always choose the id of a channel, a category, a role or a group
//! conversation, so two of them may spell one number. The one that was made first is most
//! likely the one bots are to know by it. Everything stored since got a number of its own on
//! the way in, so from the second start on this finds nothing to do.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::{Kind, Snowflake};
use uuid::Uuid;

use super::ids::assign;
use crate::store::Store;

const SHARED: [(Kind, &str); 2] = [
    (
        Kind::Channel,
        "SELECT id, created_at FROM channels
         UNION ALL SELECT id, created_at FROM channel_categories ORDER BY created_at, id",
    ),
    (
        Kind::Role,
        "SELECT id, created_at FROM roles ORDER BY created_at, id",
    ),
];

/// Those of `rows`, oldest first, that spell a number an older one has.
fn younger_twins(rows: Vec<(Uuid, i64)>, settled: &HashSet<Uuid>) -> Vec<(Uuid, i64)> {
    let mut first: HashMap<Snowflake, Uuid> = HashMap::new();
    let unsettled = rows.into_iter().filter(|(id, _)| !settled.contains(id));
    unsettled
        .filter(|(id, _)| {
            Snowflake::from_uuid(*id)
                .is_some_and(|number| *first.entry(number).or_insert(*id) != *id)
        })
        .collect()
}

impl Store {
    /// Gives each of these but the oldest a number of its own; how many that were. To be
    /// called before the first bot is let in.
    pub async fn settle_old_discord_numbers(&self) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let mut settled = 0;
        for (kind, sql) in SHARED {
            let own = "SELECT id FROM discord_id_overrides WHERE kind = ?";
            let own: Vec<Uuid> = sqlx::query_scalar(own)
                .bind(kind as i64)
                .fetch_all(&mut *tx)
                .await?;
            let rows = sqlx::query_as(sql).fetch_all(&mut *tx).await?;
            for (id, created_at) in younger_twins(rows, &own.into_iter().collect()) {
                assign(&mut tx, kind, id, created_at).await?;
                settled += 1;
            }
        }
        tx.commit().await?;
        if settled > 0 {
            self.forget_discord_numbers();
        }
        Ok(settled)
    }
}
