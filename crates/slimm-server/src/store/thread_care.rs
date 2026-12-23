// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in a thread, and threads only channel managers may write in (migration 0329).
//!
//! Neither changes who may see a thread of a message: that stays the matter of the channel it
//! hangs in. A private thread is seen by its members (`private_threads`).

use std::collections::HashSet;

use sqlx::SqliteConnection;

use super::removals::removed;
use super::{MAX_IDS_PER_QUERY, Store, Turn, now_ms};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;

/// Somebody in a thread, and since when.
#[derive(Debug, Clone, Copy, PartialEq, Eq, sqlx::FromRow)]
pub struct ThreadMember {
    pub user_id: UserId,
    pub joined_at: i64,
}

/// What a locked thread takes from everybody who does not manage channels there. A bot approved to
/// manage threads is asked for apart from this, as `locked`.
pub(super) fn lock_deny(held: Permissions, locked: bool) -> Permissions {
    match locked && !held.contains(Permissions::MANAGE_CHANNELS) {
        true => Permissions::SEND_MESSAGES.union(Permissions::ATTACH_FILES),
        false => Permissions::NONE,
    }
}

/// As many as on Discord.
const MAX_MEMBERS_PER_THREAD: i64 = 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Joined {
    New,
    /// By a row of their own; whoever wrote in a thread of a message is in it without one.
    Already,
    Full,
    /// They were put out of the Space in the meantime.
    Gone,
}

/// Whom a message in a thread is for, whether or not they still see it.
pub struct ThreadPeople {
    /// The channel it belongs to, whose notification settings hold for it.
    pub under: ChannelId,
    pub people: HashSet<UserId>,
}

impl Store {
    pub async fn thread_is_locked(&self, thread: ChannelId) -> anyhow::Result<bool> {
        let found: Option<i64> =
            sqlx::query_scalar("SELECT 1 FROM thread_locks WHERE channel_id = ?")
                .bind(thread)
                .fetch_optional(&self.pool)
                .await?;
        Ok(found.is_some())
    }

    pub(super) async fn locked_among(
        &self,
        threads: &[ChannelId],
    ) -> anyhow::Result<HashSet<ChannelId>> {
        let mut locked = HashSet::new();
        for chunk in threads.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT channel_id FROM thread_locks WHERE channel_id IN (",
            );
            let mut list = query.separated(", ");
            for id in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<ChannelId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            locked.extend(rows);
        }
        Ok(locked)
    }

    /// The author of the message the thread hangs off, everybody who wrote in it, one whose
    /// message was deleted since included, and who was asked in, less those who left after that.
    pub async fn thread_members(
        &self,
        thread: ChannelId,
        parent_message: MessageId,
    ) -> anyhow::Result<Vec<ThreadMember>> {
        let rows = sqlx::query_as(
            "SELECT s.user_id AS user_id, MIN(s.first_at) AS joined_at FROM (
                 SELECT m.author_id AS user_id, c.created_at AS first_at, c.created_at AS last_at
                 FROM messages m JOIN channels c ON c.id = ?1
                 WHERE m.id = ?2 AND m.author_id IS NOT NULL
                 UNION ALL
                 SELECT author_id, MIN(created_at), MAX(created_at) FROM messages
                 WHERE channel_id = ?1 AND author_id IS NOT NULL GROUP BY author_id
                 UNION ALL
                 SELECT user_id, joined_at, joined_at FROM thread_members
                 WHERE channel_id = ?1 AND left_at IS NULL
             ) s
             GROUP BY s.user_id
             HAVING MAX(s.last_at) > COALESCE((SELECT t.left_at FROM thread_members t
                 WHERE t.channel_id = ?1 AND t.user_id = s.user_id), -1)
             ORDER BY joined_at, s.user_id",
        );
        let rows = rows.bind(thread).bind(parent_message);
        Ok(rows.fetch_all(&self.pool).await?)
    }

    /// The members of a private thread, which nobody is by writing alone: being one is what
    /// shows it. One who lost sight of the channel above is out of it for as long.
    pub async fn private_thread_members(
        &self,
        thread: ChannelId,
    ) -> anyhow::Result<Vec<ThreadMember>> {
        let rows = sqlx::query_as(
            "SELECT user_id, joined_at FROM thread_members
             WHERE channel_id = ? AND left_at IS NULL ORDER BY joined_at, user_id",
        );
        let mut members: Vec<ThreadMember> = rows.bind(thread).fetch_all(&self.pool).await?;
        let all: Vec<UserId> = members.iter().map(|member| member.user_id).collect();
        let mut seeing: HashSet<UserId> = self
            .viewers_among(thread, &all)
            .await?
            .into_iter()
            .collect();
        // Copied accounts have no rights, and still are who was in it on Discord.
        let copied = sqlx::query_scalar(
            "SELECT m.user_id FROM thread_members m JOIN imported_people p ON p.user_id = m.user_id WHERE m.channel_id = ?",
        );
        let copied: Vec<UserId> = copied.bind(thread).fetch_all(&self.pool).await?;
        seeing.extend(copied);
        members.retain(|member| seeing.contains(&member.user_id));
        Ok(members)
    }

    /// `None` for a channel that is no thread, or whose own channel is gone.
    pub async fn thread_people(&self, thread: ChannelId) -> anyhow::Result<Option<ThreadPeople>> {
        let Some(channel) = self.channel(thread).await? else {
            return Ok(None);
        };
        let private_under = channel.private_under;
        if let Some(parent) = self.parent_of_thread(channel).await? {
            let people = self.thread_participants(thread, parent.parent_message_id);
            return Ok(Some(ThreadPeople {
                under: parent.parent_channel_id,
                people: people.await?,
            }));
        }
        let Some(under) = private_under else {
            return Ok(None);
        };
        let mut members = self.members_of_threads(&[thread]).await?;
        Ok(Some(ThreadPeople {
            under,
            people: members.remove(&thread).unwrap_or_default(),
        }))
    }

    pub async fn join_thread(
        &self,
        Turn { mut tx, .. }: Turn,
        thread: ChannelId,
        user: UserId,
    ) -> anyhow::Result<Joined> {
        let joined = join(&mut tx, thread, user).await?;
        tx.commit().await?;
        Ok(joined)
    }

    /// Lets in as many of `users` as there is room for. Answers who was not in it before.
    pub async fn join_thread_together(
        &self,
        Turn { mut tx, .. }: Turn,
        thread: ChannelId,
        users: &[UserId],
    ) -> anyhow::Result<Vec<UserId>> {
        let mut added = Vec::new();
        for user in users {
            match join(&mut tx, thread, *user).await? {
                Joined::New => added.push(*user),
                Joined::Already | Joined::Gone => {}
                Joined::Full => break,
            }
        }
        tx.commit().await?;
        Ok(added)
    }

    /// Those of `people` who are in the private thread, whether or not they see it now.
    pub async fn in_thread_among(
        &self,
        thread: ChannelId,
        people: &[UserId],
    ) -> anyhow::Result<HashSet<UserId>> {
        let mut inside = HashSet::new();
        for chunk in people.chunks(MAX_IDS_PER_QUERY - 1) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT user_id FROM thread_members WHERE left_at IS NULL AND channel_id = ",
            );
            query.push_bind(thread).push(" AND user_id IN (");
            let mut list = query.separated(", ");
            for user in chunk {
                list.push_bind(*user);
            }
            query.push(")");
            let rows: Vec<UserId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            inside.extend(rows);
        }
        Ok(inside)
    }

    /// Whether they were in it and left or were taken out, and nothing let them in since.
    pub async fn has_left_thread(&self, thread: ChannelId, user: UserId) -> anyhow::Result<bool> {
        let found: Option<i64> = sqlx::query_scalar(
            "SELECT 1 FROM thread_members
             WHERE channel_id = ? AND user_id = ? AND left_at IS NOT NULL",
        )
        .bind(thread)
        .bind(user)
        .fetch_optional(&self.pool)
        .await?;
        Ok(found.is_some())
    }

    pub async fn leave_thread(
        &self,
        Turn { mut tx, .. }: Turn,
        thread: ChannelId,
        user: UserId,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO thread_members (channel_id, user_id, joined_at, left_at)
             VALUES (?1, ?2, ?3, ?3)
             ON CONFLICT(channel_id, user_id) DO UPDATE SET left_at = excluded.left_at",
        )
        .bind(thread)
        .bind(user)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }
}

async fn join(
    conn: &mut SqliteConnection,
    thread: ChannelId,
    user: UserId,
) -> anyhow::Result<Joined> {
    let (members, is_in): (i64, bool) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(MAX(user_id = ?), 0) FROM thread_members
         WHERE channel_id = ? AND left_at IS NULL",
    )
    .bind(user)
    .bind(thread)
    .fetch_one(&mut *conn)
    .await?;
    if removed(conn, user).await? {
        return Ok(Joined::Gone);
    }
    if is_in {
        return Ok(Joined::Already);
    }
    if members >= MAX_MEMBERS_PER_THREAD {
        return Ok(Joined::Full);
    }
    sqlx::query(
        "INSERT INTO thread_members (channel_id, user_id, joined_at) VALUES (?, ?, ?)
         ON CONFLICT(channel_id, user_id) DO UPDATE SET
             joined_at = excluded.joined_at, left_at = NULL",
    )
    .bind(thread)
    .bind(user)
    .bind(now_ms())
    .execute(&mut *conn)
    .await?;
    Ok(Joined::New)
}
