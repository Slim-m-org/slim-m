// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copied private threads: channels under the one they belong to, seen by their members alone
//! (`store/private_threads.rs`). Members who have no account here are in them with their copied one.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::{from_column, to_column};
use crate::ids::{ChannelId, UserId};
use crate::store::{Store, now_ms};

/// What makes a new channel a private thread.
#[derive(Debug, Clone)]
pub(crate) struct NewPrivate {
    pub under: Uuid,
    pub invitable: bool,
    pub is_locked: bool,
    /// What only bots are shown of it, such as when it was put away.
    pub extras: Option<String>,
}

#[derive(Debug, Clone)]
pub(crate) struct CopiedPrivate {
    pub snowflake: Snowflake,
    pub channel_id: ChannelId,
    pub parent: Snowflake,
    /// Who started it on Discord.
    pub owner: Option<Snowflake>,
}

/// Who came into a private thread and who went out of it.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub(crate) struct Moved {
    pub added: Vec<UserId>,
    pub removed: Vec<UserId>,
}

/// Puts a channel that was just made under the one it belongs to, with which it is deleted.
pub(super) async fn hide(
    conn: &mut SqliteConnection,
    channel: Uuid,
    private: &NewPrivate,
) -> anyhow::Result<()> {
    sqlx::query(
        "UPDATE channels SET (private_under, category_id, position, deleted_at) =
             (SELECT id, category_id, position, deleted_at FROM channels WHERE id = ?2) WHERE id = ?1",
    )
    .bind(channel)
    .bind(private.under)
    .execute(&mut *conn)
    .await?;
    sqlx::query(
        "INSERT INTO private_threads (channel_id, made_by, invitable) VALUES (?, NULL, ?) ON CONFLICT DO NOTHING",
    )
    .bind(channel)
    .bind(private.invitable)
    .execute(&mut *conn)
    .await?;
    if private.is_locked {
        sqlx::query("INSERT INTO thread_locks (channel_id) VALUES (?) ON CONFLICT DO NOTHING")
            .bind(channel)
            .execute(&mut *conn)
            .await?;
    }
    if let Some(extras) = &private.extras {
        sqlx::query(
            "INSERT INTO discord_channel_extras (channel_id, body, created_at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(channel)
        .bind(extras)
        .bind(now_ms())
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

/// The account somebody of Discord has here, their own or the copied one.
async fn known_account(
    conn: &mut SqliteConnection,
    person: Snowflake,
) -> anyhow::Result<Option<UserId>> {
    Ok(sqlx::query_scalar(
        "SELECT user_id FROM discord_people WHERE external_id = CAST(?1 AS TEXT)
         UNION ALL SELECT p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
                    WHERE p.snowflake = ?1 AND u.deleted_at IS NULL LIMIT 1",
    )
    .bind(to_column(person))
    .fetch_optional(conn)
    .await?)
}

/// What a copied person was in goes to the member who claims them. Whether that shows them any.
pub(super) async fn take_threads(
    conn: &mut SqliteConnection,
    imported: UserId,
    member: UserId,
) -> anyhow::Result<bool> {
    let mut found = 0;
    for sql in [
        "INSERT INTO thread_members (channel_id, user_id, joined_at, left_at)
         SELECT channel_id, ?2, joined_at, left_at FROM thread_members WHERE user_id = ?1 ON CONFLICT DO NOTHING",
        "DELETE FROM thread_members WHERE user_id = ?1 AND ?2 IS NOT NULL",
        "UPDATE discord_thread_members SET user_id = ?2 WHERE user_id = ?1",
        "UPDATE private_threads SET made_by = ?2 WHERE made_by = ?1",
    ] {
        let done = sqlx::query(sql).bind(imported).bind(member);
        found += done.execute(&mut *conn).await?.rows_affected();
    }
    Ok(found > 0)
}

impl Store {
    /// Which of `threads` are here, and how many private threads there are in all.
    pub(crate) async fn private_threads_here(
        &self,
        threads: &[Uuid],
    ) -> anyhow::Result<(HashSet<Uuid>, i64)> {
        let all: HashSet<Uuid> = sqlx::query_scalar(
            "SELECT id FROM channels WHERE private_under IS NOT NULL AND deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?
        .into_iter()
        .collect();
        let here = threads.iter().filter(|id| all.contains(id)).copied();
        Ok((here.collect(), all.len() as i64))
    }

    /// How many private threads there are that came from this server, and how many others.
    pub(crate) async fn count_private_threads(
        &self,
        guild: Option<i64>,
    ) -> anyhow::Result<(i64, i64)> {
        let (all, copied): (i64, i64) = sqlx::query_as(
            "SELECT COUNT(*), COUNT(d.channel_id) FROM channels c
               LEFT JOIN (SELECT channel_id FROM discord_channels WHERE guild_id = ? AND kind = 12) d ON d.channel_id = c.id
              WHERE c.private_under IS NOT NULL AND c.deleted_at IS NULL",
        )
        .bind(guild)
        .fetch_one(&self.pool)
        .await?;
        Ok((copied, all - copied))
    }

    pub(crate) async fn copied_private_threads(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<CopiedPrivate>> {
        let rows: Vec<(i64, ChannelId, i64, Option<String>)> = sqlx::query_as(
            "SELECT d.snowflake, d.channel_id, d.parent, json_extract(d.raw, '$.owner_id')
               FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.guild_id = ? AND d.kind = 12 AND d.parent IS NOT NULL AND d.state NOT IN ('gone', 'skipped')
                AND c.deleted_at IS NULL",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        let threads = rows.map(|(snowflake, channel_id, parent, owner)| CopiedPrivate {
            snowflake: from_column(snowflake),
            channel_id,
            parent: from_column(parent),
            owner: owner.and_then(|id| Snowflake::parse(&id)),
        });
        Ok(threads.collect())
    }

    /// Whether a channel has threads on Discord that stay there.
    pub(crate) async fn leaves_threads_out(&self, channel: Snowflake) -> anyhow::Result<bool> {
        let sql = "SELECT EXISTS (SELECT 1 FROM discord_channels WHERE parent = ? AND kind = 12 AND state = 'skipped')";
        Ok(sqlx::query_scalar(sql)
            .bind(to_column(channel))
            .fetch_one(&self.pool)
            .await?)
    }

    /// Whether an earlier look at this thread let somebody in.
    pub(crate) async fn has_discord_thread_members(
        &self,
        thread: Snowflake,
    ) -> anyhow::Result<bool> {
        let sql = "SELECT EXISTS (SELECT 1 FROM discord_thread_members WHERE thread = ?)";
        Ok(sqlx::query_scalar(sql)
            .bind(to_column(thread))
            .fetch_one(&self.pool)
            .await?)
    }

    /// Those with an account of their own who are in the thread on Discord now or were before.
    pub(crate) async fn members_a_thread_concerns(
        &self,
        thread: Snowflake,
        people: &[(Snowflake, i64)],
    ) -> anyhow::Result<Vec<UserId>> {
        let people: Vec<String> = people.iter().map(|(id, _)| id.0.to_string()).collect();
        Ok(sqlx::query_scalar(
            "SELECT user_id FROM discord_people WHERE external_id IN (SELECT value FROM json_each(?1))
             UNION SELECT m.user_id FROM discord_thread_members m JOIN users u ON u.id = m.user_id
                    WHERE m.thread = ?2 AND u.is_webhook = 0",
        )
        .bind(serde_json::to_string(&people)?)
        .bind(to_column(thread))
        .fetch_all(&self.pool)
        .await?)
    }

    /// Lets in who is in the thread on Discord, each with the time they came in, and takes out who
    /// is not any more. Somebody who was taken out here stays out.
    pub(crate) async fn follow_discord_thread(
        &self,
        thread: &CopiedPrivate,
        people: &[(Snowflake, i64)],
    ) -> anyhow::Result<Moved> {
        let mut tx = self.begin_write().await?;
        let mut there: HashMap<i64, (UserId, i64)> = HashMap::new();
        for (person, joined) in people {
            if let Some(user) = known_account(&mut tx, *person).await? {
                there.insert(to_column(*person), (user, *joined));
            }
        }
        let before: Vec<(i64, UserId)> =
            sqlx::query_as("SELECT person, user_id FROM discord_thread_members WHERE thread = ?")
                .bind(to_column(thread.snowflake))
                .fetch_all(&mut *tx)
                .await?;
        let mut moved = Moved::default();
        for (person, user) in before {
            // Also when the number belongs to another account now: that one is let in instead.
            if there.get(&person).is_some_and(|(now, _)| *now == user) {
                there.remove(&person);
                continue;
            }
            sqlx::query("DELETE FROM discord_thread_members WHERE thread = ? AND person = ?")
                .bind(to_column(thread.snowflake))
                .bind(person)
                .execute(&mut *tx)
                .await?;
            let out = sqlx::query(
                "DELETE FROM thread_members WHERE channel_id = ? AND user_id = ? AND left_at IS NULL",
            )
            .bind(thread.channel_id)
            .bind(user)
            .execute(&mut *tx)
            .await?;
            if out.rows_affected() == 1 {
                moved.removed.push(user);
            }
        }
        for (person, (user, joined)) in there {
            sqlx::query(
                "INSERT INTO discord_thread_members (thread, person, user_id) VALUES (?, ?, ?)",
            )
            .bind(to_column(thread.snowflake))
            .bind(person)
            .bind(user)
            .execute(&mut *tx)
            .await?;
            let come = sqlx::query(
                "INSERT INTO thread_members (channel_id, user_id, joined_at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
            )
            .bind(thread.channel_id)
            .bind(user)
            .bind(joined)
            .execute(&mut *tx)
            .await?;
            if come.rows_affected() == 1 {
                moved.added.push(user);
            }
        }
        if let Some(owner) = thread.owner
            && let Some(user) = known_account(&mut tx, owner).await?
        {
            sqlx::query(
                "UPDATE private_threads SET made_by = ? WHERE channel_id = ? AND made_by IS NULL",
            )
            .bind(user)
            .bind(thread.channel_id)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(moved)
    }
}
