// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A button click awaiting the bot's answer. See
//! `docs/decisions/0039-bot-message-buttons.md`.

use std::collections::BTreeMap;

use sqlx::{Row, SqliteConnection};
use uuid::Uuid;

use crate::components::{
    INTERACTION_WINDOW_MS,
    form::{Answers, Form},
};
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};

use super::{Store, now_ms};

/// What was used: a button on a message, a choice from its select menu, a form
/// submitted, a bot's entry in a message's menu, or a bot's control in a call.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InteractionKind {
    Button,
    MessageMenu,
    CallControl,
    Select,
    FormSubmit,
    /// A command registered through the Discord-compatible API.
    Command,
    /// A command still being typed, whose bot is asked for suggestions. Never stored.
    Autocomplete,
}

impl InteractionKind {
    pub fn as_str(self) -> &'static str {
        match self {
            InteractionKind::Button => "button",
            InteractionKind::MessageMenu => "message_menu",
            InteractionKind::CallControl => "call_control",
            InteractionKind::Select => "select",
            InteractionKind::FormSubmit => "form_submit",
            InteractionKind::Command => "command",
            InteractionKind::Autocomplete => "autocomplete",
        }
    }

    fn parse(text: &str) -> Self {
        match text {
            "message_menu" => InteractionKind::MessageMenu,
            "call_control" => InteractionKind::CallControl,
            "select" => InteractionKind::Select,
            "form_submit" => InteractionKind::FormSubmit,
            "command" => InteractionKind::Command,
            _ => InteractionKind::Button,
        }
    }
}

/// What a member typed or chose, handed to the bot once and never stored.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct InteractionInput {
    /// The values chosen from a select menu.
    pub values: Vec<String>,
    /// A form's answers by field `custom_id`.
    pub fields: BTreeMap<String, String>,
    /// What was chosen in a form's menus and pickers, by field `custom_id`.
    pub choices: BTreeMap<String, Vec<String>>,
    /// The press a form was opened on, so a bot can tell which one it answers.
    pub origin_id: Option<InteractionId>,
    /// Which command was run, and with what.
    pub command: Option<CommandRun>,
}

/// One use of a command registered through the Discord-compatible API. Ids among
/// the options are Discord's, since only such a bot reads them.
#[derive(Debug, Clone, PartialEq)]
pub struct CommandRun {
    pub id: Uuid,
    /// The command itself, without a subcommand.
    pub name: String,
    pub kind: u8,
    pub in_guild: bool,
    pub options: Vec<slimm_discord::interaction::OptionValue>,
    /// Whom or what a context menu command was used on.
    pub target_user: Option<UserId>,
    pub target_message: Option<MessageId>,
}

/// Whether a press accepted this submission.
#[derive(Debug, PartialEq, Eq)]
pub enum SubmissionClaim {
    /// The first submission: deliver it.
    Fresh,
    /// The same submission again, as a retry of one already accepted.
    Replay,
    /// A different submission already won this press.
    Taken,
}

#[derive(Debug, Clone)]
pub struct Interaction {
    /// Chosen by the client.
    pub id: InteractionId,
    /// Chosen by the server; what a bot on the Discord-compatible API knows it by.
    pub wire_id: Uuid,
    pub bot_id: UserId,
    pub clicker_id: UserId,
    pub channel_id: ChannelId,
    /// Absent for a call control, which is used on a call and not a message.
    pub message_id: Option<MessageId>,
    /// The button's `custom_id`, or the id of the menu entry or call control.
    pub custom_id: String,
    pub kind: InteractionKind,
    /// The option a member chose on a call control that offers a choice.
    pub option_id: Option<String>,
    pub created_at: i64,
    pub answered: bool,
    /// Whether the app it came from can draw a form with more than text fields.
    pub rich_forms: bool,
    /// Discord's number for the kind of command, on a command.
    pub command_kind: Option<u8>,
}

impl Store {
    /// Records a click, idempotent by its client-chosen id. `Ok(None)` means
    /// the id already belongs to a different click.
    pub async fn record_interaction(
        &self,
        new: &Interaction,
    ) -> anyhow::Result<Option<(Interaction, bool)>> {
        let inserted = insert_interaction(&mut *self.pool.acquire().await?, new).await?;
        let stored = self.interaction(new.id).await?;
        Ok(stored
            .filter(|s| {
                s.clicker_id == new.clicker_id
                    && s.bot_id == new.bot_id
                    && s.kind == new.kind
                    && s.custom_id == new.custom_id
                    && s.channel_id == new.channel_id
                    && s.message_id == new.message_id
                    && s.option_id == new.option_id
            })
            .map(|s| (s, inserted)))
    }

    /// Whether `bot`'s control `custom_id` was pressed in `channel` at or after `since`, by anyone.
    pub async fn control_pressed_since(
        &self,
        (bot, channel): (UserId, ChannelId),
        custom_id: &str,
        since: i64,
    ) -> anyhow::Result<bool> {
        let found = sqlx::query(
            "SELECT 1 FROM interactions
             WHERE created_at >= ? AND bot_id = ? AND channel_id = ? AND custom_id = ? AND kind = ?
             LIMIT 1",
        )
        .bind(since)
        .bind(bot)
        .bind(channel)
        .bind(custom_id)
        .bind(InteractionKind::CallControl.as_str())
        .fetch_optional(&self.pool)
        .await?;
        Ok(found.is_some())
    }

    /// A click still inside its answer window.
    pub async fn interaction(&self, id: InteractionId) -> anyhow::Result<Option<Interaction>> {
        let row = sqlx::query(
            "SELECT id, bot_id, clicker_id, channel_id, message_id, custom_id,
                    created_at, answered_at, kind, option_id, COALESCE(wire_id, id) AS wire_id,
                    rich_forms, command_kind
             FROM interactions WHERE id = ? AND created_at > ?",
        )
        .bind(id)
        .bind(now_ms() - INTERACTION_WINDOW_MS)
        .fetch_optional(&self.pool)
        .await?;
        row.map(|r| {
            let answered_at: Option<i64> = r.try_get("answered_at")?;
            let kind: String = r.try_get("kind")?;
            Ok(Interaction {
                id: r.try_get("id")?,
                wire_id: r.try_get("wire_id")?,
                bot_id: r.try_get("bot_id")?,
                clicker_id: r.try_get("clicker_id")?,
                channel_id: r.try_get("channel_id")?,
                message_id: r.try_get("message_id")?,
                custom_id: r.try_get("custom_id")?,
                created_at: r.try_get("created_at")?,
                kind: InteractionKind::parse(&kind),
                option_id: r.try_get("option_id")?,
                answered: answered_at.is_some(),
                rich_forms: r.try_get("rich_forms")?,
                command_kind: r.try_get("command_kind")?,
            })
        })
        .transpose()
    }

    /// The same by the server's own id for it.
    pub async fn interaction_at(&self, wire_id: Uuid) -> anyhow::Result<Option<Interaction>> {
        let id: Option<InteractionId> =
            sqlx::query_scalar("SELECT id FROM interactions WHERE wire_id = ?")
                .bind(wire_id)
                .fetch_optional(&self.pool)
                .await?;
        match id {
            Some(id) => self.interaction(id).await,
            None => Ok(None),
        }
    }

    /// Marks the click answered. True only the first time, so the clicker is
    /// told once.
    pub async fn mark_interaction_answered(&self, id: InteractionId) -> anyhow::Result<bool> {
        Ok(sqlx::query(
            "UPDATE interactions SET answered_at = ? WHERE id = ? AND answered_at IS NULL",
        )
        .bind(now_ms())
        .bind(id)
        .execute(&self.pool)
        .await?
        .rows_affected()
            == 1)
    }

    /// Keeps the form a bot opened for this press. False when one is already
    /// open, so a press opens at most one.
    pub async fn set_interaction_form(
        &self,
        id: InteractionId,
        form: &Form,
    ) -> anyhow::Result<bool> {
        Ok(
            sqlx::query("UPDATE interactions SET form = ? WHERE id = ? AND form IS NULL")
                .bind(serde_json::to_string(form)?)
                .bind(id)
                .execute(&self.pool)
                .await?
                .rows_affected()
                == 1,
        )
    }

    /// Accepts `submit_id` with `answers` as the one submission this press will
    /// ever deliver. One conditional write, so racing submissions cannot both win.
    pub async fn claim_form_submission(
        &self,
        press: InteractionId,
        submit_id: InteractionId,
        answers: &Answers,
    ) -> anyhow::Result<SubmissionClaim> {
        let json = serde_json::to_string(answers)?;
        let claimed = sqlx::query(
            "UPDATE interactions SET submitted_id = ?, submitted_fields = ?
             WHERE id = ? AND submitted_id IS NULL",
        )
        .bind(submit_id)
        .bind(&json)
        .bind(press)
        .execute(&self.pool)
        .await?
        .rows_affected()
            == 1;
        if claimed {
            return Ok(SubmissionClaim::Fresh);
        }
        let row: Option<(Option<InteractionId>, Option<String>)> =
            sqlx::query_as("SELECT submitted_id, submitted_fields FROM interactions WHERE id = ?")
                .bind(press)
                .fetch_optional(&self.pool)
                .await?;
        Ok(match row {
            Some((Some(id), Some(stored))) if id == submit_id && stored == json => {
                SubmissionClaim::Replay
            }
            _ => SubmissionClaim::Taken,
        })
    }

    /// The form opened for a press still inside its window.
    pub async fn interaction_form(&self, id: InteractionId) -> anyhow::Result<Option<Form>> {
        let json: Option<String> = sqlx::query_scalar::<_, Option<String>>(
            "SELECT form FROM interactions WHERE id = ? AND created_at > ?",
        )
        .bind(id)
        .bind(now_ms() - INTERACTION_WINDOW_MS)
        .fetch_optional(&self.pool)
        .await?
        .flatten();
        json.map(|text| serde_json::from_str(&text).map_err(Into::into))
            .transpose()
    }

    /// Deletes clicks past their window; returns how many.
    pub async fn sweep_interactions(&self) -> anyhow::Result<u64> {
        Ok(
            sqlx::query("DELETE FROM interactions WHERE created_at <= ?")
                .bind(now_ms() - INTERACTION_WINDOW_MS)
                .execute(&self.pool)
                .await?
                .rows_affected(),
        )
    }
}

/// Stores a click unless its id is taken; whether it did.
pub(in crate::store) async fn insert_interaction(
    conn: &mut SqliteConnection,
    new: &Interaction,
) -> anyhow::Result<bool> {
    let done = sqlx::query(
        "INSERT OR IGNORE INTO interactions
            (id, bot_id, clicker_id, channel_id, message_id, custom_id, created_at, kind,
             option_id, wire_id, rich_forms, command_kind)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(new.id)
    .bind(new.bot_id)
    .bind(new.clicker_id)
    .bind(new.channel_id)
    .bind(new.message_id)
    .bind(&new.custom_id)
    .bind(new.created_at)
    .bind(new.kind.as_str())
    .bind(&new.option_id)
    .bind(new.wire_id)
    .bind(new.rich_forms)
    .bind(new.command_kind)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}
