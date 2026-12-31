// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of the copied server that came after its messages. Until then a message had each as one
//! of another server, under a name nobody can pick; once it is here both are one emoji, in what
//! was said and in the reactions.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use sqlx::{Sqlite, SqliteConnection, Transaction};
use uuid::Uuid;

use super::{StoredFile, from_column, to_column};
use crate::ids::MessageId;

/// Emoji that were copied as the Space's own, by Discord's number.
pub(super) struct OwnEmoji(HashMap<Snowflake, Own>);

struct Own {
    /// As the reactions that came with a message hold it.
    id: String,
    /// `None` for one that was removed here since.
    name: Option<String>,
}

pub(super) async fn own_emoji(conn: &mut SqliteConnection) -> anyhow::Result<OwnEmoji> {
    let rows: Vec<(i64, String, Option<String>)> = sqlx::query_as(
        "SELECT o.snowflake, o.raw ->> '$.id', e.name FROM discord_objects o
           LEFT JOIN custom_emoji e ON e.id = unhex(replace(o.raw ->> '$.id', '-', ''))
          WHERE o.kind = 'emoji_here'",
    )
    .fetch_all(conn)
    .await?;
    let rows = rows.into_iter();
    let own = rows.map(|(number, id, name)| (from_column(number), Own { id, name }));
    Ok(OwnEmoji(own.collect()))
}

/// How a message had an emoji before it was the Space's own.
struct Use {
    /// What it was called in the message.
    name: String,
    has_reacted: bool,
}

/// [`OwnEmoji`] as one message sees them. One that was removed here before the message had it stays
/// what it is there: an emoji of the copied messages alone.
pub(super) struct OwnOfMessage<'a> {
    all: &'a OwnEmoji,
    uses: HashMap<Snowflake, Use>,
}

/// An emoji of the Space that a message still has under another name.
pub(super) struct Late<'a> {
    id: &'a str,
    name: &'a str,
    before: &'a str,
}

impl Late<'_> {
    /// How text and the reactions of people here name it.
    pub fn key(&self) -> String {
        format!(":{}:", self.name)
    }
}

impl OwnEmoji {
    pub async fn for_message(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        message: MessageId,
    ) -> anyhow::Result<OwnOfMessage<'_>> {
        let uses: Vec<(i64, String, bool)> = sqlx::query_as(
            "SELECT u.snowflake, c.name, u.has_reacted
               FROM copied_emoji_uses u JOIN copied_emoji c ON c.snowflake = u.snowflake
              WHERE u.message_id = ?",
        )
        .bind(message)
        .fetch_all(&mut **tx)
        .await?;
        let uses = uses.into_iter();
        let uses = uses.map(|(id, name, has_reacted)| (from_column(id), Use { name, has_reacted }));
        Ok(OwnOfMessage {
            all: self,
            uses: uses.collect(),
        })
    }
}

impl OwnOfMessage<'_> {
    fn own(&self, id: Snowflake) -> Option<&Own> {
        let own = self.all.0.get(&id);
        own.filter(|own| own.name.is_some() || !self.uses.contains_key(&id))
    }

    pub fn has(&self, id: Snowflake) -> bool {
        self.own(id).is_some()
    }

    /// The key its reactions have that came with the message.
    pub fn id(&self, id: Snowflake) -> Option<&str> {
        self.own(id).map(|own| own.id.as_str())
    }

    pub fn late(&self, id: Snowflake) -> Option<Late<'_>> {
        let own = self.own(id)?;
        Some(Late {
            id: &own.id,
            name: own.name.as_deref()?,
            before: &self.uses.get(&id)?.name,
        })
    }

    fn all_late(&self) -> impl Iterator<Item = (Snowflake, Late<'_>)> {
        self.uses
            .keys()
            .filter_map(|id| Some((*id, self.late(*id)?)))
    }

    pub fn has_late(&self) -> bool {
        self.all_late().next().is_some()
    }

    /// Whether its reaction was brought once, so that one that is missing was taken away.
    pub fn has_reacted(&self, id: Snowflake) -> bool {
        self.uses.get(&id).is_some_and(|used| used.has_reacted)
    }

    /// Gives the reactions under the names from before to the emoji. Whether there were any.
    pub async fn take_reactions(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        message: MessageId,
    ) -> anyhow::Result<bool> {
        let mut moved = 0;
        for (_, late) in self.all_late() {
            let before = format!(":{}:", late.before);
            for (sql, key) in [
                (
                    "UPDATE OR IGNORE imported_reactions SET emoji = ?1 WHERE message_id = ?2 AND emoji = ?3",
                    late.id.to_owned(),
                ),
                (
                    "UPDATE OR IGNORE reactions SET emoji = ?1 WHERE message_id = ?2 AND emoji = ?3",
                    late.key(),
                ),
            ] {
                let done = sqlx::query(sql).bind(key).bind(message).bind(&before);
                moved += done.execute(&mut **tx).await?.rows_affected();
            }
            // Of somebody who had pressed both.
            sqlx::query("DELETE FROM reactions WHERE message_id = ? AND emoji = ?")
                .bind(message)
                .bind(&before)
                .execute(&mut **tx)
                .await?;
        }
        Ok(moved > 0)
    }

    /// The message has nothing under the names from before any more, but where somebody here wrote
    /// its text anew.
    pub async fn settle(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        message: MessageId,
    ) -> anyhow::Result<()> {
        for (id, late) in self.all_late() {
            sqlx::query(
                "DELETE FROM copied_emoji_uses WHERE snowflake = ?1 AND message_id = ?2
                    AND NOT EXISTS (SELECT 1 FROM messages WHERE id = ?2 AND instr(content, ?3))",
            )
            .bind(to_column(id))
            .bind(message)
            .bind(format!(":{}:", late.before))
            .execute(&mut **tx)
            .await?;
        }
        Ok(())
    }
}

/// Tells everything that waited for the emoji `number` that it is here: messages that have it under
/// another name are looked at again, and sounds that show it get it.
pub(super) async fn is_not_missed_any_more(
    conn: &mut SqliteConnection,
    (guild, number): (Snowflake, Snowflake),
    id: Uuid,
    file: &StoredFile,
) -> Result<(), sqlx::Error> {
    // Asking for the same picture under the other name would bring nothing new.
    sqlx::query("UPDATE copied_emoji SET sha256 = ?, is_gone = 0 WHERE snowflake = ?")
        .bind(&file.sha256)
        .bind(to_column(number))
        .execute(&mut *conn)
        .await?;
    sqlx::query(
        "INSERT INTO copied_emoji_work (message_id)
         SELECT message_id FROM copied_emoji_uses WHERE snowflake = ?
         ON CONFLICT DO UPDATE SET waits = 0",
    )
    .bind(to_column(number))
    .execute(&mut *conn)
    .await?;
    sqlx::query(
        "UPDATE soundboard_clips SET emoji = ?1 WHERE emoji IS NULL AND is_copied = 1 AND id IN
           (SELECT unhex(replace(h.raw ->> '$.id', '-', '')) FROM discord_objects s
              JOIN discord_objects h ON h.kind = 'sound_here'
                   AND h.snowflake = CAST(s.raw ->> '$.sound_id' AS INTEGER)
             WHERE s.kind = 'soundboard-sounds' AND s.guild_id = ?2
               AND CAST(s.raw ->> '$.emoji_id' AS INTEGER) = ?3)",
    )
    .bind(id.to_string())
    .bind(to_column(guild))
    .bind(to_column(number))
    .execute(conn)
    .await?;
    Ok(())
}
