// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The removals in force, as the screen that lifts them shows them.

use crate::ids::UserId;
use crate::store::{DELETED_PERSON, Store};

/// A removal in force, for the administration screen that reverses it.
#[derive(Debug, Clone)]
pub struct SpaceRemoval {
    pub user_id: UserId,
    pub username: String,
    pub display_name: String,
    pub reason: Option<String>,
    /// Null once the removing moderator's own account is deleted.
    pub removed_by: Option<UserId>,
    pub removed_at: i64,
    /// A kick: their next sign-in ends it. See [`super::Removal::may_return`].
    pub may_return: bool,
    /// The account is gone, and only its ban is left to lift.
    pub account_deleted: bool,
    /// The invite this member registered through, or `None` if they had
    /// none - a ban-evasion signal for whoever is reviewing this list; see
    /// MOD9. `/members/removed` already requires BAN_MEMBERS, so this is
    /// never gated further.
    pub invite_code: Option<String>,
}

impl Store {
    /// Every removal in force, newest first, with enough identity to show a
    /// row for somebody the member list deliberately no longer carries. A deleted
    /// account is listed only while its ban still has something to end, so it can be lifted.
    pub async fn list_removals(&self) -> anyhow::Result<Vec<SpaceRemoval>> {
        let rows = sqlx::query!(
            r#"SELECT r.user_id AS "user_id!: UserId",
                      COALESCE(c.username, CASE WHEN u.deleted_at IS NULL THEN u.username
                                                ELSE 'deleted' END) AS "username!: String",
                      COALESCE(c.display_name, CASE WHEN u.deleted_at IS NULL THEN u.display_name
                                                    ELSE ? END) AS "display_name!: String",
                      r.reason, r.removed_by AS "removed_by?: UserId", r.removed_at,
                      r.may_return AS "may_return!: bool",
                      u.deleted_at IS NOT NULL AS "account_deleted!: bool"
               FROM space_removals r
               JOIN users u ON u.id = r.user_id
               LEFT JOIN users c ON u.deleted_at IS NOT NULL AND c.deleted_at IS NULL AND c.id =
                    (SELECT p.user_id FROM
                       (SELECT snowflake, user_id FROM discord_members
                        UNION ALL SELECT snowflake, user_id FROM ban_covered_people) m
                       JOIN imported_people p ON p.snowflake = m.snowflake
                      WHERE m.user_id = r.user_id LIMIT 1)
               WHERE u.deleted_at IS NULL
                  OR (r.may_return = 0
                      AND (EXISTS (SELECT 1 FROM discord_members m WHERE m.user_id = r.user_id)
                           OR EXISTS (SELECT 1 FROM ban_covered_people m WHERE m.user_id = r.user_id)
                           OR EXISTS (SELECT 1 FROM join_marks m WHERE m.user_id = r.user_id)
                           OR EXISTS (SELECT 1 FROM join_addresses a WHERE a.user_id = r.user_id)))
               ORDER BY r.removed_at DESC"#,
            // Not the stored name, which accounts deleted earlier spell differently.
            DELETED_PERSON
        )
        .fetch_all(&self.pool)
        .await?;
        let ids: Vec<UserId> = rows.iter().map(|r| r.user_id).collect();
        let invite_codes = self.registration_invite_codes(&ids).await?;
        Ok(rows
            .into_iter()
            .map(|r| SpaceRemoval {
                invite_code: invite_codes.get(&r.user_id).cloned(),
                user_id: r.user_id,
                username: r.username,
                display_name: r.display_name,
                reason: r.reason,
                removed_by: r.removed_by,
                removed_at: r.removed_at,
                may_return: r.may_return,
                account_deleted: r.account_deleted,
            })
            .collect())
    }
}
