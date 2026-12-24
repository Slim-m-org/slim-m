// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages whose push the relay has not answered yet. The row is written with the message, so a
//! server that is killed in between still finds it; see [`crate::push`].

use std::collections::HashSet;

use sqlx::SqliteConnection;
use uuid::Uuid;

use super::{Message, Store, now_ms};
use crate::ids::{ChannelId, DeviceId, MessageId, UserId};

/// An older push helps nobody any more.
pub const PUSH_LIFE_MS: i64 = 10 * 60 * 1000;
/// Longer than the first try can take, so a row this old whose sender is gone was forgotten.
const FIRST_TRY_MS: i64 = 2 * 60 * 1000;
/// The wait after each failed try, before the random part; after one more it is given up.
const TRY_AGAIN_MS: [i64; 3] = [30_000, 120_000, 300_000];

/// Who a message wakes, as far as the message itself does not say it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Wake {
    /// Whether a reply pings the author it answers.
    pub mention_reply: bool,
    /// Whose `MENTION_EVERYONE` decides how far mass mentions reach; see [`crate::push::SentMessage`].
    pub mass_authority: Option<UserId>,
    /// When set, only these members are pushed as mentioned.
    pub mention_only: Option<Vec<UserId>>,
    /// Who `@here` means, when the message says it: those connected as it was written.
    pub here: Option<Vec<UserId>>,
}

impl Wake {
    /// For something `author` wrote themselves.
    pub fn by(author: UserId) -> Self {
        Self {
            mass_authority: Some(author),
            ..Self::default()
        }
    }
}

/// What a send does beside storing the message.
#[derive(Debug, Clone, Default)]
pub struct Sending {
    /// Refuses a send this soon after the author's last one in the channel.
    pub slow_mode_window_ms: Option<i64>,
    /// Set while push is switched on and the caller goes on to push the message.
    pub wake: Option<Wake>,
}

impl From<Option<i64>> for Sending {
    fn from(slow_mode_window_ms: Option<i64>) -> Self {
        Self {
            slow_mode_window_ms,
            wake: None,
        }
    }
}

/// A push that is still to be sent, made from the message as it is now.
#[derive(Debug)]
pub struct WaitingPush {
    pub message: Message,
    pub author_id: UserId,
    pub wake: Wake,
    /// The devices the relay did not take it for; `None` when it took none.
    pub only: Option<Vec<DeviceId>>,
}

pub(in crate::store) async fn insert(
    conn: &mut SqliteConnection,
    (message, now): (MessageId, i64),
    wake: &Wake,
) -> anyhow::Result<()> {
    let ids = |users: &Option<Vec<UserId>>| users.as_ref().map(|users| written(users, |id| id.0));
    sqlx::query(
        "INSERT INTO push_outbox (message_id, made_at, next_try_at, mention_reply,
             mass_authority_user_id, mention_only, here)
         VALUES (?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(message)
    .bind(now)
    .bind(now + FIRST_TRY_MS)
    .bind(wake.mention_reply)
    .bind(wake.mass_authority)
    .bind(ids(&wake.mention_only))
    .bind(ids(&wake.here))
    .execute(conn)
    .await?;
    Ok(())
}

fn written<T>(ids: &[T], bytes: fn(&T) -> Uuid) -> Vec<u8> {
    ids.iter().flat_map(|id| bytes(id).into_bytes()).collect()
}

fn read<T>(ids: Option<Vec<u8>>, of: fn(Uuid) -> T) -> Option<Vec<T>> {
    let (ids, _) = ids.as_deref()?.as_chunks::<16>();
    Some(ids.iter().map(|id| of(Uuid::from_bytes(*id))).collect())
}

/// How much of its wait a try in a channel comes later, in percent.
type LatePercent<'a> = &'a (dyn Fn(ChannelId) -> i64 + Sync);

/// When the try after `tries` begun ones is due, or `None` when that was the last.
fn next_try(tries: i64, now: i64, late_percent: i64) -> Option<i64> {
    let tries = usize::try_from(tries).ok()?.checked_sub(1)?;
    let wait = TRY_AGAIN_MS.get(tries)?;
    Some(now + wait + wait * late_percent / 100)
}

#[derive(sqlx::FromRow)]
struct Row {
    channel_id: ChannelId,
    made_at: i64,
    tries: i64,
    mention_reply: bool,
    mass_authority_user_id: Option<UserId>,
    mention_only: Option<Vec<u8>>,
    here: Option<Vec<u8>>,
    waiting: Option<Vec<u8>>,
}

/// What became of a push that was to be tried again.
#[derive(Debug)]
pub enum Resumed {
    /// The try is counted already.
    Try(Box<WaitingPush>),
    /// It was sent, or the message is gone.
    Nothing,
    /// It is too old or was tried often enough.
    GivenUp,
}

impl Store {
    /// The messages whose push is due, the newest first. A server that started at `started_at`
    /// also finds those whose first try an earlier one had begun.
    pub async fn due_pushes(&self, now: i64, started_at: i64) -> anyhow::Result<Vec<MessageId>> {
        let due = sqlx::query_scalar(
            "SELECT message_id FROM push_outbox
             WHERE next_try_at <= ?1 OR (tries = 1 AND made_at < ?2)
             ORDER BY made_at DESC, message_id DESC",
        );
        Ok(due.bind(now).bind(started_at).fetch_all(&self.pool).await?)
    }

    /// Takes out what is too old at `now`, and says how many that were.
    pub async fn drop_stale_pushes(&self, now: i64) -> anyhow::Result<u64> {
        let stale = sqlx::query("DELETE FROM push_outbox WHERE made_at <= ?");
        let done = stale.bind(now - PUSH_LIFE_MS).execute(&self.pool).await?;
        Ok(done.rows_affected())
    }

    /// For a server that has push switched off: nobody would ever take the rows out.
    pub async fn drop_all_pushes(&self) -> anyhow::Result<()> {
        let all = sqlx::query("DELETE FROM push_outbox");
        all.execute(&self.pool).await?;
        Ok(())
    }

    /// When the next try is, or `None` when nothing waits.
    pub async fn next_push_try(&self) -> anyhow::Result<Option<i64>> {
        let next = sqlx::query_scalar("SELECT MIN(next_try_at) FROM push_outbox");
        Ok(next.fetch_one(&self.pool).await?)
    }

    /// Begins another try of `id` and commits that first, so a push that ends the server cannot
    /// do so again and again. The one after it is `late_percent` of its wait later.
    pub async fn resume_push(
        &self,
        id: MessageId,
        late_percent: LatePercent<'_>,
    ) -> anyhow::Result<Resumed> {
        let mut tx = self.begin_write().await?;
        let row: Option<Row> = sqlx::query_as(
            "SELECT channel_id, made_at, tries, mention_reply, mass_authority_user_id, mention_only,
                    here, waiting
             FROM push_outbox JOIN messages ON messages.id = message_id WHERE message_id = ?",
        )
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(row) = row else {
            return Ok(Resumed::Nothing);
        };
        let now = now_ms();
        if now - row.made_at >= PUSH_LIFE_MS || row.tries > TRY_AGAIN_MS.len() as i64 {
            delete(&mut tx, id).await?;
            tx.commit().await?;
            return Ok(Resumed::GivenUp);
        }
        let tries = row.tries + 1;
        // After the last one it lies until it is too old, should this server end during it.
        let late = late_percent(row.channel_id);
        let next = next_try(tries, now, late).unwrap_or(row.made_at + PUSH_LIFE_MS);
        sqlx::query("UPDATE push_outbox SET tries = ?, next_try_at = ? WHERE message_id = ?")
            .bind(tries)
            .bind(next)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        let Some(message) = self.message(id).await? else {
            return Ok(Resumed::Nothing);
        };
        let Some(author_id) = message.author_id else {
            return Ok(Resumed::Nothing);
        };
        Ok(Resumed::Try(Box::new(WaitingPush {
            message,
            author_id,
            wake: Wake {
                mention_reply: row.mention_reply,
                mass_authority: row.mass_authority_user_id,
                mention_only: read(row.mention_only, UserId),
                here: read(row.here, UserId),
            },
            only: read(row.waiting, DeviceId),
        })))
    }

    /// Who `@here` means in a message whose push is under way, when it said so as it was written.
    pub async fn here_of_push(&self, id: MessageId) -> anyhow::Result<Option<HashSet<UserId>>> {
        let here = sqlx::query_scalar("SELECT here FROM push_outbox WHERE message_id = ?");
        let here: Option<Option<Vec<u8>>> = here.bind(id).fetch_optional(&self.pool).await?;
        Ok(read(here.flatten(), UserId).map(|here| here.into_iter().collect()))
    }

    /// Nothing is left to do for these.
    pub async fn forget_pushes(&self, ids: &[MessageId]) -> anyhow::Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        let mut tx = self.begin_write().await?;
        for id in ids {
            delete(&mut tx, *id).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// The relay did not take it for the devices `waiting`, or for the same as before when that is
    /// `None`. Tried again later, `late_percent` of the wait later still. False when it is given
    /// up instead, because that was the last try or the next would be too late to help.
    pub async fn postpone_push(
        &self,
        id: MessageId,
        waiting: Option<&[DeviceId]>,
        late_percent: LatePercent<'_>,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let row = sqlx::query_as(
            "SELECT channel_id, made_at, tries
             FROM push_outbox JOIN messages ON messages.id = message_id WHERE message_id = ?",
        );
        let row: Option<(ChannelId, i64, i64)> = row.bind(id).fetch_optional(&mut *tx).await?;
        let Some((channel_id, made_at, tries)) = row else {
            return Ok(true);
        };
        let next = next_try(tries, now_ms(), late_percent(channel_id))
            .filter(|next| next - made_at < PUSH_LIFE_MS);
        match next {
            Some(next) => {
                sqlx::query(
                    "UPDATE push_outbox SET next_try_at = ?, waiting = COALESCE(?, waiting)
                     WHERE message_id = ?",
                )
                .bind(next)
                .bind(waiting.map(|devices| written(devices, |id| id.0)))
                .bind(id)
                .execute(&mut *tx)
                .await?;
            }
            None => delete(&mut tx, id).await?,
        }
        tx.commit().await?;
        Ok(next.is_some())
    }
}

async fn delete(conn: &mut SqliteConnection, id: MessageId) -> anyhow::Result<()> {
    let row = sqlx::query("DELETE FROM push_outbox WHERE message_id = ?");
    row.bind(id).execute(conn).await?;
    Ok(())
}
