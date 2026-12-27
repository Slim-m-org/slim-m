// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Numbers that earlier copies gave out. Two channels can want the same number for one moment,
//! and who has to give way must not depend on what else a later export holds.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use sqlx::{QueryBuilder, SqliteConnection, SqlitePool};

use crate::index::column;
use crate::numbers::{MOMENT, STEP};

/// A message or thread that a Space has from an earlier copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Held {
    pub number: Snowflake,
    /// The channel, also of what stands in one of its threads.
    pub channel: Snowflake,
    pub is_thread: bool,
}

/// Three values each.
const ROWS: usize = 300;

pub async fn keep(pool: &SqlitePool, held: &[Held]) -> sqlx::Result<()> {
    let mut tx = pool.begin().await?;
    for some in held.chunks(ROWS) {
        let mut query = QueryBuilder::new("INSERT INTO held (is_thread, number, head) ");
        query.push_values(some, |mut row, held| {
            row.push_bind(held.is_thread)
                .push_bind(column(held.number))
                .push_bind(column(held.channel));
        });
        query.push(" ON CONFLICT DO NOTHING");
        query.build().execute(&mut *tx).await?;
    }
    tx.commit().await
}

/// The number each of these goes by in the channel `head`: the one it has from an earlier copy,
/// or else the first from its own on that no other channel has from one.
pub async fn settle(
    conn: &mut SqliteConnection,
    (head, is_thread): (Snowflake, bool),
    wanted: &[i64],
) -> sqlx::Result<Vec<i64>> {
    let mut query = QueryBuilder::new("WITH wanted (number) AS (");
    query.push_values(wanted, |mut row, number| {
        row.push_bind(number);
    });
    // The lowest bit tells an answer from the same one in the channel.
    query
        .push(") SELECT w.number, h.number, h.head FROM wanted w CROSS JOIN held h ON h.is_thread = ")
        .push_bind(is_thread)
        .push(format!(
            " AND h.number BETWEEN (w.number & ~{MOMENT}) AND (w.number | {MOMENT}) AND (h.number & 1) = (w.number & 1)
              ORDER BY h.number"
        ));
    let rows: Vec<(i64, i64, i64)> = query.build_query_as().fetch_all(conn).await?;
    let mut there: HashMap<i64, Vec<(i64, i64)>> = HashMap::new();
    for (wanted, number, holder) in rows {
        there.entry(wanted).or_default().push((number, holder));
    }
    let settled = wanted.iter().map(|wanted| {
        let there = there.get(wanted).map_or(&[][..], Vec::as_slice);
        if let Some((own, _)) = there.iter().find(|(_, holder)| *holder == column(head)) {
            return *own;
        }
        let mut number = *wanted;
        while there.iter().any(|(held, _)| *held == number) {
            number += STEP as i64;
        }
        number
    });
    Ok(settled.collect())
}
