// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's managed role, looked up by bot id, and the shared Bots role. Split out of `roles.rs` when
//! that file reached the 500-line ceiling. See
//! `docs/decisions/0028-bot-accounts.md`.

use sqlx::SqliteConnection;

use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;

use super::super::Store;
use super::Role;
use super::role_reorder::{BOTTOM_POSITION, open_bottom_slot};

/// Makes a bot's own role grant exactly `permissions`: created, changed, or removed at none.
/// The role it holds now, and the audit line saying what changed.
pub(in crate::store) async fn set_managed_role(
    conn: &mut SqliteConnection,
    bot_user_id: UserId,
    name: &str,
    permissions: Permissions,
    now: i64,
) -> sqlx::Result<(Option<RoleId>, String)> {
    let existing = sqlx::query_scalar!(
        r#"SELECT id AS "id!: RoleId" FROM roles WHERE managed_bot_id = ?"#,
        bot_user_id
    )
    .fetch_optional(&mut *conn)
    .await?;
    let bits = permissions.bits();
    Ok(match (existing, permissions == Permissions::NONE) {
        (Some(role_id), false) => {
            sqlx::query!(
                "UPDATE roles SET permissions = ? WHERE id = ?",
                bits,
                role_id
            )
            .execute(&mut *conn)
            .await?;
            (
                Some(role_id),
                format!("role {role_id} permissions now {bits}"),
            )
        }
        (Some(role_id), true) => {
            delete_managed_role(conn, role_id).await?;
            (None, format!("role {role_id} removed, permissions now 0"))
        }
        (None, false) => {
            let role_id = insert_managed_role(conn, bot_user_id, name, permissions, now).await?;
            (
                Some(role_id),
                format!("role {role_id} created with permissions {bits}"),
            )
        }
        (None, true) => (None, "permissions still 0".to_owned()),
    })
}

impl Store {
    /// The role minted for this bot, if it still has one.
    pub async fn role_for_bot(&self, bot_user_id: UserId) -> anyhow::Result<Option<Role>> {
        let row = sqlx::query_as!(
            Role,
            r#"SELECT id AS "id!: RoleId", name AS "name!",
                      permissions AS "permissions!: Permissions",
                      is_everyone AS "is_everyone!: bool",
                      mentionable AS "mentionable!: bool", created_at AS "created_at!",
                      managed_bot_id AS "managed_bot_id: UserId",
                      is_bots_role AS "is_bots_role!: bool",
                      position AS "position!: i64", hoist AS "hoist!: bool", color, color_rgb
               FROM roles WHERE managed_bot_id = ?"#,
            bot_user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row)
    }
}

/// The role every bot holds, made on first use so a deployment without bots has none.
pub(in crate::store) async fn ensure_bots_role(
    conn: &mut SqliteConnection,
    now: i64,
) -> sqlx::Result<RoleId> {
    let existing =
        sqlx::query_scalar!(r#"SELECT id AS "id!: RoleId" FROM roles WHERE is_bots_role = 1"#)
            .fetch_optional(&mut *conn)
            .await?;
    if let Some(id) = existing {
        return Ok(id);
    }
    let id = RoleId::generate();
    open_bottom_slot(&mut *conn).await?;
    sqlx::query!(
        "INSERT INTO roles (id, name, permissions, is_everyone, position, created_at, is_bots_role)
         VALUES (?, 'Bots', 0, 0, ?, ?, 1)",
        id,
        BOTTOM_POSITION,
        now
    )
    .execute(&mut *conn)
    .await?;
    Ok(id)
}

/// Mints a bot's own role and assigns it; only a bot holding permissions has one.
pub(in crate::store) async fn insert_managed_role(
    conn: &mut SqliteConnection,
    bot_user_id: UserId,
    name: &str,
    permissions: Permissions,
    now: i64,
) -> sqlx::Result<RoleId> {
    let role_id = RoleId::generate();
    let bits = permissions.bits();
    open_bottom_slot(&mut *conn).await?;
    sqlx::query!(
        "INSERT INTO roles (id, name, permissions, is_everyone, position, created_at, managed_bot_id)
         VALUES (?, ?, ?, 0, ?, ?, ?)",
        role_id,
        name,
        bits,
        BOTTOM_POSITION,
        now,
        bot_user_id
    )
    .execute(&mut *conn)
    .await?;
    assign_to_bot(conn, bot_user_id, role_id).await?;
    Ok(role_id)
}

pub(in crate::store) async fn assign_to_bot(
    conn: &mut SqliteConnection,
    bot_user_id: UserId,
    role_id: RoleId,
) -> sqlx::Result<()> {
    sqlx::query!(
        "INSERT OR IGNORE INTO member_roles (user_id, role_id) VALUES (?, ?)",
        bot_user_id,
        role_id
    )
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// Removes a bot's own role with its assignment and any overwrites aimed at it, first copying
/// each deny they carried onto its holders, so losing the role never opens a channel it kept shut.
pub(in crate::store) async fn delete_managed_role(
    conn: &mut SqliteConnection,
    role_id: RoleId,
) -> sqlx::Result<()> {
    keep_denies_for_holders(conn, role_id).await?;
    sqlx::query!(
        "DELETE FROM channel_overwrites WHERE target_type = 'role' AND target_id = ?",
        role_id
    )
    .execute(&mut *conn)
    .await?;
    sqlx::query!(
        "DELETE FROM category_overwrites WHERE target_type = 'role' AND target_id = ?",
        role_id
    )
    .execute(&mut *conn)
    .await?;
    sqlx::query!("DELETE FROM member_roles WHERE role_id = ?", role_id)
        .execute(&mut *conn)
        .await?;
    sqlx::query!("DELETE FROM roles WHERE id = ?", role_id)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

/// Adds a role's channel and category deny bits to a member overwrite for each holder, less what
/// that member's own overwrite allows, which already beat the role's deny.
async fn keep_denies_for_holders(conn: &mut SqliteConnection, role_id: RoleId) -> sqlx::Result<()> {
    sqlx::query!(
        "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
         SELECT o.channel_id, 'member', mr.user_id, 0, o.deny
         FROM channel_overwrites o JOIN member_roles mr ON mr.role_id = o.target_id
         WHERE o.target_type = 'role' AND o.target_id = ? AND o.deny != 0
         ON CONFLICT (channel_id, target_type, target_id)
         DO UPDATE SET deny = deny | (excluded.deny & ~allow)",
        role_id
    )
    .execute(&mut *conn)
    .await?;
    sqlx::query!(
        "INSERT INTO category_overwrites (category_id, target_type, target_id, allow, deny)
         SELECT o.category_id, 'member', mr.user_id, 0, o.deny
         FROM category_overwrites o JOIN member_roles mr ON mr.role_id = o.target_id
         WHERE o.target_type = 'role' AND o.target_id = ? AND o.deny != 0
         ON CONFLICT (category_id, target_type, target_id)
         DO UPDATE SET deny = deny | (excluded.deny & ~allow)",
        role_id
    )
    .execute(&mut *conn)
    .await?;
    Ok(())
}

impl Store {
    /// Whether this id is a live bot with a token record; a module principal has none and a
    /// connector principal is managed from the Dock.
    pub async fn is_bot_account(&self, user_id: UserId) -> anyhow::Result<bool> {
        let row = sqlx::query_scalar!(
            r#"SELECT 1 AS "one!: i64" FROM users u
               WHERE u.id = ? AND u.is_bot = 1 AND u.deleted_at IS NULL
                 AND u.connector_principal = 0
                 AND EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = u.id)"#,
            user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.is_some())
    }
}
