// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A member who linked their Discord account is the person the copied messages are from.

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{AssertSqlSafe, SqliteConnection};
use uuid::Uuid;

use super::blocks::blocked_among;
use super::claim_requests::end_requests;
use super::claim_rules::may_take_over;
use super::numbers::take_person_number;
use super::privates::take_threads;
use super::rules::{OF_CATEGORIES, OF_CHANNELS, keep_out_by_waiting_roles};
use super::to_column;
use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::{Store, now_ms};

/// Rights over other people or over the Space, and to call everyone at once. An admin gives these by hand: whoever took
/// over a Discord account must not find the keys to a Space in it.
pub(crate) const POWERS: Permissions = Permissions::ADMINISTRATOR
    .union(Permissions::MANAGE_MESSAGES)
    .union(Permissions::MANAGE_CHANNELS)
    .union(Permissions::MANAGE_ROLES)
    .union(Permissions::MANAGE_SERVER)
    .union(Permissions::MANAGE_CANVAS)
    .union(Permissions::KICK_MEMBERS)
    .union(Permissions::BAN_MEMBERS)
    .union(Permissions::MOVE_MEMBERS)
    .union(Permissions::MENTION_EVERYONE)
    .union(Permissions::VIEW_MODERATION_HISTORY)
    .union(Permissions::VIEW_TRANSCRIPTS);

/// What changed hands.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Claim {
    pub roles: Vec<RoleId>,
    /// Roles they had on Discord that an admin has to give, and their names.
    pub held_back: Vec<(RoleId, String)>,
    /// The role of everyone, when they are in private threads now: its change makes a client look again.
    pub sees_more: Option<RoleId>,
    /// Bots know the member by another number now.
    pub renumbered: bool,
}

type Known = (UserId, String, Option<String>, bool, bool);

/// A member, and the roles of theirs that wait for an administrator.
pub(crate) type HeldBack = (UserId, Vec<RoleId>);

impl Store {
    /// Makes `member` the person behind a Discord id. `None` when nobody of that id was copied
    /// or they may not be claimed; the link itself is not touched by that.
    pub(crate) async fn claim_discord_person(
        &self,
        member: UserId,
        id: Snowflake,
    ) -> anyhow::Result<Option<Claim>> {
        let key = self.discord_key().await?;
        let mut tx = self.begin_write().await?;
        let claim = claim_person(&mut tx, &key, (member, id)).await?;
        tx.commit().await?;
        Ok(claim)
    }

    /// Roles that members had on Discord and only an administrator gives, as long as they are missing.
    pub(crate) async fn held_back_discord_roles(&self) -> anyhow::Result<Vec<HeldBack>> {
        let rows: Vec<(UserId, String)> = sqlx::query_as(
            "SELECT m.user_id, m.held_back FROM discord_members m JOIN users u ON u.id = m.user_id
              WHERE m.held_back != '[]' AND u.deleted_at IS NULL ORDER BY m.user_id",
        )
        .fetch_all(&self.pool)
        .await?;
        let mut waiting = Vec::new();
        for (member, roles) in rows {
            let mut missing = Vec::new();
            for role in serde_json::from_str::<Vec<Uuid>>(&roles)? {
                let is_missing: bool = sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM roles WHERE id = ?1)
                        AND NOT EXISTS (SELECT 1 FROM member_roles WHERE role_id = ?1 AND user_id = ?2)",
                )
                .bind(role)
                .bind(member)
                .fetch_one(&self.pool)
                .await?;
                if is_missing {
                    missing.push(RoleId(role));
                }
            }
            if !missing.is_empty() {
                waiting.push((member, missing));
            }
        }
        Ok(waiting)
    }

    /// Moves what claimed accounts wrote, in short steps so that others can write in between.
    /// Run again it finds what a restart or a running copy left behind.
    pub(crate) async fn move_claimed_messages(&self) -> anyhow::Result<u64> {
        let claims: Vec<(UserId, UserId)> =
            sqlx::query_as("SELECT imported_id, user_id FROM imported_people_claims")
                .fetch_all(&self.pool)
                .await?;
        let mut moved = 0;
        for (imported, member) in claims {
            // Whoever took the link back may not be that person at all.
            if !is_still_linked(&mut *self.pool.acquire().await?, imported.0, member.0).await? {
                continue;
            }
            for sql in [
                "UPDATE messages SET author_id = ?2 WHERE id IN (SELECT id FROM messages WHERE author_id = ?1 LIMIT 500)",
                "UPDATE polls SET created_by = ?2 WHERE message_id IN (SELECT message_id FROM polls WHERE created_by = ?1 LIMIT 500)",
                "UPDATE message_forwards SET origin_author_id = ?2 WHERE message_id IN
                   (SELECT message_id FROM message_forwards WHERE origin_author_id = ?1 LIMIT 500)",
            ] {
                loop {
                    let mut tx = self.begin_write().await?;
                    let done = sqlx::query(sql)
                        .bind(imported)
                        .bind(member)
                        .execute(&mut *tx)
                        .await?
                        .rows_affected();
                    tx.commit().await?;
                    moved += done;
                    if done < 500 {
                        break;
                    }
                }
            }
        }
        Ok(moved)
    }
}

/// Gives `member` everything of a copied person. `None` and nothing written when there is
/// nobody to claim.
pub(crate) async fn claim_person(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    (member, id): (UserId, Snowflake),
) -> anyhow::Result<Option<Claim>> {
    let known: Option<Known> = sqlx::query_as(
        "SELECT p.user_id, p.roles, p.nickname, p.is_bot OR p.is_webhook, p.origin = 'discord'
           FROM imported_people p JOIN users u ON u.id = p.user_id
          WHERE p.snowflake = ? AND u.is_webhook = 1 AND u.deleted_at IS NULL",
    )
    .bind(to_column(id))
    .fetch_optional(&mut *conn)
    .await?;
    let Some((imported, roles, nickname, false, has_number)) = known else {
        return Ok(None);
    };
    if !may_take_over(conn, member, id).await? {
        return Ok(None);
    }
    // Erased, but the sweep has not come by yet.
    if !blocked_among(conn, key, [id].into_iter()).await?.is_empty() {
        return Ok(None);
    }
    let roles: Vec<u64> = serde_json::from_str(&roles)?;
    let mut claim = welcome(conn, key, (member, id), (&roles, nickname.as_deref())).await?;
    move_rules(conn, imported, member).await?;
    if take_threads(conn, imported, member).await? {
        let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1");
        claim.sees_more = everyone.fetch_optional(&mut *conn).await?;
    }
    keep_out_by_waiting_roles(conn, Some(member), None).await?;
    // A block or a note is about the person, whichever account they use.
    for sql in [
        "INSERT INTO user_blocks (blocker_id, blocked_id, created_at)
         SELECT blocker_id, ?2, created_at FROM user_blocks WHERE blocked_id = ?1 AND blocker_id != ?2 ON CONFLICT DO NOTHING",
        "INSERT INTO user_notes (author_id, subject_id, body, created_at, updated_at)
         SELECT author_id, ?2, body, created_at, updated_at FROM user_notes WHERE subject_id = ?1 ON CONFLICT DO NOTHING",
    ] {
        sqlx::query(sql).bind(imported).bind(member).execute(&mut *conn).await?;
    }
    // Bots written for Discord know people by the numbers they have there, and Slack gives none.
    claim.renumbered = has_number && take_person_number(conn, (id, imported.0), member).await?;
    end_requests(conn, imported, Some(member)).await?;
    sqlx::query("DELETE FROM imported_people WHERE user_id = ?")
        .bind(imported)
        .execute(&mut *conn)
        .await?;
    // Counted now, because the messages move a few at a time and are the member's own afterwards.
    sqlx::query(
        "INSERT INTO imported_people_claims (imported_id, user_id, created_at, messages)
         VALUES (?1, ?2, ?3, (SELECT COUNT(*) FROM messages WHERE author_id = ?1 AND deleted_at IS NULL))
         ON CONFLICT DO UPDATE SET created_at = excluded.created_at,
             messages = excluded.messages + CASE WHEN user_id = excluded.user_id THEN COALESCE(messages, 0) ELSE 0 END,
             user_id = excluded.user_id",
    )
    .bind(imported)
    .bind(member)
    .bind(now_ms())
    .execute(&mut *conn)
    .await?;
    Ok(Some(claim))
}

/// Whether a member who claimed a copied account is still that person: they linked their
/// Discord account, or an administrator vouched for them.
pub(crate) async fn is_still_linked(
    conn: &mut SqliteConnection,
    imported: Uuid,
    member: Uuid,
) -> anyhow::Result<bool> {
    let Some(number) = Snowflake::from_uuid(imported) else {
        return Ok(false);
    };
    Ok(sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM discord_people WHERE user_id = ? AND external_id = CAST(? AS TEXT))",
    )
    .bind(member)
    .bind(to_column(number))
    .fetch_one(conn)
    .await?)
}

/// Gives a member the nickname and the roles they had on Discord, the first time they are
/// known to be somebody from there. What is taken from them later stays taken.
pub(super) async fn welcome(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    (member, id): (UserId, Snowflake),
    (roles, nickname): (&[u64], Option<&str>),
) -> anyhow::Result<Claim> {
    let is_welcome: bool = sqlx::query_scalar(
        "SELECT NOT EXISTS (SELECT 1 FROM discord_members WHERE snowflake = ? AND user_id = ?)",
    )
    .bind(to_column(id))
    .bind(member)
    .fetch_one(&mut *conn)
    .await?;
    if !is_welcome {
        return Ok(Claim::default());
    }
    let claim = give_roles(conn, key, member, roles).await?;
    if let Some(nickname) = nickname {
        sqlx::query("INSERT INTO member_nicknames (user_id, nickname, set_at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING")
            .bind(member)
            .bind(nickname)
            .bind(now_ms())
            .execute(&mut *conn)
            .await?;
    }
    let held_back: Vec<Uuid> = claim.held_back.iter().map(|(role, _)| role.0).collect();
    sqlx::query(
        "INSERT INTO discord_members (snowflake, user_id, held_back) VALUES (?, ?, ?)
         ON CONFLICT DO UPDATE SET user_id = excluded.user_id, held_back = excluded.held_back",
    )
    .bind(to_column(id))
    .bind(member)
    .bind(serde_json::to_string(&held_back)?)
    .execute(conn)
    .await?;
    Ok(claim)
}

/// A copied role that somebody can be given.
pub(super) struct Given {
    id: RoleId,
    name: String,
    pub position: i64,
    /// Over other people or the Space, by itself or in some channel.
    pub has_power: bool,
}

pub(super) async fn given_role(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    role: u64,
) -> anyhow::Result<Option<Given>> {
    let id = RoleId(Snowflake(role).imported_uuid(Kind::Role, key));
    // A right that a channel or category gives a role is as much of a power as its own.
    let known: Option<(String, i64, bool)> = sqlx::query_as(
        "SELECT name, position, permissions & ?2 != 0
             OR EXISTS (SELECT 1 FROM channel_overwrites WHERE target_type = 'role' AND target_id = ?1 AND allow & ?2 != 0)
             OR EXISTS (SELECT 1 FROM category_overwrites WHERE target_type = 'role' AND target_id = ?1 AND allow & ?2 != 0)
           FROM roles WHERE id = ?1 AND is_everyone = 0 AND managed_bot_id IS NULL",
    )
    .bind(id)
    .bind(POWERS.bits())
    .fetch_optional(conn)
    .await?;
    Ok(known.map(|(name, position, has_power)| Given {
        id,
        name,
        position,
        has_power,
    }))
}

async fn give_roles(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    member: UserId,
    roles: &[u64],
) -> anyhow::Result<Claim> {
    let mut claim = Claim::default();
    for role in roles {
        let Some(role) = given_role(conn, key, *role).await? else {
            continue;
        };
        if role.has_power {
            claim.held_back.push((role.id, role.name));
            continue;
        }
        let given = sqlx::query(
            "INSERT INTO member_roles (user_id, role_id) VALUES (?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(member)
        .bind(role.id)
        .execute(&mut *conn)
        .await?;
        if given.rows_affected() == 1 {
            claim.roles.push(role.id);
        }
    }
    Ok(claim)
}

/// A channel's exceptions for one person, without the powers.
async fn move_rules(
    conn: &mut SqliteConnection,
    imported: UserId,
    member: UserId,
) -> anyhow::Result<()> {
    for (table, column) in [OF_CHANNELS, OF_CATEGORIES] {
        let copy = format!(
            "INSERT INTO {table} ({column}, target_type, target_id, allow, deny)
             SELECT {column}, 'member', ?2, allow & ~?3, deny FROM {table}
              WHERE target_type = 'member' AND target_id = ?1 AND (allow & ~?3 | deny) != 0
             ON CONFLICT DO UPDATE SET deny = deny | (excluded.deny & ~allow)"
        );
        sqlx::query(AssertSqlSafe(copy))
            .bind(imported)
            .bind(member)
            .bind(POWERS.bits())
            .execute(&mut *conn)
            .await?;
        let clear = format!("DELETE FROM {table} WHERE target_type = 'member' AND target_id = ?");
        sqlx::query(AssertSqlSafe(clear))
            .bind(imported)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

/// The account a person's rules and messages belong to: their own once they are here.
pub(super) async fn account_of(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    id: Snowflake,
) -> anyhow::Result<Uuid> {
    let known: Option<Uuid> = sqlx::query_scalar(
        "SELECT user_id FROM discord_people WHERE external_id = CAST(?1 AS TEXT)
         UNION ALL SELECT user_id FROM imported_people WHERE snowflake = ?1 LIMIT 1",
    )
    .bind(to_column(id))
    .fetch_optional(&mut *conn)
    .await?;
    Ok(known.unwrap_or_else(|| id.imported_uuid(Kind::User, key)))
}
