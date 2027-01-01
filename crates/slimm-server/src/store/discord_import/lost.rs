// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The line under a copied message that names the files which could not be fetched. What it
//! names is kept beside the message, so that a later copy that brings one takes the name out.

use std::borrow::Cow;
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sqlx::{Sqlite, SqliteConnection, Transaction};
use uuid::Uuid;

use super::Origin;
use super::pages::PlacedMessage;
use crate::ids::{ChannelId, MessageId};
use crate::store::now_ms;

/// Under which key the extras of a message keep it.
pub(super) const LOST: &str = "lost_files";
/// So many names are written out; the rest is counted.
const NAMED: usize = 5;

#[derive(Debug, Default, Serialize, Deserialize)]
struct Record {
    /// Names by the place of the file in its message.
    names: BTreeMap<i64, String>,
    line: String,
}

/// What became of one file.
#[derive(Debug, Clone, Copy)]
pub(super) enum Lost {
    Failed,
    Came,
}

fn record_of(extras: &Map<String, Value>) -> Record {
    let kept = extras.get(LOST).cloned();
    kept.and_then(|kept| serde_json::from_value(kept).ok())
        .unwrap_or_default()
}

fn line_of(names: &BTreeMap<i64, String>, from: Origin) -> String {
    if names.is_empty() {
        return String::new();
    }
    let named: Vec<_> = names
        .values()
        .take(NAMED)
        .map(|name| slimm_slack_reader::plain(name, false))
        .collect();
    let mut all = named.join(", ");
    if names.len() > NAMED {
        all = format!("{all} and {} more", names.len() - NAMED);
    }
    format!("_{all} could not be copied from {}_", from.name())
}

/// `content` without `line`, when it still ends with it.
fn without_line<'a>(content: &'a str, line: &str) -> Option<&'a str> {
    let rest = content.strip_suffix(line).filter(|_| !line.is_empty())?;
    match rest {
        "" => Some(rest),
        rest => rest.strip_suffix('\n'),
    }
}

pub(super) fn with_line(content: &str, line: &str) -> String {
    match (content.is_empty(), line.is_empty()) {
        (_, true) => content.to_owned(),
        (true, false) => line.to_owned(),
        (false, false) => format!("{content}\n{line}"),
    }
}

/// `content` in two: what the message says, and the note with the newline before it.
pub(super) fn split_lost<'a>(content: &'a str, extras: &Map<String, Value>) -> (&'a str, &'a str) {
    let record = record_of(extras);
    match without_line(content, &record.line) {
        Some(words) => content.split_at(words.len()),
        None => (content, ""),
    }
}

/// An edit writes the message anew; its files are the same, so is what is missing of them.
pub(super) fn keep_lost(message: &mut PlacedMessage, old: Option<&str>) -> anyhow::Result<()> {
    let old: Option<Value> = old.map(serde_json::from_str).transpose()?;
    let Some(kept) = old.as_ref().and_then(|old| old.get(LOST)) else {
        return Ok(());
    };
    let line = kept["line"].as_str().unwrap_or("");
    message.content = with_line(&message.content, line);
    let mut extras: Map<String, Value> = match &message.extras {
        Some(extras) => serde_json::from_str(extras)?,
        None => Map::new(),
    };
    extras.insert(LOST.to_owned(), kept.clone());
    message.extras = Some(Value::Object(extras).to_string());
    Ok(())
}

/// Brings the line of one file's message up to date. Before the file's row is deleted.
pub(super) async fn tell_lost(
    conn: &mut Transaction<'_, Sqlite>,
    file: i64,
    origin: Origin,
    what: Lost,
) -> anyhow::Result<()> {
    type Told = (
        MessageId,
        ChannelId,
        i64,
        String,
        String,
        Option<String>,
        bool,
    );
    let row: Option<Told> = sqlx::query_as(
        "SELECT f.message_id, m.channel_id, f.position, f.filename, m.content, e.body,
                EXISTS (SELECT 1 FROM message_edits x WHERE x.message_id = m.id)
           FROM discord_import_files f JOIN messages m ON m.id = f.message_id
           LEFT JOIN imported_message_extras e ON e.message_id = m.id
          WHERE f.id = ? AND m.deleted_at IS NULL",
    )
    .bind(file)
    .fetch_optional(&mut **conn)
    .await?;
    let Some((message, channel, position, name, content, body, is_edited)) = row else {
        return Ok(());
    };
    let mut extras: Map<String, Value> = match &body {
        Some(body) => serde_json::from_str(body)?,
        None => Map::new(),
    };
    let mut record = record_of(&extras);
    match what {
        Lost::Failed => _ = record.names.insert(position, name),
        Lost::Came if record.names.remove(&position).is_none() => return Ok(()),
        Lost::Came => {}
    }
    let old = std::mem::replace(&mut record.line, line_of(&record.names, origin));
    // Text that was edited here gets no first line, and a line no longer at its end stays.
    let words = match without_line(&content, &old) {
        Some(words) => Some(Cow::Borrowed(words)),
        None => (old.is_empty() && !is_edited).then_some(Cow::Borrowed(content.as_str())),
    };
    let new = words.map(|words| with_line(&words, &record.line));
    match record.names.is_empty() {
        true => _ = extras.remove(LOST),
        false => _ = extras.insert(LOST.to_owned(), serde_json::to_value(&record)?),
    }
    keep_extras(conn, message.0, extras).await?;
    let Some(new) = new.filter(|new| *new != content) else {
        return Ok(());
    };
    sqlx::query("UPDATE messages SET content = ? WHERE id = ?")
        .bind(new)
        .bind(message)
        .execute(&mut **conn)
        .await?;
    crate::store::message_ops::insert_message_op(conn, channel, message, "edit", None, now_ms())
        .await?;
    Ok(())
}

async fn keep_extras(
    conn: &mut SqliteConnection,
    message: Uuid,
    extras: Map<String, Value>,
) -> anyhow::Result<()> {
    let sql = match extras.is_empty() {
        true => "DELETE FROM imported_message_extras WHERE message_id = ?1 AND ?2 IS NOT NULL",
        false => {
            "INSERT INTO imported_message_extras (message_id, body) VALUES (?1, ?2)
             ON CONFLICT (message_id) DO UPDATE SET body = excluded.body"
        }
    };
    sqlx::query(sql)
        .bind(message)
        .bind(Value::Object(extras).to_string())
        .execute(conn)
        .await?;
    Ok(())
}
