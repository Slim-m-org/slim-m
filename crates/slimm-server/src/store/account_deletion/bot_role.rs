// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's own role is named after the bot, so it goes with the account: removed when nobody
//! else holds it, renamed when somebody does. A name somebody typed for it is theirs and stays.

use sqlx::{Sqlite, Transaction};

use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::Role;
use crate::store::roles::role_bots::delete_managed_role;

const DELETED_BOT_ROLE_NAME: &str = "Bot";

/// The role as it was, and as it is now unless it was removed.
pub type RetiredRole = (Role, Option<Role>);

pub(super) async fn retire_bot_role(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> Result<Option<RetiredRole>, sqlx::Error> {
    let Some(role) = sqlx::query_as!(
        Role,
        r#"SELECT id AS "id!: RoleId", name AS "name!",
                  permissions AS "permissions!: Permissions",
                  is_everyone AS "is_everyone!: bool",
                  mentionable AS "mentionable!: bool", created_at AS "created_at!",
                  managed_bot_id AS "managed_bot_id: UserId",
                  is_bots_role AS "is_bots_role!: bool",
                  position AS "position!: i64", hoist AS "hoist!: bool", color, color_rgb
           FROM roles WHERE managed_bot_id = ?"#,
        user_id
    )
    .fetch_optional(&mut **tx)
    .await?
    else {
        return Ok(None);
    };
    let holders = sqlx::query_scalar!(
        r#"SELECT COUNT(*) AS "holders!: i64" FROM member_roles
           WHERE role_id = ? AND user_id != ?"#,
        role.id,
        user_id
    )
    .fetch_one(&mut **tx)
    .await?;
    if holders == 0 {
        delete_managed_role(tx, role.id).await?;
        return Ok(Some((role, None)));
    }
    let name = if was_typed(tx, &role).await? {
        role.name.clone()
    } else {
        DELETED_BOT_ROLE_NAME.to_owned()
    };
    sqlx::query!(
        "UPDATE roles SET name = ?, managed_bot_id = NULL WHERE id = ?",
        name,
        role.id
    )
    .execute(&mut **tx)
    .await?;
    let now = Role {
        name,
        managed_bot_id: None,
        ..role.clone()
    };
    Ok(Some((role, Some(now))))
}

/// Whether the role's name is one somebody sent, by the admin log, rather than the bot's: the
/// rule of migration 0249.
async fn was_typed(tx: &mut Transaction<'_, Sqlite>, role: &Role) -> Result<bool, sqlx::Error> {
    let target = role.id.to_string();
    let lines = sqlx::query_scalar!(
        r#"SELECT COUNT(*) AS "lines!: i64" FROM admin_audit_log
           WHERE target_id = ? AND json_extract(detail, '$.name') IS NOT NULL
             AND json_extract(detail, '$.name') = ? AND action GLOB 'role.*'"#,
        target,
        role.name
    )
    .fetch_one(&mut **tx)
    .await?;
    Ok(lines > 0)
}

/// Takes `name` off the admin log's lines about one thing, where the server had built that name.
pub(super) async fn forget_in_admin_log(
    tx: &mut Transaction<'_, Sqlite>,
    actions: &str,
    target_id: &str,
    name: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "UPDATE admin_audit_log SET detail = json_remove(detail, '$.name')
         WHERE target_id = ? AND json_extract(detail, '$.name') IS NOT NULL
           AND json_extract(detail, '$.name') = ? AND action GLOB ?",
        target_id,
        name,
        actions
    )
    .execute(&mut **tx)
    .await?;
    Ok(())
}
