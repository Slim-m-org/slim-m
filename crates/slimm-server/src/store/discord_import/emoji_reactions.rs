// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions of a copied message whose emoji were not here when it was copied.

use std::collections::HashMap;

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::id as number_of;
use sqlx::{QueryBuilder, Sqlite, Transaction};

use super::CopiedEmojiRow;
use super::late_emoji::OwnOfMessage;
use crate::http::reaction_key;
use crate::ids::{ChannelId, MessageId};

/// Adds the reactions of a message whose emoji were not here when it was copied, each in its
/// place, and gives those of an emoji that came late to it. The channel, if anything changed.
pub(super) async fn bring_reactions(
    tx: &mut Transaction<'_, Sqlite>,
    (message, sent): (MessageId, &[Value]),
    own: &OwnOfMessage<'_>,
    known: &HashMap<Snowflake, CopiedEmojiRow>,
) -> anyhow::Result<Option<ChannelId>> {
    let has_moved = own.take_reactions(tx, message).await?;
    if !bring_missing(tx, (message, sent), own, known).await? && !has_moved {
        return Ok(None);
    }
    let channel = sqlx::query_scalar("SELECT channel_id FROM messages WHERE id = ?");
    Ok(channel.bind(message).fetch_optional(&mut **tx).await?)
}

async fn bring_missing(
    tx: &mut Transaction<'_, Sqlite>,
    (message, sent): (MessageId, &[Value]),
    own: &OwnOfMessage<'_>,
    known: &HashMap<Snowflake, CopiedEmojiRow>,
) -> anyhow::Result<bool> {
    if known.is_empty() && !own.has_late() || sent.is_empty() {
        return Ok(false);
    }
    let here: Vec<String> =
        sqlx::query_scalar("SELECT emoji FROM imported_reactions WHERE message_id = ?")
            .bind(message)
            .fetch_all(&mut **tx)
            .await?;
    let mut keys = Vec::new();
    let (mut were_here, mut missing) = (Vec::new(), Vec::new());
    for reaction in sent {
        let emoji = &reaction["emoji"];
        let count = reaction["count"].as_i64().unwrap_or(0);
        let Some(id) = number_of(&emoji["id"]) else {
            let key = emoji["name"].as_str().and_then(reaction_key);
            if let Some(key) = key.filter(|_| count > 0) {
                were_here.push(key.clone());
                keys.push(key);
            }
            continue;
        };
        let is_late = own.late(id).is_some();
        let key = match (own.id(id), known.get(&id)) {
            (Some(own), _) => own.to_owned(),
            (None, Some(row)) => format!(":{}:", row.name),
            (None, None) => continue,
        };
        if count > 0 {
            if own.has(id) && !is_late {
                were_here.push(key.clone());
            } else if !here.contains(&key) && !own.has_reacted(id) {
                missing.push((key.clone(), count));
            }
        }
        keys.push(key);
    }
    let is_cleared = !were_here.is_empty() && !were_here.iter().any(|key| here.contains(key));
    sqlx::query(
        "UPDATE copied_emoji_uses SET has_reacted = 1 WHERE message_id = ?1 AND has_reacted = 0
            AND snowflake IN (SELECT value FROM json_each(?2))",
    )
    .bind(message)
    .bind(json!(reacted_with(sent, known)).to_string())
    .execute(&mut **tx)
    .await?;
    if missing.is_empty() || is_cleared {
        return Ok(false);
    }
    let mut query =
        QueryBuilder::new("INSERT INTO imported_reactions (message_id, emoji, count, position) ");
    query.push_values(&missing, |mut row, (key, count)| {
        row.push_bind(message).push_bind(key).push_bind(*count);
        row.push_bind(0_i64);
    });
    query.push(" ON CONFLICT DO NOTHING");
    query.build().execute(&mut **tx).await?;
    for (position, key) in keys.iter().enumerate() {
        sqlx::query(
            "UPDATE imported_reactions SET position = ? WHERE message_id = ? AND emoji = ?",
        )
        .bind(position as i64)
        .bind(message)
        .bind(key)
        .execute(&mut **tx)
        .await?;
    }
    Ok(true)
}

fn reacted_with(sent: &[Value], known: &HashMap<Snowflake, CopiedEmojiRow>) -> Vec<i64> {
    let ids = sent.iter().filter_map(|r| number_of(&r["emoji"]["id"]));
    ids.filter_map(|id| Some(known.get(&id)?.snowflake))
        .collect()
}
