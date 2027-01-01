// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deletes that wait for an administrator, because there were suddenly many, and what becomes of
//! every delete that waits when a link ends.

use std::time::Duration;

use slimm_discord::ids::{Kind, Snowflake};
use uuid::Uuid;

use super::jobs::Side;
use super::people::number_of;
use crate::ids::MessageId;
use crate::store::discord_import::to_column;
use crate::store::{Store, now_ms};

/// Deletes of one side that wait for somebody to look.
const FROM_DISCORD: &str =
    "SELECT COUNT(*) FROM discord_link_notes WHERE is_gone = 1 AND is_free = 0
        AND EXISTS (SELECT 1 FROM discord_links WHERE held_in = 1)";
const FROM_HERE: &str =
    "SELECT COUNT(*) FROM discord_link_outbox WHERE not_before = 9223372036854775807";

/// What is still to be carried out before a link ends: deletes, and what the link itself takes
/// back there. What was set aside counts until it was tried once more.
const LEFT: &str = "SELECT (SELECT COUNT(*) FROM discord_link_notes WHERE is_gone = 1 AND is_free = 1),
        (SELECT COUNT(*) FROM discord_link_outbox o JOIN messages m ON m.id = o.message_id
          WHERE o.line = 'words' AND o.not_before < 9223372036854775807 AND (o.why IS NULL OR o.not_before <= ?)
            AND (m.deleted_at IS NOT NULL
                 OR EXISTS (SELECT 1 FROM discord_link_messages p WHERE p.message_id = m.id AND p.is_leaving = 1)))";

/// Deletes from here that did not get there, whatever they wait for, each with whether the link
/// sent the message. One that never crossed waits as well, and is nothing to ask about.
const NOT_THERE_YET: &str = "SELECT m.id, EXISTS (SELECT 1 FROM discord_link_messages p WHERE p.message_id = m.id AND p.state != 'skipped')
       FROM discord_link_outbox o JOIN messages m ON m.id = o.message_id
      WHERE o.line = 'words' AND m.deleted_at IS NOT NULL";
const KEPT: &str =
    "SELECT COUNT(*) FROM discord_link_messages p JOIN messages m ON m.id = p.message_id
      WHERE p.state = 'skipped' AND m.deleted_at IS NULL AND m.created_at >= ?";
const STRAYS: &str = "SELECT COUNT(DISTINCT p.message_id) FROM discord_link_messages p
       JOIN discord_link_outbox o ON o.message_id = p.message_id AND o.line = 'words'
       JOIN messages m ON m.id = p.message_id
      WHERE p.is_leaving = 1 AND m.deleted_at IS NULL";

const DELETES_FROM_HERE: &str =
    "line = 'words' AND message_id IN (SELECT id FROM messages WHERE deleted_at IS NOT NULL)";

const NOTHING_HELD: &str = "UPDATE discord_links SET held_in = 0 WHERE state = 'ended'";

/// Whether a delete may cross.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Admission {
    Goes,
    Held,
    /// This one was too many, and from now on they are held.
    HeldNow,
}

const fn is_held(from: Side) -> &'static str {
    match from {
        Side::Discord => "SELECT held_in FROM discord_links WHERE id = ?",
        Side::Here => "SELECT held_out FROM discord_links WHERE id = ?",
    }
}

impl Store {
    /// Whether deletes of one side wait until an administrator lets them go on.
    pub(crate) async fn holds_discord_deletes(&self, id: Uuid, from: Side) -> anyhow::Result<bool> {
        let held = sqlx::query_scalar(is_held(from)).bind(id);
        Ok(held.fetch_optional(&self.pool).await?.unwrap_or(false))
    }

    /// Counts a delete that is about to cross, and holds it and all after it when `most` others
    /// did `within` this time. Everything is written before anybody is answered, so a process that
    /// dies begins no new count. The live line, the second look and another try can all come with
    /// the same message, which counts once.
    pub(crate) async fn admit_discord_delete(
        &self,
        (link, from): (Uuid, Side),
        message: MessageId,
        (most, within): (i64, Duration),
    ) -> anyhow::Result<Admission> {
        let (now, from_here) = (now_ms(), from == Side::Here);
        let mut tx = self.begin_write().await?;
        let held = sqlx::query_scalar(is_held(from)).bind(link);
        if held.fetch_optional(&mut *tx).await?.unwrap_or(false) {
            return Ok(Admission::Held);
        }
        sqlx::query("DELETE FROM discord_link_lately WHERE from_here = ? AND at < ?")
            .bind(from_here)
            .bind(now - within.as_millis() as i64)
            .execute(&mut *tx)
            .await?;
        let (is_known, count): (bool, i64) = sqlx::query_as(
            "SELECT COALESCE(MAX(message_id = ?2), 0), COUNT(*) FROM discord_link_lately WHERE from_here = ?1",
        )
        .bind(from_here)
        .bind(message)
        .fetch_one(&mut *tx)
        .await?;
        if is_known {
            return Ok(Admission::Goes);
        }
        let admission = if count >= most {
            let hold = match from {
                Side::Discord => "UPDATE discord_links SET held_in = 1 WHERE id = ?",
                Side::Here => "UPDATE discord_links SET held_out = 1 WHERE id = ?",
            };
            sqlx::query(hold).bind(link).execute(&mut *tx).await?;
            Admission::HeldNow
        } else {
            sqlx::query(
                "INSERT INTO discord_link_lately (from_here, message_id, at) VALUES (?, ?, ?)",
            )
            .bind(from_here)
            .bind(message)
            .bind(now)
            .execute(&mut *tx)
            .await?;
            Admission::Goes
        };
        tx.commit().await?;
        Ok(admission)
    }

    /// Everything that waits at this moment may go, however much it is, and the count begins
    /// again.
    pub(crate) async fn free_discord_link_deletes(
        &self,
        id: Uuid,
        from: Side,
    ) -> anyhow::Result<()> {
        let (open, free) = match from {
            Side::Discord => (
                "UPDATE discord_links SET held_in = 0 WHERE id = ?",
                "UPDATE discord_link_notes SET is_free = 1 WHERE is_gone = 1",
            ),
            Side::Here => (
                "UPDATE discord_links SET held_out = 0 WHERE id = ?",
                "UPDATE discord_link_outbox SET is_free = 1, not_before = 0 WHERE not_before = 9223372036854775807",
            ),
        };
        let mut tx = self.begin_write().await?;
        sqlx::query(free).execute(&mut *tx).await?;
        sqlx::query(open).bind(id).execute(&mut *tx).await?;
        sqlx::query("DELETE FROM discord_link_lately WHERE from_here = ?")
            .bind(from == Side::Here)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    /// How many deletes of Discord and of this side wait for an administrator.
    pub(crate) async fn held_discord_deletes(&self) -> anyhow::Result<(i64, i64)> {
        let from_there = sqlx::query_scalar(FROM_DISCORD)
            .fetch_one(&self.pool)
            .await?;
        let from_here = sqlx::query_scalar(FROM_HERE).fetch_one(&self.pool).await?;
        Ok((from_there, from_here))
    }

    /// How many deletes would be lost if the link ended now: those of Discord that are held back,
    /// and all from here that did not get there yet.
    pub(crate) async fn undone_discord_deletes(&self) -> anyhow::Result<(i64, i64)> {
        let (from_there, _) = self.held_discord_deletes().await?;
        let waiting: Vec<(Uuid, bool)> =
            sqlx::query_as(NOT_THERE_YET).fetch_all(&self.pool).await?;
        if waiting.is_empty() {
            return Ok((from_there, 0));
        }
        let key = self.discord_key().await?;
        let is_there = |(id, is_ours): &&(Uuid, bool)| {
            *is_ours || number_of(*id, Kind::Message, &key).is_some()
        };
        Ok((from_there, waiting.iter().filter(is_there).count() as i64))
    }

    /// Messages of this link that stay here for good: they were written while it was closed or
    /// nobody knew who read them, or by somebody who may not write there.
    pub(crate) async fn kept_from_discord_since(&self, link: i64) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(KEPT)
            .bind(link)
            .fetch_one(&self.pool)
            .await?)
    }

    /// Messages of which the link still has to take something back on Discord.
    pub(crate) async fn strays_on_discord(&self) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(STRAYS).fetch_one(&self.pool).await?)
    }

    /// What a link that ends still has to carry out here and on Discord.
    pub(crate) async fn left_before_the_end(&self) -> anyhow::Result<(i64, i64)> {
        Ok(sqlx::query_as(LEFT)
            .bind(now_ms())
            .fetch_one(&self.pool)
            .await?)
    }

    /// From now on only deletes cross, and then the link is over. It counts as running, so a
    /// restart goes on with it. `with_deletes` lets every delete go that waits, in the same step:
    /// a crash must not leave a link that ends and has forgotten what was chosen.
    pub(crate) async fn finish_discord_link(
        &self,
        id: Uuid,
        with_deletes: bool,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "UPDATE discord_links SET is_ending = 1, state = 'running', updated_at = ? WHERE id = ? AND state != 'ended'",
        )
        .bind(now_ms())
        .bind(id)
        .execute(&mut *tx)
        .await?;
        if with_deletes {
            let free = format!(
                "UPDATE discord_link_outbox SET is_free = 1, not_before = 0 WHERE {DELETES_FROM_HERE}"
            );
            sqlx::query("UPDATE discord_link_notes SET is_free = 1 WHERE is_gone = 1")
                .execute(&mut *tx)
                .await?;
            sqlx::query(sqlx::AssertSqlSafe(free))
                .execute(&mut *tx)
                .await?;
            sqlx::query("UPDATE discord_links SET held_in = 0, held_out = 0 WHERE id = ?")
                .bind(id)
                .execute(&mut *tx)
                .await?;
            sqlx::query("DELETE FROM discord_link_lately")
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Whoever runs the Space does not want what was held back to be deleted, now or by a later
    /// link, nor what was deleted here and did not get there. `also_free` takes back what was let
    /// go and is not carried out yet.
    pub(crate) async fn drop_held_discord_deletes(&self, also_free: bool) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "INSERT OR IGNORE INTO discord_link_kept (snowflake)
             SELECT snowflake FROM discord_link_notes WHERE is_gone = 1 AND (is_free = 1 AND ?
                 OR is_free = 0 AND EXISTS (SELECT 1 FROM discord_links WHERE held_in = 1))",
        )
        .bind(also_free)
        .execute(&mut *tx)
        .await?;
        sqlx::query("DELETE FROM discord_link_notes WHERE snowflake IN (SELECT snowflake FROM discord_link_kept)")
            .execute(&mut *tx)
            .await?;
        let drop = format!("DELETE FROM discord_link_outbox WHERE {DELETES_FROM_HERE}");
        sqlx::query(sqlx::AssertSqlSafe(drop))
            .execute(&mut *tx)
            .await?;
        sqlx::query(NOTHING_HELD).execute(&mut *tx).await?;
        tx.commit().await?;
        Ok(())
    }

    /// The same for one side of a link that goes on: what waits at this moment is forgotten, and
    /// the count begins again.
    pub(crate) async fn forget_held_deletes(&self, from: Side) -> anyhow::Result<()> {
        let steps: &[&str] = match from {
            Side::Discord => &[
                "INSERT OR IGNORE INTO discord_link_kept (snowflake)
                 SELECT snowflake FROM discord_link_notes WHERE is_gone = 1 AND is_free = 0",
                "DELETE FROM discord_link_notes WHERE is_gone = 1 AND is_free = 0",
                "UPDATE discord_links SET held_in = 0",
            ],
            Side::Here => &[
                "DELETE FROM discord_link_outbox WHERE not_before = 9223372036854775807",
                "UPDATE discord_links SET held_out = 0",
            ],
        };
        let mut tx = self.begin_write().await?;
        for step in steps {
            sqlx::query(*step).execute(&mut *tx).await?;
        }
        sqlx::query("DELETE FROM discord_link_lately WHERE from_here = ?")
            .bind(from == Side::Here)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    /// What was held back of a link that ended is carried out.
    pub(crate) async fn settle_held_discord_deletes(&self) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("DELETE FROM discord_link_notes")
            .execute(&mut *tx)
            .await?;
        sqlx::query(NOTHING_HELD).execute(&mut *tx).await?;
        tx.commit().await?;
        Ok(())
    }

    /// The whole copy goes, so there is nothing left to delete or to keep.
    pub(crate) async fn forget_held_discord_deletes(&self) -> anyhow::Result<()> {
        self.settle_held_discord_deletes().await?;
        sqlx::query("DELETE FROM discord_link_kept")
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Whether an administrator chose to keep this one here although it was deleted there.
    pub(crate) async fn is_kept_from_discord(&self, there: Snowflake) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_kept WHERE snowflake = ?)",
        )
        .bind(to_column(there))
        .fetch_one(&self.pool)
        .await?)
    }
}
