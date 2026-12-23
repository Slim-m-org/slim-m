// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads (migration 0331): channels that only their members see.
//!
//! Every right in one is a right in the channel it is under. Nobody has more there, whoever loses
//! sight of that channel loses the thread, and no overwrite can change either.

use std::collections::{HashMap, HashSet};

use super::channels::channel_create::insert_channel_in_tx;
use super::threads::MAX_THREADS_PER_CHANNEL;
use super::{
    Channel, ChannelDefaults, CreateChannelError, CreatedChannel, MAX_IDS_PER_QUERY, NewChannel,
    Store, TEXT_CHANNEL_KIND, now_ms,
};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// What somebody who holds `held` in the channel above has in the thread. Whoever manages
/// channels there sees every thread, as whoever manages threads does on Discord.
pub(super) fn narrowed(held: Permissions, is_member: bool) -> Permissions {
    let sees = held.contains(Permissions::VIEW_CHANNEL)
        && (is_member || held.contains(Permissions::MANAGE_CHANNELS));
    match sees {
        true => held,
        false => Permissions::NONE,
    }
}

#[derive(Debug, Clone, Copy)]
pub struct NewPrivateThread<'a> {
    pub id: ChannelId,
    pub under: ChannelId,
    pub name: &'a str,
    pub slow_mode_seconds: i64,
    /// Its first member.
    pub by: UserId,
    /// Whether everybody in it may bring in others, and not only `by` and channel managers.
    pub invitable: bool,
}

#[derive(Debug)]
pub enum PrivateThreadError {
    /// `under` is no live text channel of the server, or is itself a thread.
    NoPlace,
    TooMany,
    Channel(CreateChannelError),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, sqlx::FromRow)]
pub struct PrivateThread {
    /// `None` once that account is gone.
    pub made_by: Option<UserId>,
    pub invitable: bool,
    pub messages: i64,
    pub last_message_at: Option<i64>,
}

impl From<sqlx::Error> for PrivateThreadError {
    fn from(err: sqlx::Error) -> Self {
        Self::Channel(CreateChannelError::Internal(err.into()))
    }
}

impl From<anyhow::Error> for PrivateThreadError {
    fn from(err: anyhow::Error) -> Self {
        Self::Channel(CreateChannelError::Internal(err))
    }
}

impl Store {
    /// Asking again with the same id gives the same thread, unless it is another's id by now.
    pub async fn start_private_thread(
        &self,
        new: NewPrivateThread<'_>,
    ) -> Result<CreatedChannel, PrivateThreadError> {
        if let Some(channel) = self.channel_including_deleted(new.id).await? {
            let is_same = channel.private_under == Some(new.under);
            return match is_same && self.channel(new.id).await?.is_some() {
                true => Ok(CreatedChannel {
                    channel,
                    fresh: false,
                }),
                false => Err(PrivateThreadError::Channel(CreateChannelError::IdConflict)),
            };
        }
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let place: Option<(Option<uuid::Uuid>,)> = sqlx::query_as(
            "SELECT category_id FROM channels
             WHERE id = ? AND deleted_at IS NULL AND kind = 'text'
               AND parent_message_id IS NULL AND private_under IS NULL",
        )
        .bind(new.under)
        .fetch_optional(&mut *tx)
        .await?;
        let Some((category,)) = place else {
            return Err(PrivateThreadError::NoPlace);
        };
        let count: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM channels WHERE private_under = ? AND deleted_at IS NULL",
        )
        .bind(new.under)
        .fetch_one(&mut *tx)
        .await?;
        if count >= MAX_THREADS_PER_CHANNEL {
            return Err(PrivateThreadError::TooMany);
        }
        let row = NewChannel {
            id: new.id,
            name: new.name,
            kind: TEXT_CHANNEL_KIND,
            category_id: category.map(crate::ids::ChannelCategoryId),
            defaults: ChannelDefaults::default(),
        };
        let made = insert_channel_in_tx(&mut tx, &row, now).await;
        let mut channel = made.map_err(PrivateThreadError::Channel)?;
        sqlx::query("UPDATE channels SET private_under = ?, slow_mode_seconds = ? WHERE id = ?")
            .bind(new.under)
            .bind(new.slow_mode_seconds)
            .bind(new.id)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO private_threads (channel_id, made_by, invitable) VALUES (?, ?, ?)",
        )
        .bind(new.id)
        .bind(new.by)
        .bind(new.invitable)
        .execute(&mut *tx)
        .await?;
        sqlx::query("INSERT INTO thread_members (channel_id, user_id, joined_at) VALUES (?, ?, ?)")
            .bind(new.id)
            .bind(new.by)
            .bind(now)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        channel.private_under = Some(new.under);
        channel.slow_mode_seconds = new.slow_mode_seconds;
        Ok(CreatedChannel {
            channel,
            fresh: true,
        })
    }

    /// `None` for a channel that is no private thread.
    pub async fn private_thread(&self, id: ChannelId) -> anyhow::Result<Option<PrivateThread>> {
        let row = sqlx::query_as(
            "SELECT p.made_by, p.invitable,
                    (SELECT COUNT(*) FROM messages m
                     WHERE m.channel_id = p.channel_id AND m.deleted_at IS NULL) AS messages,
                    (SELECT MAX(m.created_at) FROM messages m
                     WHERE m.channel_id = p.channel_id AND m.deleted_at IS NULL) AS last_message_at
             FROM private_threads p WHERE p.channel_id = ?",
        );
        Ok(row.bind(id).fetch_optional(&self.pool).await?)
    }

    /// Whether anything changed.
    pub async fn set_thread_invitable(
        &self,
        thread: ChannelId,
        invitable: bool,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE private_threads SET invitable = ?1 WHERE channel_id = ?2 AND invitable != ?1",
        );
        let done = done.bind(invitable).bind(thread).execute(&self.pool);
        Ok(done.await?.rows_affected() > 0)
    }

    /// The live private threads under a channel.
    pub async fn private_threads_under(
        &self,
        channel: ChannelId,
    ) -> anyhow::Result<Vec<ChannelId>> {
        Ok(sqlx::query_scalar(
            "SELECT id FROM channels WHERE private_under = ? AND deleted_at IS NULL ORDER BY id",
        )
        .bind(channel)
        .fetch_all(&self.pool)
        .await?)
    }

    /// The members of each of `threads`, whether or not they still see it.
    pub(super) async fn members_of_threads(
        &self,
        threads: &[ChannelId],
    ) -> anyhow::Result<HashMap<ChannelId, HashSet<UserId>>> {
        let mut members: HashMap<ChannelId, HashSet<UserId>> = HashMap::new();
        for chunk in threads.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT channel_id, user_id FROM thread_members \
                 WHERE left_at IS NULL AND channel_id IN (",
            );
            let mut list = query.separated(", ");
            for id in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<(ChannelId, UserId)> =
                query.build_query_as().fetch_all(&self.pool).await?;
            for (thread, user) in rows {
                members.entry(thread).or_default().insert(user);
            }
        }
        Ok(members)
    }

    /// Which of `threads` `user` is a member of.
    pub async fn threads_of_member(
        &self,
        threads: &[ChannelId],
        user: UserId,
    ) -> anyhow::Result<HashSet<ChannelId>> {
        let mut found = HashSet::new();
        for chunk in threads.chunks(MAX_IDS_PER_QUERY - 1) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT channel_id FROM thread_members WHERE left_at IS NULL AND user_id = ",
            );
            query.push_bind(user).push(" AND channel_id IN (");
            let mut list = query.separated(", ");
            for id in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<ChannelId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            found.extend(rows);
        }
        Ok(found)
    }

    /// Every live private thread among `channels`, with the channel it is under.
    pub(super) fn private_among(channels: &[Channel]) -> Vec<(ChannelId, ChannelId)> {
        let private = channels.iter();
        let private = private.filter_map(|one| Some((one.id, one.private_under?)));
        private.collect()
    }
}
