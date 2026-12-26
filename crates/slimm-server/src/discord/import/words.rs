// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pages of messages with everything in them. With the Message Content Intent switched off Discord
//! sends messages without their text, files and cards, and no error.

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{Cursor, ReadError};

use super::job::Job;

/// Kinds that carry words: plain ones, replies and answers to commands.
const WITH_WORDS: [u64; 4] = [0, 19, 20, 23];
/// "The bot is thinking", which has no words yet.
const IS_LOADING: u64 = 1 << 7;
/// Whatever makes a message more than an empty line.
const PARTS: [&str; 8] = [
    "attachments",
    "embeds",
    "components",
    "sticker_items",
    "message_snapshots",
    "poll",
    "activity",
    "call",
];

/// Every reading of messages goes through here.
pub(super) async fn page(
    job: &Job,
    (channel, cursor): (Snowflake, Cursor),
    weight: u64,
) -> Result<Vec<Value>, ReadError> {
    let ask = || job.source.page(channel.0, cursor, weight);
    let found = job.patiently(ask).await?;
    if !job.source.is_live() || !are_missing(job, &found).await? {
        return Ok(found);
    }
    // They may have been left out a moment before the switch was on again.
    job.patiently(ask).await
}

/// Whether some message of these has nothing in it although Discord sends words, which hardly
/// any has. While it sends none this is an error.
pub(super) async fn are_missing(job: &Job, messages: &[Value]) -> Result<bool, ReadError> {
    if !messages.iter().any(is_blank) {
        return Ok(false);
    }
    match job.patiently(|| job.source.reads_content()).await? {
        true => Ok(true),
        false => Err(ReadError::NoContent),
    }
}

fn is_blank(message: &Value) -> bool {
    let is_nothing = |value: &Value| match value {
        Value::Null => true,
        Value::String(text) => text.is_empty(),
        Value::Array(items) => items.is_empty(),
        _ => false,
    };
    let is_loading = message["flags"].as_u64().unwrap_or(0) & IS_LOADING != 0;
    message["type"]
        .as_u64()
        .is_some_and(|kind| WITH_WORDS.contains(&kind))
        && !is_loading
        && is_nothing(&message["content"])
        && PARTS.iter().all(|part| is_nothing(&message[*part]))
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::is_blank;

    #[test]
    fn only_a_message_that_should_have_words_is_blank() {
        for (is, message) in [
            (true, json!({ "type": 0, "content": "", "embeds": [] })),
            (true, json!({ "type": 19, "flags": 0 })),
            (false, json!({ "type": 7, "content": "" })),
            (false, json!({ "type": 20, "content": "", "flags": 128 })),
            (false, json!({ "type": 0, "content": "a" })),
            (false, json!({ "type": 0, "content": "", "embeds": [{}] })),
            (
                false,
                json!({ "type": 0, "content": "", "sticker_items": [{}] }),
            ),
            (false, json!({ "type": 0, "content": "", "poll": {} })),
        ] {
            assert_eq!(is_blank(&message), is, "{message}");
        }
    }
}
