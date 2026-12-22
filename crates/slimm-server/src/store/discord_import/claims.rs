// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A member who linked their Discord account is the person the copied messages are from.

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{AssertSqlSafe, SqliteConnection};
use uuid::Uuid;

use super::to_column;
use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::{Store, now_ms};

/// Rights over other people or over the Space. An admin gives these by hand: whoever took
/// over a Discord account must not find the keys to a Space in it.
const POWERS: Permissions = Permissions::ADMINISTRATOR
    .union(Permissions::MANAGE_MESSAGES)
    .union(Permissions::MANAGE_CHANNELS)
    .union(Permissions::MANAGE_ROLES)
    .union(Permissions::MANAGE_SERVER)
    .union(Permissions::MANAGE_CANVAS)
    .union(Permissions::KICK_MEMBERS)
    .union(Permissions::BAN_MEMBERS)
    .union(Permissions::MOVE_MEMBERS)
    .union(Permissions::VIEW_MODERATION_HISTORY)
    .union(Permissions::VIEW_TRANSCRIPTS);

/// What changed hands.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Claim {
    pub roles: Vec<RoleId>,
    /// Roles they had on Discord that an admin has to give.
    pub held_back: Vec<String>,
}

type Known = (UserId, String, Option<String>, bool, bool);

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
        let known: Option<Known> = sqlx::query_as(
            "SELECT p.user_id, p.roles, p.nickname, p.is_banned != 0, p.is_bot OR p.is_webhook
               FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE p.snowflake = ? AND u.is_webhook = 1 AND u.deleted_at IS NULL",
        )
        .bind(to_column(id))
        .fetch_optional(&mut *tx)
        .await?;
        let Some((imported, roles, nickname, false, false)) = known else {
            return Ok(None);
        };
        let roles: Vec<u64> = serde_json::from_str(&roles)?;
        let claim = give_roles(&mut tx, &key, member, &roles).await?;
        if let Some(nickname) = nickname {
            sqlx::query("INSERT INTO member_nicknames (user_id, nickname, set_at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING")
                .bind(member)
                .bind(nickname)
                .bind(now_ms())
                .execute(&mut *tx)
                .await?;
        }
        move_rules(&mut tx, imported, member).await?;
        // A block or a note is about the person, whichever account they use.
        for sql in [
            "INSERT INTO user_blocks (blocker_id, blocked_id, created_at)
             SELECT blocker_id, ?2, created_at FROM user_blocks WHERE blocked_id = ?1 AND blocker_id != ?2 ON CONFLICT DO NOTHING",
            "INSERT INTO user_notes (author_id, subject_id, body, created_at, updated_at)
             SELECT author_id, ?2, body, created_at, updated_at FROM user_notes WHERE subject_id = ?1 ON CONFLICT DO NOTHING",
        ] {
            sqlx::query(sql).bind(imported).bind(member).execute(&mut *tx).await?;
        }
        for sql in [
            "DELETE FROM discord_id_overrides WHERE kind = 4 AND (id = ?1 OR snowflake = ?2)",
            "INSERT INTO discord_id_overrides (kind, snowflake, id) VALUES (4, ?2, ?1)",
        ] {
            sqlx::query(sql)
                .bind(member)
                .bind(to_column(id))
                .execute(&mut *tx)
                .await?;
        }
        sqlx::query("DELETE FROM imported_people WHERE user_id = ?")
            .bind(imported)
            .execute(&mut *tx)
            .await?;
        sqlx::query("INSERT INTO imported_people_claims (imported_id, user_id, created_at) VALUES (?, ?, ?)")
            .bind(imported)
            .bind(member)
            .bind(now_ms())
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(Some(claim))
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

async fn give_roles(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    member: UserId,
    roles: &[u64],
) -> anyhow::Result<Claim> {
    let mut claim = Claim::default();
    for role in roles {
        let role = RoleId(Snowflake(*role).imported_uuid(Kind::Role, key));
        let known: Option<(String, i64)> = sqlx::query_as(
            "SELECT name, permissions FROM roles WHERE id = ? AND is_everyone = 0 AND managed_bot_id IS NULL",
        )
        .bind(role)
        .fetch_optional(&mut *conn)
        .await?;
        let Some((name, permissions)) = known else {
            continue;
        };
        if permissions & POWERS.bits() != 0 {
            claim.held_back.push(name);
            continue;
        }
        let given = sqlx::query(
            "INSERT INTO member_roles (user_id, role_id) VALUES (?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(member)
        .bind(role)
        .execute(&mut *conn)
        .await?;
        if given.rows_affected() == 1 {
            claim.roles.push(role);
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
    for (table, column) in [
        ("channel_overwrites", "channel_id"),
        ("category_overwrites", "category_id"),
    ] {
        let copy = format!(
            "INSERT INTO {table} ({column}, target_type, target_id, allow, deny)
             SELECT {column}, 'member', ?2, allow & ~?3, deny FROM {table}
              WHERE target_type = 'member' AND target_id = ?1 AND (allow & ~?3 | deny) != 0
             ON CONFLICT DO NOTHING"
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
        "SELECT user_id FROM linked_accounts WHERE provider = 'discord' AND external_id = CAST(?1 AS TEXT)
         UNION ALL SELECT user_id FROM imported_people WHERE snowflake = ?1 LIMIT 1",
    )
    .bind(to_column(id))
    .fetch_optional(&mut *conn)
    .await?;
    Ok(known.unwrap_or_else(|| id.imported_uuid(Kind::User, key)))
}
