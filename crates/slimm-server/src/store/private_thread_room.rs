// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many private threads there may be. Only open ones count, as on Discord: one that is locked
//! or put away gives its place back, and needs one again to be opened. All of them together have a
//! bound of their own, because each is judged for everybody who lists the channels.

use super::Store;
use super::threads::MAX_THREADS_PER_CHANNEL;
use crate::ids::ChannelId;

const MAX_OPEN_PER_MAKER: i64 = 250;
const MAX_OPEN_IN_SERVER: i64 = 2000;
/// Open or not.
const MAX_IN_SERVER: i64 = 5000;

/// Which of the bounds on private threads is reached.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Whose {
    Channel,
    Maker,
    Server,
    /// Those that are locked or put away counted too.
    All,
}

pub(super) struct Room {
    pub(super) is_open: bool,
    pub(super) is_locked: bool,
    /// The bound that leaves no place for this one beside the others.
    pub(super) full: Option<Whose>,
}

#[derive(sqlx::FromRow)]
struct Counted {
    is_open: bool,
    is_locked: bool,
    in_channel: i64,
    by_maker: i64,
    open: i64,
    everything: i64,
}

/// `None` for what is no live private thread. A message after one was put away has opened it again,
/// as in `discord/view/threads.rs`.
pub(super) async fn room(
    db: &mut sqlx::SqliteConnection,
    thread: ChannelId,
) -> Result<Option<Room>, sqlx::Error> {
    let is_private = sqlx::query("SELECT 1 FROM private_threads WHERE channel_id = ?");
    let is_private = is_private.bind(thread).fetch_optional(&mut *db).await?;
    if is_private.is_none() {
        return Ok(None);
    }
    let counted: Option<Counted> = sqlx::query_as(
        "WITH locked AS (
             SELECT c.id, c.private_under, p.made_by,
                    EXISTS (SELECT 1 FROM thread_locks l WHERE l.channel_id = c.id) AS is_locked
             FROM channels c JOIN private_threads p ON p.channel_id = c.id
             WHERE c.private_under IS NOT NULL AND c.deleted_at IS NULL
         ), judged AS MATERIALIZED (
             SELECT t.*, NOT is_locked AND NOT EXISTS (
                 SELECT 1 FROM discord_channel_extras e WHERE e.channel_id = t.id
                 AND json_extract(e.body, '$.thread.archived_at') >= COALESCE(
                     (SELECT m.created_at FROM messages m
                      WHERE m.channel_id = t.id AND m.deleted_at IS NULL
                      ORDER BY m.seq DESC LIMIT 1), 0)) AS is_open
             FROM locked t
         )
         SELECT me.is_open, me.is_locked,
                COUNT(o.id) FILTER (WHERE o.is_open AND o.private_under = me.private_under)
                    AS in_channel,
                COUNT(o.id) FILTER (WHERE o.is_open AND o.made_by = me.made_by) AS by_maker,
                COUNT(o.id) FILTER (WHERE o.is_open) AS open,
                COUNT(o.id) AS everything
         FROM judged me LEFT JOIN judged o ON o.id != me.id
         WHERE me.id = ? GROUP BY me.id",
    )
    .bind(thread)
    .fetch_optional(db)
    .await?;
    Ok(counted.map(|counted| Room {
        is_open: counted.is_open,
        is_locked: counted.is_locked,
        full: match () {
            () if counted.in_channel >= MAX_THREADS_PER_CHANNEL => Some(Whose::Channel),
            () if counted.by_maker >= MAX_OPEN_PER_MAKER => Some(Whose::Maker),
            () if counted.open >= MAX_OPEN_IN_SERVER => Some(Whose::Server),
            () if counted.everything >= MAX_IN_SERVER => Some(Whose::All),
            () => None,
        },
    }))
}

impl Store {
    /// Whether anything changed, or which bound keeps the thread from being opened again.
    pub async fn set_thread_lock(
        &self,
        thread: ChannelId,
        locked: bool,
    ) -> anyhow::Result<Result<bool, Whose>> {
        let query = match locked {
            true => "INSERT INTO thread_locks (channel_id) VALUES (?) ON CONFLICT DO NOTHING",
            false => "DELETE FROM thread_locks WHERE channel_id = ?",
        };
        let mut tx = self.begin_write().await?;
        let done = sqlx::query(query).bind(thread).execute(&mut *tx).await?;
        let changed = done.rows_affected() > 0;
        if changed && !locked {
            let room = room(&mut tx, thread).await?.filter(|room| room.is_open);
            if let Some(whose) = room.and_then(|room| room.full) {
                return Ok(Err(whose));
            }
        }
        tx.commit().await?;
        Ok(Ok(changed))
    }

    /// Stores what bots gave a thread under `key`, unless that opens it again and it has no place.
    pub async fn set_thread_extras(
        &self,
        thread: ChannelId,
        key: ChannelId,
        body: Option<&str>,
    ) -> anyhow::Result<Result<(), Whose>> {
        let mut tx = self.begin_write().await?;
        let before = room(&mut tx, thread).await?;
        super::discord::channel_extras::write(&mut tx, key, body).await?;
        if before.is_some_and(|before| !before.is_open) {
            let room = room(&mut tx, thread).await?.filter(|room| room.is_open);
            if let Some(whose) = room.and_then(|room| room.full) {
                return Ok(Err(whose));
            }
        }
        tx.commit().await?;
        Ok(Ok(()))
    }

    /// Which bound keeps a message from opening this thread again, if it was put away.
    pub async fn no_place_to_reopen(&self, thread: ChannelId) -> anyhow::Result<Option<Whose>> {
        let mut conn = self.pool.acquire().await?;
        // Asked for every message, and hardly any goes to such a thread.
        let put_away: Option<bool> = sqlx::query_scalar(
            "SELECT json_extract(body, '$.thread.archived_at') IS NOT NULL
             FROM discord_channel_extras WHERE channel_id = ?",
        )
        .bind(thread)
        .fetch_optional(&mut *conn)
        .await?;
        if put_away != Some(true) {
            return Ok(None);
        }
        let room = room(&mut conn, thread).await?;
        let room = room.filter(|room| !room.is_open && !room.is_locked);
        Ok(room.and_then(|room| room.full))
    }
}
