// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the report of a copy says about emoji, stickers and sounds. It is read anew each time,
//! since some of them come long after the copy was done.

use sqlx::Row;

use super::Note;
use super::expressions::{Expression, NOT_YET, NUMBER, clip_name};
use crate::emoji::{loses_letters, numbered_name};
use crate::store::Store;

impl Store {
    /// What the report says about the emoji, stickers and sounds of a server, as it is now.
    pub(crate) async fn expression_notes(&self, guild: i64) -> anyhow::Result<Vec<Note>> {
        let mut notes = Vec::new();
        for kind in Expression::ALL {
            let sql = format!(
                "SELECT COALESCE(json_extract(o.raw, '$.name'), '') AS sent, c.name, c.problem,
                        CASE WHEN c.state IS NULL AND EXISTS (SELECT 1 FROM discord_objects h
                                  WHERE h.kind = 'emoji_here' AND h.snowflake = o.snowflake AND o.kind = 'emoji')
                             THEN 'here' ELSE COALESCE(c.state, 'later') END AS state
                   FROM discord_objects o
                   LEFT JOIN copied_expressions c ON c.kind = ?1 AND c.snowflake = {NUMBER}
                  WHERE o.guild_id = ?2 AND o.kind = ?3 AND {NUMBER} > 0
                  GROUP BY {NUMBER} ORDER BY sent, {NUMBER}"
            );
            let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
                .bind(kind)
                .bind(guild)
                .bind(kind.list())
                .fetch_all(&self.pool)
                .await?;
            let mut came = 0;
            for row in &rows {
                let (sent, state): (String, &str) = (row.try_get("sent")?, row.try_get("state")?);
                let here: Option<String> = row.try_get("name")?;
                if state != "here" {
                    let why: Option<String> = row.try_get("problem")?;
                    let why = why.unwrap_or_else(|| NOT_YET.to_owned());
                    notes.push(note(left_out(kind), sent, why, 1));
                    continue;
                }
                came += 1;
                let asked = match kind {
                    Expression::Sound => clip_name(&sent, 1),
                    // Its spaces always change, which is no news.
                    Expression::Sticker => numbered_name(&sent, "sticker", 1),
                    Expression::Emoji => sent.to_ascii_lowercase(),
                };
                let is_lost = kind == Expression::Sticker && loses_letters(&sent);
                let here = here.filter(|here| *here != asked || is_lost);
                notes.extend(here.map(|here| note(renamed(kind), sent, here, 1)));
            }
            if came > 0 {
                let (code, subject, what) = match kind {
                    Expression::Emoji => ("emoji_copied", "emoji", "came"),
                    Expression::Sticker => ("stickers_as_emoji", "stickers", "copied as emoji"),
                    Expression::Sound => ("sounds_copied", "soundboard-sounds", "came"),
                };
                notes.push(note(
                    code,
                    subject.to_owned(),
                    format!("{came} {what}"),
                    came,
                ));
            }
        }
        let limit: Option<(i64, i64)> =
            sqlx::query_as("SELECT was, raised FROM copied_emoji_limits WHERE guild_id = ?")
                .bind(guild)
                .fetch_optional(&self.pool)
                .await?;
        notes.extend(limit.map(|(was, raised)| {
            let detail = format!("from {was} to {raised}");
            note("emoji_limit_raised", "emoji".to_owned(), detail, 1)
        }));
        Ok(notes)
    }
}

fn note(kind: &'static str, subject: String, detail: String, count: i64) -> Note {
    Note {
        kind,
        subject,
        detail,
        count,
        adds: false,
    }
}

fn left_out(kind: Expression) -> &'static str {
    match kind {
        Expression::Emoji => "emoji_left_out",
        Expression::Sticker => "sticker_left_out",
        Expression::Sound => "sound_left_out",
    }
}

fn renamed(kind: Expression) -> &'static str {
    match kind {
        Expression::Emoji => "emoji_renamed",
        Expression::Sticker => "sticker_renamed",
        Expression::Sound => "sound_renamed",
    }
}
