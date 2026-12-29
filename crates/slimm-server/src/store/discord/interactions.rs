// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How far a bot has answered an interaction, and the session its token stands for.

use uuid::Uuid;

use crate::components::INTERACTION_WINDOW_MS;
use crate::ids::{DeviceId, InteractionId, MessageId, SessionId, UserId};
use crate::store::{Interaction, SessionContext, Store, now_ms};

/// The first answer given to an interaction.
#[derive(Debug, Clone, Copy, sqlx::FromRow)]
pub struct Answer {
    /// The callback type, as Discord numbers them.
    pub reply: i64,
    pub ephemeral: bool,
    /// The message `@original` names, once there is one.
    pub original_id: Option<MessageId>,
    /// The id a deferred answer was promised under, until its message exists.
    pub promised_id: Option<Uuid>,
    pub followups: i64,
}

impl Store {
    /// Whether `bot` is one written for Discord, as far as what it left behind here says:
    /// a command or an answer of its own, or what only that API keeps beside `message`.
    pub async fn speaks_discord(
        &self,
        bot: UserId,
        message: Option<MessageId>,
    ) -> anyhow::Result<bool> {
        let found: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_commands WHERE bot_id = ?1)
                 OR EXISTS (SELECT 1 FROM discord_message_extras WHERE message_id = ?2)
                 OR EXISTS (SELECT 1 FROM discord_interactions d
                            JOIN interactions i ON i.id = d.interaction_id WHERE i.bot_id = ?1)",
        )
        .bind(bot)
        .bind(message)
        .fetch_one(&self.pool)
        .await?;
        Ok(found)
    }

    /// Claims the one first answer an interaction may have. False when it was already given.
    pub async fn claim_discord_answer(
        &self,
        id: InteractionId,
        reply: u8,
        ephemeral: bool,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "INSERT OR IGNORE INTO discord_interactions (interaction_id, reply, ephemeral)
             VALUES (?, ?, ?)",
        )
        .bind(id)
        .bind(i64::from(reply))
        .bind(ephemeral)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Gives the claim back when the answer itself was refused, so the bot may try again.
    pub async fn release_discord_answer(&self, id: InteractionId) -> anyhow::Result<()> {
        sqlx::query(
            "DELETE FROM discord_interactions WHERE interaction_id = ? AND original_id IS NULL",
        )
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub async fn discord_answer(&self, id: InteractionId) -> anyhow::Result<Option<Answer>> {
        Ok(sqlx::query_as(
            "SELECT reply, ephemeral, original_id, promised_id, followups FROM discord_interactions
             WHERE interaction_id = ?",
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Settles the id of a deferred answer before its message exists.
    pub async fn promise_discord_original(
        &self,
        id: InteractionId,
        promised: Uuid,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_interactions SET promised_id = ? WHERE interaction_id = ?")
            .bind(promised)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Hands the id of a deferred answer, and whether it is private, to one caller only: the one
    /// that sends the message, or the one that takes the answer back.
    pub async fn take_discord_promise(
        &self,
        id: InteractionId,
    ) -> anyhow::Result<Option<(Uuid, bool)>> {
        let Some(given) = self.discord_answer(id).await? else {
            return Ok(None);
        };
        let Some(promised) = given.promised_id else {
            return Ok(None);
        };
        let taken = sqlx::query(
            "UPDATE discord_interactions SET promised_id = NULL
             WHERE interaction_id = ? AND promised_id = ?",
        )
        .bind(id)
        .bind(promised)
        .execute(&self.writer)
        .await?;
        Ok((taken.rows_affected() == 1).then_some((promised, given.ephemeral)))
    }

    /// Names the message `@original` stands for, or nothing once it was deleted.
    pub async fn set_discord_original(
        &self,
        id: InteractionId,
        message: Option<MessageId>,
    ) -> anyhow::Result<()> {
        let sql = "UPDATE discord_interactions SET original_id = ?, promised_id = NULL
                   WHERE interaction_id = ?";
        sqlx::query(sql)
            .bind(message)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub async fn set_discord_modal(&self, id: InteractionId, modal: &str) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_interactions SET modal = ? WHERE interaction_id = ?")
            .bind(modal)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub async fn discord_modal(&self, id: InteractionId) -> anyhow::Result<Option<String>> {
        let modal: Option<Option<String>> =
            sqlx::query_scalar("SELECT modal FROM discord_interactions WHERE interaction_id = ?")
                .bind(id)
                .fetch_optional(&self.pool)
                .await?;
        Ok(modal.flatten())
    }

    pub async fn count_discord_followup(&self, id: InteractionId) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_interactions SET followups = followups + 1 WHERE interaction_id = ?",
        )
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The interaction whose form was filled in as `submission`.
    pub async fn origin_of_submission(
        &self,
        submission: InteractionId,
    ) -> anyhow::Result<Option<Interaction>> {
        let origin: Option<InteractionId> = sqlx::query_scalar(
            "SELECT id FROM interactions WHERE submitted_id = ? AND created_at > ?",
        )
        .bind(submission)
        .bind(now_ms() - INTERACTION_WINDOW_MS)
        .fetch_optional(&self.pool)
        .await?;
        match origin {
            Some(origin) => self.interaction(origin).await,
            None => Ok(None),
        }
    }

    /// The live session of a bot, for an interaction token that names the bot but is not its
    /// bot token. `None` once every token of the bot is revoked. Never a connector's.
    pub async fn live_bot_session(&self, bot_id: UserId) -> anyhow::Result<Option<SessionContext>> {
        let row: Option<(SessionId, DeviceId)> = sqlx::query_as(
            "SELECT t.session_id, s.device_id FROM bot_tokens t
             JOIN sessions s ON s.id = t.session_id
             JOIN users u ON u.id = t.bot_user_id
             WHERE t.bot_user_id = ? AND t.revoked_at IS NULL AND s.revoked_at IS NULL
               AND u.deleted_at IS NULL AND u.connector_principal = 0",
        )
        .bind(bot_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(session_id, device_id)| SessionContext {
            user_id: bot_id,
            session_id,
            device_id,
            connector: None,
            held: false,
        }))
    }
}
