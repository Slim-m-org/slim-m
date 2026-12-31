// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which roles a batch of members holds, and taking one away.

use sqlx::QueryBuilder;

use super::role_hoist::HeldRole;
use super::{RoleGuardError, administrator_count};
use crate::ids::{RoleId, UserId};
use crate::store::{Store, Turn};

impl Store {
    /// Non-`@everyone` roles for a batch of users, highest position first, in one query no
    /// matter how many are asked about - the same batching shape
    /// [`Store::reactions_for_messages`] uses to keep a page of messages from
    /// paying one query per row. `GET /members` is the caller that actually
    /// needs this: it pages up to 200 members at once, and a naive
    /// per-member roles lookup would be exactly the N+1 that shape exists to
    /// avoid.
    ///
    /// `@everyone` is deliberately excluded: every member holds it, so
    /// including it would put a meaningless badge on every row. A user with
    /// nothing beyond that base role is simply absent from the result, the
    /// same "missing means none" contract [`Store::user_profiles`] already
    /// has for a batch of ids.
    ///
    /// The id rides along with the name because a role name is not unique -
    /// nothing in the schema stops two roles being called `mod` - so a client
    /// deciding which roles a member holds by matching names would light up
    /// both of them. The name is what a badge renders; the id is what an
    /// assignment is made against.
    pub async fn roles_for_users(
        &self,
        user_ids: &[UserId],
    ) -> anyhow::Result<Vec<(UserId, Vec<HeldRole>)>> {
        if user_ids.is_empty() {
            return Ok(Vec::new());
        }

        // Built at run time: the id list is variable length and SQLite has no array binding.
        use sqlx::Row;
        let mut grouped: Vec<(UserId, Vec<HeldRole>)> = Vec::new();
        for chunk in user_ids.chunks(crate::store::MAX_IDS_PER_QUERY) {
            let mut builder = QueryBuilder::new(
                "SELECT mr.user_id AS user_id, r.id AS role_id, r.name AS name, r.color AS color, \
                 r.color_rgb AS color_rgb, r.position AS position \
                 FROM member_roles mr JOIN roles r ON r.id = mr.role_id \
                 WHERE r.is_everyone = 0 AND mr.user_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(") ORDER BY mr.user_id, r.position DESC, r.created_at");

            let rows = builder.build().fetch_all(&self.pool).await?;
            for row in rows {
                let user_id: UserId = row.try_get("user_id")?;
                let role = HeldRole {
                    id: row.try_get("role_id")?,
                    name: row.try_get("name")?,
                    color: row.try_get("color")?,
                    color_rgb: row.try_get("color_rgb")?,
                    position: row.try_get("position")?,
                };
                // Rows arrive grouped by user, so a member's roles are always the last entry.
                match grouped.last_mut() {
                    Some((id, roles)) if *id == user_id => roles.push(role),
                    _ => grouped.push((user_id, vec![role])),
                }
            }
        }
        Ok(grouped)
    }

    /// Revokes a role from a member. Idempotent: unassigning a role the
    /// member does not hold still succeeds, the same as [`Store::assign_role`]
    /// is idempotent the other way. Refuses if doing so would leave no
    /// administrator. Answers whether the member held it.
    pub async fn unassign_role(
        &self,
        user_id: UserId,
        role_id: RoleId,
    ) -> Result<bool, RoleGuardError> {
        let turn = self.turn().await?;
        self.unassign_role_in(turn, user_id, role_id).await
    }

    /// [`Self::unassign_role`] in a turn the caller judged under.
    pub async fn unassign_role_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        role_id: RoleId,
    ) -> Result<bool, RoleGuardError> {
        let removed = sqlx::query!(
            "DELETE FROM member_roles WHERE user_id = ? AND role_id = ?",
            user_id,
            role_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if administrator_count(&mut tx).await? == 0 {
            return Err(RoleGuardError::LastAdministrator);
        }
        tx.commit().await?;
        Ok(removed > 0)
    }
}
