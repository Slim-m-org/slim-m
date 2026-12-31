// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What older copies stored wrongly about people and roles, put right from what was
//! kept beside it. Each step is small and finds nothing to do the second time.

use slimm_discord::ids::Kind;

use super::from_column;
use crate::ids::{RoleId, UserId};
use crate::store::{RoleColor, Store};

/// Everything is right, pictures included.
pub(crate) const PEOPLE_MENDED: &str = "copied_people_mended";
/// Roles are looked at once: whoever picks a colour after that keeps it.
pub(crate) const ROLES_EXACT: &str = "copied_roles_exact";
/// Set by servers that knew a neutral index and no exact colours yet.
pub(crate) const ROLES_RECOLOURED: &str = "copied_roles_recoloured";
/// Messages looked at in one read.
const LOOKED_AT_ONCE: i64 = 500;

/// A role that was copied before exact colours were kept.
pub(crate) struct CopiedColour {
    pub role: RoleId,
    /// Which colour of the palette it has here.
    pub index: i64,
    /// The one Discord sent, as 0xRRGGBB.
    pub sent: u32,
}

impl Store {
    /// Whether `what`, one of the names above, is over for good.
    pub(crate) async fn is_mended(&self, what: &str) -> anyhow::Result<bool> {
        let done = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM server_meta WHERE key = ?)");
        Ok(done.bind(what).fetch_one(&self.pool).await?)
    }

    pub(crate) async fn mended(&self, what: &str) -> anyhow::Result<()> {
        sqlx::query("INSERT INTO server_meta (key, value) VALUES (?, '1') ON CONFLICT DO NOTHING")
            .bind(what)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Bots that count as webhooks, because the first message of theirs that was copied answered
    /// somebody. Discord calls every webhook a bot too, so most of `these` really are one.
    pub(crate) async fn bots_taken_for_webhooks(&self) -> anyhow::Result<Vec<UserId>> {
        let these: Vec<UserId> = sqlx::query_scalar(
            "SELECT user_id FROM imported_people WHERE is_webhook = 1 AND is_bot = 1 AND origin = 'discord'",
        )
        .fetch_all(&self.pool)
        .await?;
        let mut bots = Vec::new();
        for user in these {
            if self.has_answered_somebody(user).await? {
                bots.push(user);
            }
        }
        Ok(bots)
    }

    /// Whether a copied message of theirs says that somebody used them, which no webhook has.
    async fn has_answered_somebody(&self, user: UserId) -> anyhow::Result<bool> {
        let mut after = 0;
        loop {
            let (last, looked_at, found): (Option<i64>, i64, Option<bool>) = sqlx::query_as(
                "SELECT MAX(m.fts_rowid), COUNT(*),
                        MAX(json_extract(e.body, '$.type') IN (20, 23)
                            OR json_type(e.body, '$.interaction_metadata') IS 'object'
                            OR json_type(e.body, '$.interaction') IS 'object')
                   FROM (SELECT fts_rowid, id FROM messages
                          WHERE author_id = ?1 AND fts_rowid > ?2 ORDER BY fts_rowid LIMIT ?3) m
                   LEFT JOIN imported_message_extras e ON e.message_id = m.id",
            )
            .bind(user)
            .bind(after)
            .bind(LOOKED_AT_ONCE)
            .fetch_one(&self.pool)
            .await?;
            if found == Some(true) {
                return Ok(true);
            }
            match last {
                Some(last) if looked_at == LOOKED_AT_ONCE => after = last,
                _ => return Ok(false),
            }
        }
    }

    pub(crate) async fn is_a_copied_bot(&self, user: UserId) -> anyhow::Result<()> {
        sqlx::query("UPDATE imported_people SET is_webhook = 0 WHERE user_id = ? AND is_bot = 1")
            .bind(user)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Roles copied from Discord that are still here with a colour of the palette.
    pub(crate) async fn colours_of_copied_roles(&self) -> anyhow::Result<Vec<CopiedColour>> {
        let there: Vec<(i64, u32)> = sqlx::query_as(
            "SELECT snowflake, color FROM
                (SELECT snowflake, COALESCE(json_extract(raw, '$.colors.primary_color'),
                                            json_extract(raw, '$.color')) AS color
                   FROM discord_objects WHERE kind = 'role')
              WHERE typeof(color) = 'integer' AND color BETWEEN 1 AND 16777215",
        )
        .fetch_all(&self.pool)
        .await?;
        if there.is_empty() {
            return Ok(Vec::new());
        }
        let key = self.discord_key().await?;
        let here = self.list_roles().await?;
        let both = there.into_iter().filter_map(|(snowflake, sent)| {
            let role = RoleId(from_column(snowflake).imported_uuid(Kind::Role, &key));
            let known = here.iter().find(|one| one.id == role)?;
            let index = known.color.filter(|_| known.color_rgb.is_none())?;
            Some(CopiedColour { role, index, sent })
        });
        Ok(both.collect())
    }

    /// False when somebody chose another one meanwhile.
    pub(crate) async fn recolour_copied_role(
        &self,
        before: &CopiedColour,
        now: RoleColor,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE roles SET color = ?, color_rgb = ?
              WHERE id = ? AND color = ? AND color_rgb IS NULL",
        )
        .bind(now.index())
        .bind(now.rgb())
        .bind(before.role)
        .bind(before.index)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Whether a picture came since they are asked for by a path, which older servers did not do.
    pub(crate) async fn has_a_full_size_picture(&self) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people WHERE avatar_stored LIKE '%/%')",
        )
        .fetch_one(&self.pool)
        .await?)
    }

    /// False when they were removed or their owner claimed the account.
    pub(crate) async fn is_copied_person(&self, user: UserId) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people p JOIN users u ON u.id = p.user_id
                             WHERE p.user_id = ? AND u.is_webhook = 1)",
        )
        .bind(user)
        .fetch_one(&self.pool)
        .await?)
    }
}
