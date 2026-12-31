// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji, stickers and sounds of a copied Discord server as the Space's own. What the server has
//! is in `discord_objects`; what became of each is in `copied_expressions` (migration 0507). One
//! that came is never brought again, so what somebody removed or renamed here stays that way.

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use sqlx::{Row, SqliteConnection};
use uuid::Uuid;

use super::expression_places::{
    added_by_hand, is_out, is_settled, raise_limit, stays_when_the_server_goes,
};
use super::late_emoji::is_not_missed_any_more;
use super::structure::note_here;
use super::{STUBBORN, StoredFile, from_column, to_column};
use crate::emoji::{builtin::is_builtin_name, numbered_name};
use crate::hidden_chars::{draws_nothing, name_from_elsewhere};
use crate::soundboard::MAX_NAME_CHARS;
use crate::store::attachment_originals::insert_attachment;
use crate::store::emoji::is_taken;
use crate::store::{Store, now_ms};

const MINUTE_MS: i64 = 60_000;
const LONGEST_WAIT_MS: i64 = 24 * 60 * MINUTE_MS;
/// Then one that cannot be fetched is given up; with the growing waits, after four days.
const TRIES: i64 = 14;
const GIVEN_UP: &str = "Discord did not provide it for several days";
pub(crate) const NOT_YET: &str =
    "Discord did not provide it yet; this server retries automatically";

#[derive(Debug, Clone, Copy, PartialEq, Eq, sqlx::Type)]
#[sqlx(type_name = "TEXT", rename_all = "lowercase")]
pub(crate) enum Expression {
    Emoji,
    Sticker,
    Sound,
}

impl Expression {
    pub const ALL: [Self; 3] = [Self::Emoji, Self::Sticker, Self::Sound];

    /// As its list is called in `discord_objects`.
    pub(super) fn list(self) -> &'static str {
        match self {
            Self::Emoji => "emoji",
            Self::Sticker => "sticker",
            Self::Sound => "soundboard-sounds",
        }
    }
}

/// One of a server that is not here.
#[derive(Debug, Clone)]
pub(crate) struct Wanted {
    pub kind: Expression,
    pub guild: Snowflake,
    pub id: Snowflake,
    /// As Discord described it.
    pub raw: Value,
    tries: i64,
}

impl Wanted {
    pub fn name(&self) -> &str {
        self.raw["name"].as_str().unwrap_or_default()
    }

    /// It was asked for so often that a picture which stands still is better than none.
    pub fn is_stubborn(&self) -> bool {
        self.tries >= STUBBORN
    }
}

/// What is asked for in one go.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum When {
    /// Everything that is not given up, for a copy that waits for it.
    Now,
    /// What is due.
    Due,
}

/// An emoji to add under the id its Discord number gives.
pub(crate) struct NewEmoji<'a> {
    pub guild: Snowflake,
    /// `None` for one of Slack, whose report is written by the copy.
    pub kind: Option<Expression>,
    pub number: Snowflake,
    pub id: Uuid,
    pub name: &'a str,
    pub file: &'a StoredFile,
    pub is_moving: bool,
}

pub(crate) struct NewSound<'a> {
    pub guild: Snowflake,
    pub number: Snowflake,
    pub id: Uuid,
    pub name: &'a str,
    pub file: &'a StoredFile,
    pub duration_ms: i64,
    pub volume: f64,
    /// Discord's number of an emoji of the server, or else a standard one.
    pub custom_emoji: Option<Snowflake>,
    pub emoji: Option<&'a str>,
}

/// Where each is with its number: a list from before 0507 has sounds under made-up ones.
pub(super) const NUMBER: &str = "CASE o.kind WHEN 'soundboard-sounds' \
                      THEN CAST(json_extract(o.raw, '$.sound_id') AS INTEGER) ELSE o.snowflake END";

impl Store {
    /// Those of a server that are not here and never were, the oldest first.
    pub(crate) async fn wanted_expressions(
        &self,
        guild: Snowflake,
        kind: Expression,
        when: When,
    ) -> anyhow::Result<Vec<Wanted>> {
        let sql = format!(
            "SELECT {NUMBER} AS number, MAX(o.raw) AS raw, COALESCE(c.tries, 0) AS tries FROM discord_objects o
              LEFT JOIN copied_expressions c ON c.kind = ?1 AND c.snowflake = {NUMBER}
              WHERE o.guild_id = ?2 AND o.kind = ?3 AND number > 0
                AND (c.state IS NULL OR c.state = 'later' AND (?4 OR c.next_try_at <= ?5))
                AND NOT EXISTS (SELECT 1 FROM discord_objects h
                                 WHERE h.kind = 'emoji_here' AND h.snowflake = o.snowflake AND o.kind = 'emoji')
              GROUP BY number ORDER BY tries, number"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(kind)
            .bind(to_column(guild))
            .bind(kind.list())
            .bind(when == When::Now)
            .bind(now_ms())
            .fetch_all(&self.pool)
            .await?;
        rows.iter()
            .map(|row| {
                Ok(Wanted {
                    kind,
                    guild,
                    id: from_column(row.try_get("number")?),
                    raw: serde_json::from_str(row.try_get("raw")?)?,
                    tries: row.try_get("tries")?,
                })
            })
            .collect()
    }

    /// A new copy asks again for what an earlier one gave up.
    pub(crate) async fn want_expressions_again(&self, guild: Snowflake) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE copied_expressions SET state = 'later', tries = 0, next_try_at = 0
              WHERE guild_id = ? AND state != 'here'",
        )
        .bind(to_column(guild))
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Servers whose copy was finished and is neither going on, being removed, nor forbidden since.
    pub(crate) async fn guilds_with_expressions(&self) -> anyhow::Result<Vec<Snowflake>> {
        let guilds: Vec<i64> = sqlx::query_scalar(
            "SELECT DISTINCT i.guild_id FROM discord_imports i
              WHERE i.origin = 'discord' AND i.state = 'done' AND i.guild_id IS NOT NULL
                AND NOT EXISTS (SELECT 1 FROM discord_imports l WHERE l.guild_id = i.guild_id
                     AND (l.state IN ('ready', 'running', 'paused')
                          OR l.created_at > i.created_at
                             AND l.problem_code IN ('owner_stopped', 'bot_removed', 'owner_changed')))
                AND NOT EXISTS (SELECT 1 FROM discord_removals r
                                 WHERE r.guild_id = i.guild_id AND r.finished_at IS NULL)",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(guilds.into_iter().map(from_column).collect())
    }

    /// Adds an emoji under the first name that is free, and says which; `None` when it was here
    /// before or its server is out. An administrator's limit rises with it. The same picture that
    /// somebody added here under this name is it already, and stays theirs.
    pub(crate) async fn place_copied_emoji(
        &self,
        new: &NewEmoji<'_>,
    ) -> anyhow::Result<Option<String>> {
        let mut tx = self.begin_write().await?;
        if is_settled(&mut tx, ("emoji_here", new.guild), (new.kind, new.number)).await? {
            return Ok(None);
        }
        let otherwise = match new.kind {
            Some(Expression::Sticker) => "sticker",
            _ => "emoji",
        };
        if let Some(kind) = new.kind {
            let name = numbered_name(new.name, otherwise, 1);
            if let Some(theirs) = added_by_hand(&mut tx, &name, &new.file.sha256).await? {
                note_here(&mut tx, ("emoji_here", new.guild), new.number, theirs).await?;
                stays_when_the_server_goes(&mut tx, new.number).await?;
                is_here(&mut tx, (kind, new.guild), new.number, &name).await?;
                let number = (new.guild, new.number);
                is_not_missed_any_more(&mut tx, number, theirs, new.file).await?;
                tx.commit().await?;
                return Ok(Some(name));
            }
        }
        let mut n = 1;
        let name = loop {
            let name = numbered_name(new.name, otherwise, n);
            if !is_builtin_name(&name) && !is_taken(&mut tx, &name).await? {
                break name;
            }
            n += 1;
        };
        let file = new.file;
        insert_attachment(
            &mut tx,
            &file.sha256,
            file.size,
            &file.content_type,
            &file.filename,
            None,
        )
        .await?;
        sqlx::query(
            "INSERT INTO custom_emoji (id, name, sha256, created_at, is_moving)
             VALUES (?, ?, ?, ?, ?) ON CONFLICT (id) DO NOTHING",
        )
        .bind(new.id)
        .bind(&name)
        .bind(&file.sha256)
        .bind(now_ms())
        .bind(new.is_moving)
        .execute(&mut *tx)
        .await?;
        raise_limit(&mut tx, new.guild).await?;
        note_here(&mut tx, ("emoji_here", new.guild), new.number, new.id).await?;
        if let Some(kind) = new.kind {
            is_here(&mut tx, (kind, new.guild), new.number, &name).await?;
        }
        let number = (new.guild, new.number);
        is_not_missed_any_more(&mut tx, number, new.id, file).await?;
        tx.commit().await?;
        Ok(Some(name))
    }

    /// The same for a clip of the soundboard. Neither the clips that are here nor their number
    /// stand in its way.
    pub(crate) async fn place_copied_sound(
        &self,
        new: &NewSound<'_>,
    ) -> anyhow::Result<Option<String>> {
        let mut tx = self.begin_write().await?;
        let sound = (Some(Expression::Sound), new.number);
        if is_settled(&mut tx, ("sound_here", new.guild), sound).await? {
            return Ok(None);
        }
        let mut n = 1;
        let name = loop {
            let name = clip_name(new.name, n);
            let is_free: bool = sqlx::query_scalar(
                "SELECT NOT EXISTS (SELECT 1 FROM soundboard_clips WHERE name = ?)",
            )
            .bind(&name)
            .fetch_one(&mut *tx)
            .await?;
            if is_free {
                break name;
            }
            n += 1;
        };
        let emoji = match new.custom_emoji {
            Some(number) => emoji_here(&mut tx, number).await?,
            None => new.emoji.map(str::to_owned),
        };
        let file = new.file;
        insert_attachment(
            &mut tx,
            &file.sha256,
            file.size,
            &file.content_type,
            &file.filename,
            None,
        )
        .await?;
        sqlx::query(
            "INSERT INTO soundboard_clips
                 (id, name, sha256, duration_ms, created_at, emoji, volume, is_copied)
             VALUES (?, ?, ?, ?, ?, ?, ?, 1) ON CONFLICT (id) DO NOTHING",
        )
        .bind(new.id)
        .bind(&name)
        .bind(&file.sha256)
        .bind(new.duration_ms)
        .bind(now_ms())
        .bind(emoji)
        .bind(new.volume)
        .execute(&mut *tx)
        .await?;
        note_here(&mut tx, ("sound_here", new.guild), new.number, new.id).await?;
        let kind = (Expression::Sound, new.guild);
        is_here(&mut tx, kind, new.number, &name).await?;
        tx.commit().await?;
        Ok(Some(name))
    }

    /// One that did not come. With `is_final` it never will, else it is asked for again, a little
    /// later each time. Nothing is written of a server that was taken out meanwhile.
    pub(crate) async fn miss_expression(
        &self,
        wanted: &Wanted,
        (why, is_final): (&str, bool),
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        if is_out(&mut tx, wanted.guild, wanted.kind).await? {
            return Ok(());
        }
        let tries: i64 = sqlx::query_scalar(
            "INSERT INTO copied_expressions (kind, snowflake, guild_id, state, problem, tries)
             VALUES (?1, ?2, ?3, CASE WHEN ?5 THEN 'never' ELSE 'later' END, ?4, 1)
             ON CONFLICT DO UPDATE SET tries = tries + 1, state = excluded.state,
                    problem = excluded.problem WHERE state != 'here'
             RETURNING tries",
        )
        .bind(wanted.kind)
        .bind(to_column(wanted.id))
        .bind(to_column(wanted.guild))
        .bind(why)
        .bind(is_final)
        .fetch_optional(&mut *tx)
        .await?
        .unwrap_or(0);
        let wait = (MINUTE_MS << tries.clamp(0, 20)).min(LONGEST_WAIT_MS);
        sqlx::query(
            "UPDATE copied_expressions SET next_try_at = ?1,
                    state = CASE WHEN tries >= ?2 THEN 'never' ELSE state END,
                    problem = CASE WHEN tries >= ?2 AND problem = ?6 THEN ?3 ELSE problem END
              WHERE kind = ?4 AND snowflake = ?5 AND state != 'here'",
        )
        .bind(now_ms() + wait)
        .bind(TRIES)
        .bind(GIVEN_UP)
        .bind(wanted.kind)
        .bind(to_column(wanted.id))
        .bind(NOT_YET)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Takes the copied clips of a server out again.
    pub(crate) async fn remove_copied_sounds(&self, guild: i64) -> anyhow::Result<()> {
        let ids: Vec<String> = sqlx::query_scalar(
            "SELECT json_extract(raw, '$.id') FROM discord_objects
              WHERE kind = 'sound_here' AND guild_id = ?",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        for id in ids.iter().filter_map(|id| Uuid::parse_str(id).ok()) {
            self.delete_sound_clip(crate::ids::SoundClipId(id)).await?;
        }
        Ok(())
    }
}

/// The `n`th name to try for a sound of Discord's, short enough for a clip.
pub(super) fn clip_name(sent: &str, n: usize) -> String {
    let end = if n > 1 {
        format!(" {n}")
    } else {
        String::new()
    };
    let name = name_from_elsewhere(sent, MAX_NAME_CHARS - end.len());
    let name = match draws_nothing(&name) {
        true => "sound",
        false => name.trim_end(),
    };
    format!("{name}{end}")
}

async fn is_here(
    conn: &mut SqliteConnection,
    (kind, guild): (Expression, Snowflake),
    number: Snowflake,
    name: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO copied_expressions (kind, snowflake, guild_id, state, name)
         VALUES (?, ?, ?, 'here', ?)
         ON CONFLICT DO UPDATE SET state = 'here', name = excluded.name, problem = NULL",
    )
    .bind(kind)
    .bind(to_column(number))
    .bind(to_column(guild))
    .bind(name)
    .execute(conn)
    .await?;
    Ok(())
}

/// The id of a copied emoji, as a clip holds it, while the emoji is here.
async fn emoji_here(
    conn: &mut SqliteConnection,
    number: Snowflake,
) -> anyhow::Result<Option<String>> {
    let id: Option<String> = sqlx::query_scalar(
        "SELECT json_extract(raw, '$.id') FROM discord_objects WHERE kind = 'emoji_here' AND snowflake = ?",
    )
    .bind(to_column(number))
    .fetch_optional(&mut *conn)
    .await?;
    let Some(id) = id.and_then(|id| Uuid::parse_str(&id).ok()) else {
        return Ok(None);
    };
    let is_here: bool =
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM custom_emoji WHERE id = ?)")
            .bind(id)
            .fetch_one(conn)
            .await?;
    Ok(is_here.then(|| id.to_string()))
}

#[cfg(test)]
mod tests {
    use super::clip_name;

    #[test]
    fn a_clip_has_a_name_that_fits_whatever_discord_called_it() {
        assert_eq!(clip_name(" air\u{200b}horn ", 1), "airhorn");
        assert_eq!(clip_name(&"x".repeat(32), 12).chars().count(), 32);
        assert_eq!(clip_name("\u{200b}", 2), "sound 2");
    }
}
