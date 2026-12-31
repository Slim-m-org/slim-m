// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The link itself: its state, its sealed token and how far it has heard.

use sqlx::Row;
use uuid::Uuid;

use super::channels::Mode;
use crate::ids::UserId;
use crate::store::discord_import::words;
use crate::store::{Store, now_ms};

const TOKEN: &str = "discord-link-token";

words!(LinkState {
    Waiting = "waiting",
    Ready = "ready",
    Running = "running",
    Paused = "paused",
    Ended = "ended"
});

/// The side a change comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Side {
    Discord,
    Here,
}

/// The gateway session up to the last event that was dealt with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Cursor {
    pub session: String,
    pub url: String,
    pub seq: i64,
}

#[derive(Debug, Clone)]
pub(crate) struct Link {
    pub id: Uuid,
    pub state: LinkState,
    pub bot_id: i64,
    pub bot_name: String,
    pub only_guild: Option<i64>,
    pub guild_id: Option<i64>,
    pub guild_name: String,
    pub owner_id: Option<i64>,
    pub space: String,
    pub agreed_at: Option<i64>,
    /// What a channel does that joins from now on.
    pub mode: Mode,
    /// Whether the bot may use webhooks there at all.
    pub may_write: bool,
    /// The bot is the one of whoever hosts this Space.
    pub is_hosted: bool,
    /// It ended here, and the host has yet to hear of it.
    pub owes_end: bool,
    pub options: String,
    pub problem: Option<String>,
    pub cursor: Option<Cursor>,
    pub is_behind: bool,
    pub held_in: bool,
    pub held_out: bool,
    /// Only deletes that were held back still cross.
    pub is_ending: bool,
    /// How much was not carried because another bridge had it from here.
    pub repeats: i64,
    /// When Discord was surely heard last.
    pub heard_at: Option<i64>,
    pub knows_bans: bool,
    pub last_message_at: Option<i64>,
    /// When it first ran.
    pub started_at: Option<i64>,
    pub created_at: i64,
    pub ended_at: Option<i64>,
}

const COLUMNS: &str = "id, state, bot_id, bot_name, only_guild, guild_id, guild_name, owner_id, space, agreed_at, \
                       mode, may_write, is_hosted, owes_end, options, problem, session, session_url, session_seq, is_behind, held_in, held_out, \
                       is_ending, repeats, heard_at, knows_bans, last_message_at, started_at, \
                       created_at, ended_at";

fn link_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<Link> {
    let session: Option<String> = row.try_get("session")?;
    let url: Option<String> = row.try_get("session_url")?;
    let seq = row.try_get("session_seq")?;
    Ok(Link {
        id: row.try_get("id")?,
        state: LinkState::parse(row.try_get("state")?)?,
        bot_id: row.try_get("bot_id")?,
        bot_name: row.try_get("bot_name")?,
        only_guild: row.try_get("only_guild")?,
        guild_id: row.try_get("guild_id")?,
        guild_name: row.try_get("guild_name")?,
        owner_id: row.try_get("owner_id")?,
        space: row.try_get("space")?,
        agreed_at: row.try_get("agreed_at")?,
        mode: Mode::parse(row.try_get("mode")?)?,
        may_write: row.try_get("may_write")?,
        is_hosted: row.try_get("is_hosted")?,
        owes_end: row.try_get("owes_end")?,
        options: row.try_get("options")?,
        problem: row.try_get("problem")?,
        cursor: session
            .zip(url)
            .map(|(session, url)| Cursor { session, url, seq }),
        is_behind: row.try_get("is_behind")?,
        held_in: row.try_get("held_in")?,
        held_out: row.try_get("held_out")?,
        is_ending: row.try_get("is_ending")?,
        repeats: row.try_get("repeats")?,
        heard_at: row.try_get("heard_at")?,
        knows_bans: row.try_get("knows_bans")?,
        last_message_at: row.try_get("last_message_at")?,
        started_at: row.try_get("started_at")?,
        created_at: row.try_get("created_at")?,
        ended_at: row.try_get("ended_at")?,
    })
}

/// Who begins a link, and with which bot.
pub(crate) struct NewLink<'a> {
    pub by: UserId,
    pub token: &'a str,
    pub bot: (i64, &'a str),
    pub space: &'a str,
    pub only_guild: Option<i64>,
    pub mode: Mode,
    pub is_hosted: bool,
}

impl Store {
    /// `None` when another link has not ended.
    pub(crate) async fn create_discord_link(
        &self,
        new: &NewLink<'_>,
    ) -> anyhow::Result<Option<Uuid>> {
        let id = Uuid::now_v7();
        let sealed = self.data_key.seal(TOKEN, new.token)?;
        let made = sqlx::query(
            "INSERT INTO discord_links (id, state, token, bot_id, bot_name, space, only_guild, started_by, created_at, updated_at, mode, is_hosted)
             VALUES (?1, 'waiting', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, ?9, ?10) ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(sealed)
        .bind(new.bot.0)
        .bind(new.bot.1)
        .bind(new.space)
        .bind(new.only_guild)
        .bind(new.by)
        .bind(now_ms())
        .bind(new.mode.as_str())
        .bind(new.is_hosted)
        .execute(&self.writer)
        .await?;
        if made.rows_affected() == 0 {
            return Ok(None);
        }
        self.seen_discord_link.is_there();
        // Nothing of the last one waits for a choice any more, see `Links::begin`.
        sqlx::query("UPDATE discord_links SET held_in = 0 WHERE state = 'ended' AND held_in = 1")
            .execute(&self.writer)
            .await?;
        Ok(Some(id))
    }

    /// The one that has not ended, or else the last one.
    pub(crate) async fn latest_discord_link(&self) -> anyhow::Result<Option<Link>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_links ORDER BY state = 'ended', created_at DESC, id DESC LIMIT 1"
        );
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(link_of).transpose()
    }

    pub(crate) async fn discord_link_token(&self, id: Uuid) -> anyhow::Result<Option<String>> {
        let sealed: Option<Option<String>> =
            sqlx::query_scalar("SELECT token FROM discord_links WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.pool)
                .await?;
        sealed
            .flatten()
            .map(|sealed| self.data_key.open(TOKEN, &sealed))
            .transpose()
    }

    /// The owner agreed: which server it is, who owns it and what it is called.
    pub(crate) async fn agree_discord_link(
        &self,
        id: Uuid,
        (guild, name): (i64, &str),
        (owner, at): (i64, i64),
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_links SET state = 'ready', guild_id = ?, guild_name = ?, owner_id = ?, agreed_at = ?,
                    updated_at = ? WHERE id = ? AND state = 'waiting'",
        )
        .bind(guild)
        .bind(name)
        .bind(owner)
        .bind(at)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    pub(crate) async fn set_discord_link_options(
        &self,
        id: Uuid,
        options: &str,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET options = ?, updated_at = ? WHERE id = ?")
            .bind(options)
            .bind(now_ms())
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Moves between states that are not the end; false when it has ended.
    pub(crate) async fn set_discord_link_state(
        &self,
        id: Uuid,
        state: LinkState,
        problem: Option<&str>,
    ) -> anyhow::Result<bool> {
        debug_assert!(state != LinkState::Ended);
        let done = sqlx::query(
            "UPDATE discord_links SET state = ?1, problem = ?2, updated_at = ?3,
                    started_at = CASE ?1 WHEN 'running' THEN COALESCE(started_at, ?3) ELSE started_at END
              WHERE id = ?4 AND state != 'ended'",
        )
        .bind(state.as_str())
        .bind(problem)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Everything up to this event of the session was dealt with.
    pub(crate) async fn heard_from_discord(&self, id: Uuid, cursor: &Cursor) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_links SET session = ?1, session_url = ?2, session_seq = ?3
              WHERE id = ?4 AND (session IS NOT ?1 OR session_seq < ?3)",
        )
        .bind(&cursor.session)
        .bind(&cursor.url)
        .bind(cursor.seq)
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The live line stands at this moment.
    pub(crate) async fn hears_discord(&self, id: Uuid) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET heard_at = ? WHERE id = ?")
            .bind(now_ms())
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Something was left out because another bridge had it from here. Returns how often by now.
    pub(crate) async fn count_discord_repeat(&self, id: Uuid) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "UPDATE discord_links SET repeats = repeats + 1 WHERE id = ? RETURNING repeats",
        )
        .bind(id)
        .fetch_one(&self.writer)
        .await?)
    }

    /// The whole list of bans was read.
    pub(crate) async fn knows_discord_bans(&self, id: Uuid) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET knows_bans = 1 WHERE id = ?")
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// A new session began, so what was said before it has to be read, or was.
    pub(crate) async fn set_discord_link_behind(
        &self,
        id: Uuid,
        is_behind: bool,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET is_behind = ? WHERE id = ?")
            .bind(is_behind)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Ends it for good. The token, the session and everything that waited go in the same step;
    /// the pairs stay, so that a later link or copy knows its own messages. Deletes of Discord
    /// that are held back stay as well until somebody decided about them.
    pub(crate) async fn end_discord_link(
        &self,
        id: Uuid,
        problem: Option<&str>,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let done = sqlx::query(
            "UPDATE discord_links SET state = 'ended', problem = ?1, is_ending = 0, token = NULL, session = NULL, session_url = NULL,
                    updated_at = ?2, ended_at = ?2 WHERE id = ?3 AND state != 'ended'",
        )
        .bind(problem)
        .bind(now_ms())
        .bind(id)
        .execute(&mut *tx)
        .await?;
        if done.rows_affected() == 1 {
            for sql in [
                "DELETE FROM discord_link_channels",
                "DELETE FROM discord_link_outbox",
                "DELETE FROM discord_link_notes WHERE is_gone = 0 OR NOT EXISTS (SELECT 1 FROM discord_links WHERE held_in = 1)",
                "UPDATE discord_links SET held_in = 0 WHERE NOT EXISTS (SELECT 1 FROM discord_link_notes)",
                "DELETE FROM discord_link_lately",
                "DELETE FROM discord_link_unsettled",
                "DELETE FROM discord_link_people",
                "DELETE FROM discord_link_echoes",
                "UPDATE discord_link_messages SET state = 'skipped', mark = NULL WHERE state = 'sending'",
            ] {
                sqlx::query(sql).execute(&mut *tx).await?;
            }
        }
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }
}
