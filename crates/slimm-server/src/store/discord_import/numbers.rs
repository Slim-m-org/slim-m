// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The number bots know a copied row by. Its id spells the one it had on Discord, so only what
//! the id cannot say is written down, in the transaction that stores the row.
//!
//! A number somebody was told never changes. One that a row made here has already stays with
//! that row, and the copied one gets a number of its own.

use std::collections::HashSet;

use slimm_discord::ids::{EPOCH_MS, Kind, Snowflake};
use sqlx::{QueryBuilder, Row, SqliteConnection};
use uuid::Uuid;

use super::to_column;
use crate::ids::UserId;
use crate::store::{Store, now_ms};

/// How many random numbers are tried; the second is already rare.
const TRIES: usize = 16;
/// Four values each, far under what SQLite takes in one statement.
const AT_ONCE: usize = 500;

/// Where rows of a kind live whose id somebody other than the server may have chosen.
fn tables(kind: Kind) -> &'static [&'static str] {
    match kind {
        Kind::Message => &["messages"],
        Kind::Channel => &["channels", "channel_categories"],
        Kind::Role => &["roles"],
        Kind::User => &["users"],
        _ => &[],
    }
}

/// Which of these rows cannot go by the number beside them, because another row does.
async fn taken(
    conn: &mut SqliteConnection,
    kind: Kind,
    rows: &[(Uuid, Snowflake)],
) -> anyhow::Result<HashSet<Uuid>> {
    let mut found = HashSet::new();
    for some in rows.chunks(AT_ONCE) {
        let mut query = QueryBuilder::new("WITH wanted (id, number, low, high) AS (");
        query.push_values(some, |mut row, (id, number)| {
            let (low, high) = number.uuid_range();
            row.push_bind(*id)
                .push_bind(to_column(*number))
                .push_bind(low)
                .push_bind(high);
        });
        // CROSS JOIN keeps the order: a few numbers looked up, never a table read through.
        query.push(
            ") SELECT w.id, w.number, o.id AS other, 1 AS is_written FROM wanted w
                 CROSS JOIN discord_id_overrides o ON o.snowflake = w.number AND o.id != w.id AND o.kind = ",
        );
        query.push_bind(kind as i64);
        for table in tables(kind) {
            query.push(format!(
                " UNION ALL SELECT w.id, w.number, t.id, 0 FROM wanted w
                    CROSS JOIN {table} t ON t.id BETWEEN w.low AND w.high AND t.id != w.id
                    WHERE NOT EXISTS (SELECT 1 FROM discord_id_overrides o WHERE o.id = t.id AND o.kind = "
            ));
            query.push_bind(kind as i64).push(")");
        }
        for row in query.build().fetch_all(&mut *conn).await? {
            let number = super::from_column(row.try_get("number")?);
            let is_written: i64 = row.try_get("is_written")?;
            if is_written == 1 || Snowflake::from_uuid(row.try_get("other")?) == Some(number) {
                found.insert(row.try_get("id")?);
            }
        }
    }
    Ok(found)
}

/// Sees to it that each of these new rows has a number nobody else has. Rows made here for
/// something Discord has no row for never keep the number their id spells: that is the thread's.
pub(super) async fn settle_numbers(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    kind: Kind,
    ids: &[Uuid],
) -> anyhow::Result<()> {
    let spelled: Vec<(Uuid, Snowflake)> = ids
        .iter()
        .filter_map(|id| Some((*id, Snowflake::from_uuid(*id)?)))
        .collect();
    let (copied, made): (Vec<_>, Vec<_>) = spelled
        .into_iter()
        .partition(|(id, number)| number.is_imported(*id, kind, key));
    let taken = taken(conn, kind, &copied).await?;
    let without = copied.iter().filter(|(id, _)| taken.contains(id));
    for (id, number) in made.iter().chain(without) {
        own_number(conn, kind, *id, number.unix_ms()).await?;
    }
    Ok(())
}

/// A free number from the same millisecond; a row that has one of its own keeps it.
async fn own_number(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
    unix_ms: u64,
) -> anyhow::Result<()> {
    let has_one: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM discord_id_overrides WHERE kind = ? AND id = ?)",
    )
    .bind(kind as i64)
    .bind(id)
    .fetch_one(&mut *conn)
    .await?;
    if has_one {
        return Ok(());
    }
    // A thread is found by its first message's number, so those two kinds must not meet.
    let kinds: &[Kind] = match kind {
        Kind::Message | Kind::Channel => &[Kind::Message, Kind::Channel],
        _ => &[kind],
    };
    'tries: for _ in 0..TRIES {
        let random = Uuid::now_v7().as_u128() as u64 & 0x3F_FFFF;
        let number = Snowflake((unix_ms.saturating_sub(EPOCH_MS) << 22) | random);
        for other in kinds {
            if !taken(conn, *other, &[(id, number)]).await?.is_empty() {
                continue 'tries;
            }
        }
        return write(conn, kind, number, id).await;
    }
    anyhow::bail!("no free number for {id}")
}

async fn write(
    conn: &mut SqliteConnection,
    kind: Kind,
    number: Snowflake,
    id: Uuid,
) -> anyhow::Result<()> {
    sqlx::query(
        "INSERT INTO discord_id_overrides (kind, snowflake, id) VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
    )
    .bind(kind as i64)
    .bind(to_column(number))
    .bind(id)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// A thread and its first message have one number on Discord. Both are written down, because
/// otherwise the message would be taken for a second owner of the thread's number.
pub(super) async fn share_numbers(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    threads: &[Uuid],
) -> anyhow::Result<()> {
    let numbered: Vec<(Uuid, Snowflake)> = threads
        .iter()
        .filter_map(|id| Some((*id, Snowflake::from_uuid(*id)?)))
        .collect();
    let messages: Vec<_> = numbered
        .iter()
        .map(|(_, number)| (number.imported_uuid(Kind::Message, key), *number))
        .collect();
    let taken = taken(conn, Kind::Message, &messages).await?;
    for ((thread, number), (message, _)) in numbered.iter().zip(&messages) {
        write(conn, Kind::Channel, *number, *thread).await?;
        if !taken.contains(message) {
            write(conn, Kind::Message, *number, *message).await?;
        }
    }
    Ok(())
}

/// Gives the Space the server's number, which bots know it by. False when it goes by that
/// already, or by the one of another copied server that is still here.
pub(super) async fn take_server_number(
    conn: &mut SqliteConnection,
    guild: Snowflake,
) -> anyhow::Result<bool> {
    let done = sqlx::query(
        "INSERT INTO discord_id_overrides (kind, snowflake, id)
         SELECT ?1, ?2, id FROM roles WHERE is_everyone = 1
         ON CONFLICT (kind, id) DO UPDATE SET snowflake = excluded.snowflake
          WHERE discord_id_overrides.snowflake != excluded.snowflake
            AND NOT EXISTS (SELECT 1 FROM discord_channels WHERE guild_id = discord_id_overrides.snowflake)",
    )
    .bind(Kind::Guild as i64)
    .bind(to_column(guild))
    .execute(&mut *conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// Gives a member the number they have on Discord, whoever claimed `copy` before. False when it
/// is theirs already, or belongs to an account that has nothing to do with this.
pub(super) async fn take_person_number(
    conn: &mut SqliteConnection,
    (id, copy): (Snowflake, Uuid),
    member: UserId,
) -> anyhow::Result<bool> {
    let holder: Option<UserId> =
        sqlx::query_scalar("SELECT id FROM discord_id_overrides WHERE kind = 4 AND snowflake = ?")
            .bind(to_column(id))
            .fetch_optional(&mut *conn)
            .await?;
    Ok(holder != Some(member) && Store::pass_discord_number(conn, id, copy, member.0).await?)
}

/// The copied accounts of somebody who is being deleted, whose ids still spell who they are on
/// Discord. To be asked before their claims are forgotten.
pub(crate) async fn accounts_that_tell(
    conn: &mut SqliteConnection,
    user: UserId,
) -> anyhow::Result<Vec<UserId>> {
    Ok(sqlx::query_scalar(
        "SELECT user_id FROM imported_people WHERE user_id = ?1
         UNION SELECT imported_id FROM imported_people_claims WHERE user_id = ?1",
    )
    .bind(user)
    .fetch_all(conn)
    .await?)
}

/// Gives such accounts a number that tells nothing, so that nobody comes by the real one.
pub(crate) async fn hide_numbers(
    conn: &mut SqliteConnection,
    accounts: &[UserId],
) -> anyhow::Result<()> {
    for account in accounts {
        own_number(conn, Kind::User, account.0, now_ms() as u64).await?;
    }
    Ok(())
}

impl Store {
    /// Members who linked their Discord account before anything of theirs was copied go by
    /// their number there as well. How many got it now.
    pub(crate) async fn number_linked_people(&self, key: &[u8; 32]) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let linked: Vec<(i64, UserId)> = sqlx::query_as(
            "SELECT m.snowflake, m.user_id FROM discord_members m
               JOIN discord_people d ON d.user_id = m.user_id AND d.external_id = CAST(m.snowflake AS TEXT)
              WHERE NOT EXISTS (SELECT 1 FROM discord_vouched v WHERE v.snowflake = m.snowflake AND v.origin = 'slack')
                AND NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.provider = 'slack' AND l.person = CAST(m.snowflake AS TEXT))
                AND NOT EXISTS (SELECT 1 FROM discord_id_overrides o
                                 WHERE o.kind = 4 AND o.snowflake = m.snowflake AND o.id = m.user_id)",
        )
        .fetch_all(&mut *tx)
        .await?;
        let mut given = 0;
        for (id, member) in linked {
            let id = super::from_column(id);
            let copy = id.imported_uuid(Kind::User, key);
            given += usize::from(take_person_number(&mut tx, (id, copy), member).await?);
        }
        tx.commit().await?;
        Ok(given)
    }
}
