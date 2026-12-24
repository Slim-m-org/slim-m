// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages whose push the relay has not answered yet. The row is written with the message, so a
//! server that is killed in between still finds it; see [`crate::push`].

use sqlx::SqliteConnection;
use uuid::Uuid;

use super::{Message, Store, now_ms};
use crate::ids::{DeviceId, MessageId, UserId};

/// An older push helps nobody any more.
pub const PUSH_LIFE_MS: i64 = 10 * 60 * 1000;
/// Longer than the first try can take, so a row this old whose sender is gone was forgotten.
const FIRST_TRY_MS: i64 = 60 * 1000;
/// The wait after each failed try, before the random part.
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
    sqlx::query(
        "INSERT INTO push_outbox
             (message_id, made_at, next_try_at, mention_reply, mass_authority, mention_only)
         VALUES (?, ?, ?, ?, ?, ?)",
    )
    .bind(message)
    .bind(now)
    .bind(now + FIRST_TRY_MS)
    .bind(wake.mention_reply)
    .bind(wake.mass_authority)
    .bind(
        wake.mention_only
            .as_ref()
            .map(|users| written(users.iter().map(|user| user.0))),
    )
    .execute(conn)
    .await?;
    Ok(())
}

fn written(ids: impl Iterator<Item = Uuid>) -> String {
    serde_json::json!(ids.map(|id| id.to_string()).collect::<Vec<_>>()).to_string()
}

fn read<T>(ids: Option<&str>, of: fn(Uuid) -> T) -> anyhow::Result<Option<Vec<T>>> {
    let Some(ids) = ids else { return Ok(None) };
    let ids: Vec<String> = serde_json::from_str(ids)?;
    let ids = ids.iter().map(|id| Ok(of(Uuid::parse_str(id)?)));
    ids.collect::<anyhow::Result<_>>().map(Some)
}

#[derive(sqlx::FromRow)]
struct Row {
    mention_reply: bool,
    mass_authority: Option<UserId>,
    mention_only: Option<String>,
    waiting: Option<String>,
}

impl Store {
    /// The messages whose push is due, the newest first, and drops what is too old. A server that
    /// started at `started_at` also finds what an earlier one had begun.
    pub async fn due_pushes(&self, now: i64, started_at: i64) -> anyhow::Result<Vec<MessageId>> {
        let rows: Vec<(MessageId, i64)> = sqlx::query_as(
            "SELECT message_id, made_at FROM push_outbox
             WHERE next_try_at <= ?1 OR (tries = 0 AND made_at < ?2)
             ORDER BY made_at DESC, message_id DESC",
        )
        .bind(now)
        .bind(started_at)
        .fetch_all(&self.pool)
        .await?;
        let (due, stale): (Vec<_>, Vec<_>) = rows
            .into_iter()
            .partition(|(_, made_at)| now - made_at < PUSH_LIFE_MS);
        let ids = |rows: Vec<(MessageId, i64)>| rows.into_iter().map(|(id, _)| id).collect();
        self.forget_pushes(ids(stale)).await?;
        Ok(ids(due))
    }

    /// When the next try is, or `None` when nothing waits.
    pub async fn next_push_try(&self) -> anyhow::Result<Option<i64>> {
        let next = sqlx::query_scalar("SELECT MIN(next_try_at) FROM push_outbox");
        Ok(next.fetch_one(&self.pool).await?)
    }

    /// The push of `id`, or `None` once it was sent or the message is gone.
    pub async fn waiting_push(&self, id: MessageId) -> anyhow::Result<Option<WaitingPush>> {
        let row: Option<Row> = sqlx::query_as(
            "SELECT o.mention_reply, o.mass_authority, o.mention_only, o.waiting
             FROM push_outbox o WHERE o.message_id = ?",
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else { return Ok(None) };
        let Some(message) = self.message(id).await? else {
            return Ok(None);
        };
        let Some(author_id) = message.author_id else {
            return Ok(None);
        };
        Ok(Some(WaitingPush {
            message,
            author_id,
            wake: Wake {
                mention_reply: row.mention_reply,
                mass_authority: row.mass_authority,
                mention_only: read(row.mention_only.as_deref(), UserId)?,
            },
            only: read(row.waiting.as_deref(), DeviceId)?,
        }))
    }

    /// Nothing is left to do for these.
    pub async fn forget_pushes(&self, ids: Vec<MessageId>) -> anyhow::Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        let mut tx = self.begin_write().await?;
        for id in ids {
            sqlx::query("DELETE FROM push_outbox WHERE message_id = ?")
                .bind(id)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// The relay did not take it for the devices `waiting`, or for any when that is `None`. Tried again
    /// later, `late_percent` of the wait later still, unless that would be too late to help.
    pub async fn postpone_push(
        &self,
        id: MessageId,
        waiting: Option<&[DeviceId]>,
        late_percent: i64,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let row: Option<(i64, i64)> =
            sqlx::query_as("SELECT made_at, tries FROM push_outbox WHERE message_id = ?")
                .bind(id)
                .fetch_optional(&mut *tx)
                .await?;
        let Some((made_at, tries)) = row else {
            return Ok(());
        };
        let wait = usize::try_from(tries)
            .ok()
            .and_then(|tries| TRY_AGAIN_MS.get(tries));
        let next = wait.map(|wait| now_ms() + wait + wait * late_percent / 100);
        match next.filter(|next| next - made_at < PUSH_LIFE_MS) {
            Some(next) => {
                sqlx::query(
                    "UPDATE push_outbox SET tries = tries + 1, next_try_at = ?,
                         waiting = COALESCE(?, waiting) WHERE message_id = ?",
                )
                .bind(next)
                .bind(waiting.map(|devices| written(devices.iter().map(|device| device.0))))
                .bind(id)
                .execute(&mut *tx)
                .await?;
            }
            None => {
                sqlx::query("DELETE FROM push_outbox WHERE message_id = ?")
                    .bind(id)
                    .execute(&mut *tx)
                    .await?;
            }
        }
        tx.commit().await?;
        Ok(())
    }
}
