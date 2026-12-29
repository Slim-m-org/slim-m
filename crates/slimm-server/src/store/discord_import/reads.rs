// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was copied and belongs into every message read: the counts nobody here is behind.

use sqlx::{QueryBuilder, Row};

use crate::ids::MessageId;
use crate::store::Store;
use crate::store::reaction_keys::{emoji_by_id, emoji_is_here, shown_key};

/// The counts a message brought from Discord, in the order it showed them.
pub(crate) type ImportedReactions = Vec<(String, i64)>;

impl Store {
    pub(crate) async fn imported_reactions(
        &self,
        ids: &[MessageId],
    ) -> anyhow::Result<Vec<(MessageId, ImportedReactions)>> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut query = QueryBuilder::new(concat!(
            "SELECT r.message_id, ",
            shown_key!(),
            " AS emoji, r.count FROM imported_reactions r",
            emoji_by_id!(),
            "WHERE",
            emoji_is_here!(),
            "AND r.message_id IN ("
        ));
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(") ORDER BY r.message_id, r.position, 2");
        let mut grouped: Vec<(MessageId, ImportedReactions)> = Vec::new();
        for row in query.build().fetch_all(&self.pool).await? {
            let id: MessageId = row.try_get("message_id")?;
            let entry = (row.try_get("emoji")?, row.try_get("count")?);
            match grouped.last_mut() {
                Some((last, list)) if *last == id => list.push(entry),
                _ => grouped.push((id, vec![entry])),
            }
        }
        Ok(grouped)
    }
}

/// Puts what was copied first, as it is older, and adds up an emoji both sides used.
pub(crate) fn with_imported<T>(
    live: Vec<T>,
    imported: &[(String, i64)],
    emoji: impl Fn(&T) -> &str,
    (add, make): (impl Fn(&mut T, i64), impl Fn(String, i64) -> T),
) -> Vec<T> {
    let mut live: Vec<Option<T>> = live.into_iter().map(Some).collect();
    let mut all: Vec<T> = imported
        .iter()
        .map(|(name, count)| {
            let same = live
                .iter_mut()
                .find(|row| row.as_ref().is_some_and(|row| emoji(row) == name));
            match same.and_then(Option::take) {
                Some(mut row) => {
                    add(&mut row, *count);
                    row
                }
                None => make(name.clone(), *count),
            }
        })
        .collect();
    all.extend(live.into_iter().flatten());
    all
}
