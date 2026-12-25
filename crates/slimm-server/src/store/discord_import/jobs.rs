// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The copy itself: its state, its sealed token and its report.

use std::collections::BTreeMap;

use sqlx::Row;
use uuid::Uuid;

use super::channels::reopen;
use super::files::retry_files;
use crate::ids::UserId;
use crate::store::{Store, Turn, now_ms};

pub(in crate::store) const TOKEN: &str = "discord-import-token";

macro_rules! words {
    ($name:ident { $($variant:ident = $word:literal),+ }) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        pub(crate) enum $name { $($variant),+ }

        impl $name {
            pub(crate) fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $word),+ }
            }

            pub(crate) fn parse(word: &str) -> anyhow::Result<Self> {
                match word {
                    $($word => Ok(Self::$variant),)+
                    _ => anyhow::bail!("{word} is not a known {}", stringify!($name)),
                }
            }
        }
    };
}
pub(super) use words;

words!(ImportState {
    Waiting = "waiting",
    Ready = "ready",
    Running = "running",
    Paused = "paused",
    Done = "done",
    Cancelled = "cancelled",
    Failed = "failed"
});

impl ImportState {
    pub(crate) fn is_over(self) -> bool {
        matches!(self, Self::Done | Self::Cancelled | Self::Failed)
    }
}

words!(Phase {
    Agreement = "agreement",
    Structure = "structure",
    People = "people",
    History = "history",
    Finishing = "finishing"
});

#[derive(Debug, Clone)]
pub(crate) struct Import {
    pub id: Uuid,
    pub state: ImportState,
    pub phase: Phase,
    pub bot_name: String,
    pub only_guild: Option<i64>,
    pub guild_id: Option<i64>,
    pub guild_name: String,
    pub owner_id: Option<i64>,
    pub space: String,
    pub agreed_at: Option<i64>,
    pub options: String,
    pub problem: Option<String>,
    pub problem_code: Option<String>,
    /// The bot's application, whose token this is.
    pub application: Option<i64>,
    pub has_token: bool,
    pub report: Option<String>,
    pub created_at: i64,
    pub finished_at: Option<i64>,
    pub active_ms: i64,
}

/// One difference between the two servers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Note {
    pub kind: &'static str,
    pub subject: String,
    pub detail: String,
    pub count: i64,
    /// Whether it adds to what was noted before; else it is the same finding again.
    pub adds: bool,
}

const COLUMNS: &str = "id, state, phase, bot_name, only_guild, guild_id, guild_name, owner_id, space, \
                       agreed_at, options, problem, problem_code, application, token IS NOT NULL AS has_token, \
                       report, created_at, finished_at, active_ms";

/// A copy that begins.
pub(crate) struct NewImport<'a> {
    pub bot_name: &'a str,
    pub application: i64,
    pub space: &'a str,
    pub only_guild: Option<i64>,
}

fn import_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<Import> {
    Ok(Import {
        id: row.try_get("id")?,
        state: ImportState::parse(row.try_get("state")?)?,
        phase: Phase::parse(row.try_get("phase")?)?,
        bot_name: row.try_get("bot_name")?,
        only_guild: row.try_get("only_guild")?,
        guild_id: row.try_get("guild_id")?,
        guild_name: row.try_get("guild_name")?,
        owner_id: row.try_get("owner_id")?,
        space: row.try_get("space")?,
        agreed_at: row.try_get("agreed_at")?,
        options: row.try_get("options")?,
        problem: row.try_get("problem")?,
        problem_code: row.try_get("problem_code")?,
        application: row.try_get("application")?,
        has_token: row.try_get("has_token")?,
        report: row.try_get("report")?,
        created_at: row.try_get("created_at")?,
        finished_at: row.try_get("finished_at")?,
        active_ms: row.try_get("active_ms")?,
    })
}

impl Store {
    /// `None` when another copy is not over yet.
    pub(crate) async fn create_discord_import(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        (token, new): (&str, NewImport<'_>),
    ) -> anyhow::Result<Option<Uuid>> {
        let id = Uuid::now_v7();
        let sealed = self.data_key.seal(TOKEN, token)?;
        let now = now_ms();
        let made = sqlx::query(
            "INSERT INTO discord_imports (id, state, token, bot_name, space, only_guild, application, started_by, created_at, updated_at)
             SELECT ?1, 'waiting', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8
              WHERE NOT EXISTS (SELECT 1 FROM discord_imports
                                 WHERE state IN ('waiting', 'ready', 'running', 'paused'))",
        )
        .bind(id)
        .bind(sealed)
        .bind(new.bot_name)
        .bind(new.space)
        .bind(new.only_guild)
        .bind(new.application)
        .bind(by)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok((made.rows_affected() == 1).then_some(id))
    }

    pub(crate) async fn discord_import(&self, id: Uuid) -> anyhow::Result<Option<Import>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_imports WHERE id = ?");
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(id)
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(import_of).transpose()
    }

    /// The one that is not over, or else the last one.
    pub(crate) async fn latest_discord_import(&self) -> anyhow::Result<Option<Import>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_imports ORDER BY created_at DESC, id DESC LIMIT 1"
        );
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(import_of).transpose()
    }

    /// The last copy with a report, of a server that is still here; without any report the last
    /// that got as far as messages.
    pub(crate) async fn last_copy_from_discord(&self) -> anyhow::Result<Option<Import>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_imports i
              WHERE state IN ('done', 'cancelled', 'failed')
                AND (report IS NOT NULL OR phase NOT IN ('agreement', 'structure', 'people'))
                AND EXISTS (SELECT 1 FROM discord_channels d WHERE d.guild_id = i.guild_id)
              ORDER BY report IS NULL, created_at DESC, id DESC LIMIT 1"
        );
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(import_of).transpose()
    }

    /// The bot token while the copy is not over.
    pub(crate) async fn discord_import_token(&self, id: Uuid) -> anyhow::Result<Option<String>> {
        let sealed: Option<Option<String>> =
            sqlx::query_scalar("SELECT token FROM discord_imports WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.pool)
                .await?;
        sealed
            .flatten()
            .map(|sealed| self.data_key.open(TOKEN, &sealed))
            .transpose()
    }

    /// The owner agreed: which server it is, who owns it and what it is called.
    pub(crate) async fn agree_discord_import(
        &self,
        id: Uuid,
        guild: (i64, &str),
        owner: i64,
        agreed_at: i64,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_imports SET state = 'ready', phase = 'structure', guild_id = ?, guild_name = ?,
                    owner_id = ?, agreed_at = ?, updated_at = ?
              WHERE id = ? AND state = 'waiting'",
        )
        .bind(guild.0)
        .bind(guild.1)
        .bind(owner)
        .bind(agreed_at)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    pub(crate) async fn set_discord_import_options(
        &self,
        id: Uuid,
        options: &str,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_imports SET options = ?, updated_at = ? WHERE id = ?")
            .bind(options)
            .bind(now_ms())
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// What the first start says to copy, and that a new copy looks at channels again. False once
    /// the copy began, for its options are settled then.
    pub(crate) async fn prepare_discord_import(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
        (options, looks_again): (&str, bool),
    ) -> anyhow::Result<bool> {
        let guild: Option<Option<i64>> = sqlx::query_scalar(
            "UPDATE discord_imports SET options = ?, updated_at = ?
              WHERE id = ? AND state = 'ready' RETURNING guild_id",
        )
        .bind(options)
        .bind(now_ms())
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(guild) = guild else {
            return Ok(false);
        };
        if let Some(guild) = guild {
            reopen(&mut tx, guild, looks_again).await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// Forgets a token Discord refused. A copy that ran waits for another; the rest stay where they are.
    pub(crate) async fn refuse_discord_token(
        &self,
        id: Uuid,
        (code, problem): (&str, &str),
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_imports SET state = CASE state WHEN 'running' THEN 'paused' ELSE state END,
                    token = NULL, problem_code = ?, problem = ?, updated_at = ?
              WHERE id = ? AND token IS NOT NULL AND state IN ('waiting', 'ready', 'running', 'paused')",
        )
        .bind(code)
        .bind(problem)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Another token of the same bot, for a copy that waits for one.
    pub(crate) async fn renew_discord_token(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
        token: &str,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_imports SET token = ?, problem_code = NULL, problem = NULL, updated_at = ?
              WHERE id = ? AND token IS NULL AND state IN ('waiting', 'ready', 'paused')",
        )
        .bind(self.data_key.seal(TOKEN, token)?)
        .bind(now_ms())
        .bind(id)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    /// Somebody still waits for the owner; false once there is an answer.
    pub(crate) async fn renew_discord_code(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_imports SET problem_code = NULL, problem = NULL, updated_at = ?
              WHERE id = ? AND state = 'waiting'",
        )
        .bind(now_ms())
        .bind(id)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    /// Only what is not over can run; `None` when it is, or else the options it runs with. Files
    /// that failed get another chance.
    pub(crate) async fn run_discord_import(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
    ) -> anyhow::Result<Option<String>> {
        let options: Option<String> = sqlx::query_scalar(
            "UPDATE discord_imports SET state = 'running', problem_code = NULL, problem = NULL, updated_at = ?
              WHERE id = ? AND token IS NOT NULL AND state IN ('ready', 'running', 'paused')
             RETURNING options",
        )
        .bind(now_ms())
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
        if options.is_some() {
            retry_files(&mut tx).await?;
        }
        tx.commit().await?;
        Ok(options)
    }

    /// Pauses a copy that runs, and leaves one alone that says something else by now.
    pub(crate) async fn pause_discord_import(
        &self,
        id: Uuid,
        problem: Option<(&str, &str)>,
    ) -> anyhow::Result<bool> {
        let turn = self.turn().await?;
        self.pause_discord_import_in(turn, id, problem).await
    }

    pub(crate) async fn pause_discord_import_in(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
        problem: Option<(&str, &str)>,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_imports SET state = 'paused', problem_code = ?, problem = ?, updated_at = ?
              WHERE id = ? AND state = 'running'",
        )
        .bind(problem.map(|(code, _)| code))
        .bind(problem.map(|(_, words)| words))
        .bind(now_ms())
        .bind(id)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    /// Returns once whatever is being written is in, or given up.
    pub(crate) async fn wait_for_writers(&self) -> anyhow::Result<()> {
        self.begin_write().await?.rollback().await?;
        Ok(())
    }

    pub(crate) async fn set_discord_import_phase(
        &self,
        id: Uuid,
        phase: Phase,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_imports SET phase = ?, updated_at = ? WHERE id = ?")
            .bind(phase.as_str())
            .bind(now_ms())
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub(crate) async fn add_discord_import_time(&self, id: Uuid, ms: i64) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_imports SET active_ms = active_ms + ?, updated_at = ? WHERE id = ?",
        )
        .bind(ms)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Ends it for good; the token goes in the same step.
    pub(crate) async fn end_discord_import(
        &self,
        id: Uuid,
        state: ImportState,
        problem: Option<(&str, &str)>,
        report: Option<&str>,
    ) -> anyhow::Result<bool> {
        let turn = self.turn().await?;
        let end = (state, problem, report);
        self.end_discord_import_in(turn, id, end).await
    }

    pub(crate) async fn end_discord_import_in(
        &self,
        Turn { mut tx, .. }: Turn,
        id: Uuid,
        (state, problem, report): (ImportState, Option<(&str, &str)>, Option<&str>),
    ) -> anyhow::Result<bool> {
        debug_assert!(state.is_over());
        let now = now_ms();
        let done = sqlx::query(
            "UPDATE discord_imports SET state = ?1, problem = ?2, problem_code = ?6, report = COALESCE(?3, report),
                    token = NULL, updated_at = ?4, finished_at = ?4
              WHERE id = ?5 AND state IN ('waiting', 'ready', 'running', 'paused')",
        )
        .bind(state.as_str())
        .bind(problem.map(|(_, words)| words))
        .bind(report)
        .bind(now)
        .bind(id)
        .bind(problem.map(|(code, _)| code))
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    /// [`Self::end_discord_import`] as failed, if nothing happened with it since `since`.
    /// One that still runs only waits for this server to start again.
    pub(crate) async fn expire_discord_import(
        &self,
        id: Uuid,
        since: i64,
        (code, problem): (&str, &str),
    ) -> anyhow::Result<bool> {
        let now = now_ms();
        let done = sqlx::query(
            "UPDATE discord_imports SET state = 'failed', problem = ?1, problem_code = ?5, token = NULL,
                    updated_at = ?2, finished_at = ?2
              WHERE id = ?3 AND updated_at < ?4 AND state IN ('waiting', 'ready', 'paused')",
        )
        .bind(problem)
        .bind(now)
        .bind(id)
        .bind(since)
        .bind(code)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Adds differences to the report.
    pub(crate) async fn note_discord_import(&self, id: Uuid, notes: &[Note]) -> anyhow::Result<()> {
        if notes.is_empty() {
            return Ok(());
        }
        let mut tx = self.begin_write().await?;
        write_notes(&mut tx, id, notes).await?;
        tx.commit().await?;
        Ok(())
    }

    pub(crate) async fn discord_import_notes(
        &self,
        id: Uuid,
    ) -> anyhow::Result<Vec<(String, String, String, i64)>> {
        let rows = sqlx::query_as(
            "SELECT kind, subject, detail, count FROM discord_import_notes WHERE import_id = ? ORDER BY kind, subject",
        )
        .bind(id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }
}

pub(super) async fn write_notes(
    conn: &mut sqlx::SqliteConnection,
    id: Uuid,
    notes: &[Note],
) -> anyhow::Result<()> {
    // Two channels of one name found in one go are two; the same finding in a later step is not.
    let mut together: BTreeMap<(&str, &str), Note> = BTreeMap::new();
    for note in notes {
        let known = together.entry((note.kind, &note.subject));
        known
            .and_modify(|known| known.count += note.count)
            .or_insert_with(|| note.clone());
    }
    for note in together.into_values() {
        sqlx::query(
            "INSERT INTO discord_import_notes (import_id, kind, subject, detail, count) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT DO UPDATE SET detail = excluded.detail,
                 count = CASE WHEN ?6 THEN count + excluded.count ELSE MAX(count, excluded.count) END",
        )
        .bind(id)
        .bind(note.kind)
        .bind(&note.subject)
        .bind(&note.detail)
        .bind(note.count)
        .bind(note.adds)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}
