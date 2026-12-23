// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Categories, channels, threads, roles and their rules.
//!
//! Everything goes in under the id its Discord number gives, and an object that is
//! there already is left as it is: what an admin changed since stays changed.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::Rule;
use slimm_discord::permissions::to_slim;
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::claims::{POWERS, account_of};
use super::numbers::{settle_numbers, share_numbers, take_server_number};
use super::{FIRST_LIVE_SEQ, to_column};
use crate::ids::{ChannelId, RoleId};
use crate::store::{Store, now_ms};

#[derive(Debug, Clone, Default)]
pub(crate) struct NewChannelRow {
    pub id: Uuid,
    pub name: String,
    pub kind: &'static str,
    pub topic: Option<String>,
    pub position: i64,
    pub category: Option<Uuid>,
    pub slow_mode: i64,
    pub user_limit: i64,
    pub created_at: i64,
    /// Same rules as its category, so a change there reaches it as on Discord.
    pub synced: bool,
    /// Out of sight until the message it hangs off is copied.
    pub is_thread: bool,
    pub rules: Vec<Rule>,
}

#[derive(Debug, Clone)]
pub(crate) struct NewRole {
    pub snowflake: Snowflake,
    pub name: String,
    pub permissions: i64,
    pub color: Option<i64>,
    pub hoist: bool,
    pub mentionable: bool,
}

/// Where a rule's target lives here: a role, or the account of a person.
pub(super) async fn target(
    conn: &mut SqliteConnection,
    rule: &Rule,
    everyone: (Snowflake, RoleId),
    key: &[u8; 32],
) -> anyhow::Result<(&'static str, Uuid)> {
    Ok(if !rule.is_role {
        ("member", account_of(conn, key, rule.target).await?)
    } else if rule.target == everyone.0 {
        ("role", everyone.1.0)
    } else {
        ("role", rule.target.imported_uuid(Kind::Role, key))
    })
}

async fn write_rules(
    conn: &mut SqliteConnection,
    (table, column): (&str, &str),
    owner: Uuid,
    rules: &[Rule],
    (everyone, key): ((Snowflake, RoleId), &[u8; 32]),
) -> anyhow::Result<()> {
    let sql = format!(
        "INSERT INTO {table} ({column}, target_type, target_id, allow, deny) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT DO NOTHING"
    );
    for rule in rules {
        let (kind, target) = target(conn, rule, everyone, key).await?;
        // A role is given by hand when it has a power anywhere; these two would just have it.
        let is_role = rule.is_role && rule.target != everyone.0;
        let kept = if is_role { !0 } else { !POWERS.bits() };
        let (allow, deny) = (to_slim(rule.allow, 0) & kept, to_slim(rule.deny, 0));
        if allow | deny == 0 {
            continue;
        }
        sqlx::query(sqlx::AssertSqlSafe(sql.as_str()))
            .bind(owner)
            .bind(kind)
            .bind(target)
            .bind(allow)
            .bind(deny)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

/// What a copy wants everyone to be allowed.
pub(crate) struct Everyone {
    pub rights: i64,
    /// The copy whose administrator chose it. Otherwise only a Space nobody uses yet takes them.
    pub chosen_for: Option<Uuid>,
}

/// What became of the roles.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct PlacedRoles {
    pub added: usize,
    pub everyone_changed: bool,
    /// The first copy found people here, so their rights stayed as they are.
    pub everyone_kept: bool,
    /// The Space goes by the server's number now.
    pub renumbered: bool,
}

/// What stays the same for everything a server's channels are made from.
pub(crate) struct Laying<'a> {
    pub key: &'a [u8; 32],
    /// Discord's number of the everyone role, and the one here.
    pub everyone: (Snowflake, RoleId),
    /// What was deleted here before this comes back; what an admin deletes during a copy does not.
    pub since: i64,
}

/// A server can have tens of thousands of threads; nobody's message waits for all of them.
const CHANNELS_AT_ONCE: usize = 50;

impl Store {
    pub(crate) async fn imported_everyone_role(&self) -> anyhow::Result<RoleId> {
        Ok(
            sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
                .fetch_one(&self.pool)
                .await?,
        )
    }

    /// Adds the roles, lowest first, below the Space's own ones, which stay above them, and
    /// settles what everyone may do.
    pub(crate) async fn place_discord_roles(
        &self,
        key: &[u8; 32],
        guild: Snowflake,
        everyone: &Everyone,
        roles: &[NewRole],
    ) -> anyhow::Result<PlacedRoles> {
        let mut tx = self.begin_write().await?;
        let mut placed = set_everyone(&mut tx, guild, everyone).await?;
        let mut new = Vec::new();
        for role in roles {
            let id = role.snowflake.imported_uuid(Kind::Role, key);
            // One that was placed before and is gone was deleted here, and stays so.
            let was_placed: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM roles WHERE id = ?)
                     OR EXISTS (SELECT 1 FROM discord_objects WHERE kind = 'role_here' AND snowflake = ?)",
            )
            .bind(id)
            .bind(to_column(role.snowflake))
            .fetch_one(&mut *tx)
            .await?;
            if !was_placed {
                new.push((id, role));
            }
        }
        if new.is_empty() {
            tx.commit().await?;
            return Ok(placed);
        }
        // They enter at the bottom in their own order, like a new role here.
        sqlx::query("UPDATE roles SET position = position + ? WHERE is_everyone = 0")
            .bind(new.len() as i64)
            .execute(&mut *tx)
            .await?;
        for (n, (id, role)) in new.iter().enumerate() {
            sqlx::query(
                "INSERT INTO roles (id, name, permissions, position, created_at, mentionable, hoist, color)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            )
            .bind(id)
            .bind(&role.name)
            .bind(role.permissions)
            .bind(n as i64 + 1)
            .bind(role.snowflake.unix_ms() as i64)
            .bind(role.mentionable)
            .bind(role.hoist)
            .bind(role.color)
            .execute(&mut *tx)
            .await?;
            sqlx::query(
                "INSERT INTO discord_objects (kind, snowflake, raw) VALUES ('role_here', ?, '{}') ON CONFLICT DO NOTHING",
            )
            .bind(to_column(role.snowflake))
            .execute(&mut *tx)
            .await?;
        }
        let ids: Vec<Uuid> = new.iter().map(|(id, _)| *id).collect();
        settle_numbers(&mut tx, key, Kind::Role, &ids).await?;
        tx.commit().await?;
        placed.added = new.len();
        Ok(placed)
    }

    pub(crate) async fn place_discord_categories(
        &self,
        laying: &Laying<'_>,
        categories: &[NewChannelRow],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let offset: i64 = sqlx::query_scalar(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM channel_categories WHERE deleted_at IS NULL",
        )
        .fetch_one(&mut *tx)
        .await?;
        for category in categories {
            let made = sqlx::query(
                "INSERT INTO channel_categories (id, name, position, created_at) VALUES (?, ?, ?, ?)
                 ON CONFLICT (id) DO UPDATE SET deleted_at = NULL WHERE deleted_at < ?",
            )
            .bind(category.id)
            .bind(&category.name)
            .bind(offset + category.position)
            .bind(category.created_at)
            .bind(laying.since)
            .execute(&mut *tx)
            .await?;
            if made.rows_affected() == 1 {
                let table = ("category_overwrites", "category_id");
                write_rules(
                    &mut tx,
                    table,
                    category.id,
                    &category.rules,
                    (laying.everyone, laying.key),
                )
                .await?;
            }
        }
        let ids: Vec<Uuid> = categories.iter().map(|category| category.id).collect();
        settle_numbers(&mut tx, laying.key, Kind::Channel, &ids).await?;
        tx.commit().await?;
        Ok(())
    }

    /// Makes the channels, each with its history counting down from the first live message.
    pub(crate) async fn place_discord_channels(
        &self,
        laying: &Laying<'_>,
        channels: &[NewChannelRow],
    ) -> anyhow::Result<Vec<ChannelId>> {
        let offset: i64 = sqlx::query_scalar(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM channels
              WHERE deleted_at IS NULL AND kind != 'dm' AND parent_message_id IS NULL",
        )
        .fetch_one(&self.pool)
        .await?;
        let mut made = Vec::new();
        for part in channels.chunks(CHANNELS_AT_ONCE) {
            made.extend(self.place_some_channels(laying, offset, part).await?);
        }
        Ok(made)
    }

    async fn place_some_channels(
        &self,
        laying: &Laying<'_>,
        offset: i64,
        channels: &[NewChannelRow],
    ) -> anyhow::Result<Vec<ChannelId>> {
        let mut tx = self.begin_write().await?;
        let now = now_ms();
        let mut made = Vec::new();
        for channel in channels {
            let deleted_at: Option<i64> =
                sqlx::query_scalar("SELECT deleted_at FROM channels WHERE id = ?")
                    .bind(channel.id)
                    .fetch_optional(&mut *tx)
                    .await?
                    .flatten();
            let done = sqlx::query(
                "INSERT INTO channels (id, name, kind, topic, position, created_at, deleted_at, category_id,
                                       slow_mode_seconds, user_limit, permissions_synced)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                 ON CONFLICT (id) DO UPDATE SET deleted_at = NULL
                     WHERE deleted_at < ? AND (parent_message_id IS NOT NULL OR excluded.deleted_at IS NULL)",
            )
            .bind(channel.id)
            .bind(&channel.name)
            .bind(channel.kind)
            .bind(&channel.topic)
            .bind(if channel.is_thread { 0 } else { offset + channel.position })
            .bind(channel.created_at)
            .bind(channel.is_thread.then_some(now))
            .bind(channel.category)
            .bind(channel.slow_mode)
            .bind(channel.user_limit)
            .bind(channel.synced)
            .bind(laying.since)
            .execute(&mut *tx)
            .await?;
            if done.rows_affected() == 0 {
                continue;
            }
            made.push(ChannelId(channel.id));
            if let Some(at) = deleted_at {
                revive(&mut tx, ChannelId(channel.id), at).await?;
            }
            write_rules(
                &mut tx,
                ("channel_overwrites", "channel_id"),
                channel.id,
                &channel.rules,
                (laying.everyone, laying.key),
            )
            .await?;
            start_counting(&mut tx, ChannelId(channel.id), now).await?;
        }
        let ids = |threads: bool| -> Vec<Uuid> {
            let some = channels.iter().filter(|c| !threads || c.is_thread);
            some.map(|c| c.id)
                .filter(|id| made.contains(&ChannelId(*id)))
                .collect()
        };
        settle_numbers(&mut tx, laying.key, Kind::Channel, &ids(false)).await?;
        share_numbers(&mut tx, laying.key, &ids(true)).await?;
        tx.commit().await?;
        Ok(made)
    }

    /// What was sent about the server itself, kept as it came.
    pub(crate) async fn keep_discord_objects(
        &self,
        kind: &str,
        objects: &[(Snowflake, String)],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for (id, raw) in objects {
            sqlx::query(
                "INSERT INTO discord_objects (kind, snowflake, raw) VALUES (?, ?, ?)
                 ON CONFLICT DO UPDATE SET raw = excluded.raw",
            )
            .bind(kind)
            .bind(to_column(*id))
            .bind(raw)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }
}

/// Everyone takes Discord's rights once: at the first copy into a Space without other people,
/// or because an administrator chose it for this copy.
async fn set_everyone(
    conn: &mut SqliteConnection,
    guild: Snowflake,
    everyone: &Everyone,
) -> anyhow::Result<PlacedRoles> {
    let is_first = take_server_number(conn, guild).await?;
    let is_used: bool = sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM (SELECT 1 FROM users WHERE is_webhook = 0 AND is_bot = 0 AND deleted_at IS NULL LIMIT 2)) > 1",
    )
    .fetch_one(&mut *conn)
    .await?;
    let mut placed = PlacedRoles {
        added: 0,
        everyone_changed: false,
        everyone_kept: false,
        renumbered: is_first,
    };
    // Its steps run more than once, and the administrator may have changed the rights since.
    let is_chosen = match everyone.chosen_for {
        Some(import) => {
            let done = sqlx::query(
                "INSERT INTO discord_objects (kind, snowflake, raw) VALUES ('everyone_here', ?1, json_object('import', ?2))
                 ON CONFLICT DO UPDATE SET raw = excluded.raw WHERE raw != excluded.raw",
            )
            .bind(to_column(guild))
            .bind(import.to_string())
            .execute(&mut *conn)
            .await?;
            done.rows_affected() == 1
        }
        None => false,
    };
    if !is_chosen && (!is_first || is_used) {
        placed.everyone_kept = is_first;
        return Ok(placed);
    }
    let done = sqlx::query(
        "UPDATE roles SET permissions = ?1 WHERE is_everyone = 1 AND permissions != ?1",
    )
    .bind(everyone.rights)
    .execute(&mut *conn)
    .await?;
    placed.everyone_changed = done.rows_affected() == 1;
    Ok(placed)
}

/// A channel an administrator deleted comes back, and so does what went with it. Its threads
/// were not deleted themselves, but what was said in them went as well.
async fn revive(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    deleted_at: i64,
) -> anyhow::Result<()> {
    sqlx::query(
        "UPDATE discord_channels SET revived_at = MIN(COALESCE(revived_at, ?1), ?1),
                state = CASE WHEN state = 'done' THEN 'checking' ELSE state END
          WHERE snowflake = (SELECT snowflake FROM discord_channels WHERE channel_id = ?2)
             OR parent = (SELECT snowflake FROM discord_channels WHERE channel_id = ?2)",
    )
    .bind(deleted_at)
    .bind(channel)
    .execute(conn)
    .await?;
    Ok(())
}

/// A channel's numbers, an age rule that spares what was copied, and up to where it counts
/// as read: the history is news to nobody.
async fn start_counting(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    now: i64,
) -> anyhow::Result<()> {
    sqlx::query(
        "INSERT INTO channel_seq_counters (channel_id, stream, next_seq) VALUES (?1, 'message', ?2), (?1, 'canvas', 1)
         ON CONFLICT DO NOTHING",
    )
    .bind(channel)
    .bind(FIRST_LIVE_SEQ)
    .execute(&mut *conn)
    .await?;
    sqlx::query(
        "INSERT INTO copied_history (channel_id, read_to) VALUES (?, ?) ON CONFLICT DO NOTHING",
    )
    .bind(channel)
    .bind(FIRST_LIVE_SEQ - 1)
    .execute(&mut *conn)
    .await?;
    // Threads as well: until one hangs off its message, no parent lends it a rule.
    sqlx::query(
        "INSERT INTO channel_retention (channel_id, retention_days, updated_at) VALUES (?, 0, ?)
         ON CONFLICT DO NOTHING",
    )
    .bind(channel)
    .bind(now)
    .execute(&mut *conn)
    .await?;
    Ok(())
}
