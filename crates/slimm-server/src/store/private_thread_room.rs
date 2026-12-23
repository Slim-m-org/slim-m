// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many private threads there may be. Only open ones count, as on Discord: one that is locked
//! or put away gives its place back, and needs one again to be opened. All of them together have a
//! bound of their own, because each is judged for everybody who lists the channels.

use super::channel_settings::settings_update;
use super::pool_access::Turn;
use super::threads::MAX_THREADS_PER_CHANNEL;
use super::{ChannelPatch, Store};
use crate::ids::{ChannelId, UserId};

const MAX_OPEN_PER_MAKER: i64 = 250;
const MAX_OPEN_IN_SERVER: i64 = 2000;
/// Open or not, so that one bot cannot take all the places below.
const MAX_PER_MAKER: i64 = 2500;
const MAX_IN_SERVER: i64 = 5000;

/// Which of the bounds on private threads is reached.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Whose {
    Channel,
    Maker,
    Server,
    /// As the maker's, with those that are locked or put away.
    MakerAll,
    /// As the server's, with those that are locked or put away.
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
    all_by_maker: i64,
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
                COUNT(o.id) FILTER (WHERE o.made_by = me.made_by) AS all_by_maker,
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
            () if counted.all_by_maker >= MAX_PER_MAKER => Some(Whose::MakerAll),
            () if counted.everything >= MAX_IN_SERVER => Some(Whose::All),
            () => None,
        },
    }))
}

/// What of a thread is to change; `None` leaves a part as it is.
#[derive(Debug, Clone, Copy, Default)]
pub struct ThreadPatch<'a> {
    /// Only a private one has a name and a slow mode of its own.
    pub name: Option<&'a str>,
    pub slow_mode_seconds: Option<i64>,
    pub locked: Option<bool>,
    /// Of a private one: whether everybody in it may bring in others.
    pub invitable: Option<bool>,
    /// What only bots know of it, and whose name it is kept under.
    pub extras: Option<(ChannelId, Option<&'a str>)>,
}

/// A bot's message that would open a thread again for which there is no place.
#[derive(Debug)]
pub struct NoPlaceToReopen(pub Whose);

impl std::fmt::Display for NoPlaceToReopen {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "no place to open this thread again: {:?}", self.0)
    }
}

impl std::error::Error for NoPlaceToReopen {}

/// Refuses a bot's or a webhook's message in a thread that was put away and has no place to be
/// open again, as the message would open it. A person's always goes through.
pub(super) async fn refuse_reopening(
    db: &mut sqlx::SqliteConnection,
    thread: ChannelId,
    author: UserId,
) -> anyhow::Result<()> {
    // Asked for every message, and hardly any goes to such a thread.
    let is_asked: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM discord_channel_extras WHERE channel_id = ?
             AND json_extract(body, '$.thread.archived_at') IS NOT NULL)
         AND EXISTS (SELECT 1 FROM users WHERE id = ? AND (is_bot = 1 OR is_webhook = 1))",
    )
    .bind(thread)
    .bind(author)
    .fetch_one(&mut *db)
    .await?;
    if !is_asked {
        return Ok(());
    }
    let room = room(db, thread).await?;
    let room = room.filter(|room| !room.is_open && !room.is_locked);
    match room.and_then(|room| room.full) {
        Some(whose) => Err(NoPlaceToReopen(whose).into()),
        None => Ok(()),
    }
}

impl Store {
    /// Stores all of `patch` or, when it opens the thread again and there is no place, nothing
    /// and answers which bound is reached. Otherwise whether anything changed.
    pub async fn edit_thread(
        &self,
        Turn { mut tx, .. }: Turn,
        thread: ChannelId,
        patch: ThreadPatch<'_>,
    ) -> anyhow::Result<Result<bool, Whose>> {
        let before = room(&mut tx, thread).await?;
        let mut changed = patch.extras.is_some();
        let own = ChannelPatch {
            name: patch.name,
            slow_mode_seconds: patch.slow_mode_seconds,
            ..ChannelPatch::default()
        };
        if !own.is_empty() {
            let mut update = settings_update(thread, &own);
            let done = update.build().execute(&mut *tx).await?;
            changed |= done.rows_affected() > 0;
        }
        if let Some(locked) = patch.locked {
            let query = match locked {
                true => "INSERT INTO thread_locks (channel_id) VALUES (?) ON CONFLICT DO NOTHING",
                false => "DELETE FROM thread_locks WHERE channel_id = ?",
            };
            let done = sqlx::query(query).bind(thread).execute(&mut *tx);
            changed |= done.await?.rows_affected() > 0;
        }
        if let Some(invitable) = patch.invitable {
            let done = sqlx::query(
                "UPDATE private_threads SET invitable = ?1 WHERE channel_id = ?2 AND invitable != ?1",
            );
            let done = done.bind(invitable).bind(thread).execute(&mut *tx);
            changed |= done.await?.rows_affected() > 0;
        }
        if let Some((key, body)) = patch.extras {
            super::discord::channel_extras::write(&mut tx, key, body).await?;
        }
        if before.is_some_and(|before| !before.is_open) {
            let room = room(&mut tx, thread).await?.filter(|room| room.is_open);
            if let Some(whose) = room.and_then(|room| room.full) {
                return Ok(Err(whose));
            }
        }
        tx.commit().await?;
        Ok(Ok(changed))
    }
}
