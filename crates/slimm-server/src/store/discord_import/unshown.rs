// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What copied messages had on Discord and nobody sees here, counted by codes the app has words for.

use std::collections::BTreeMap;

use serde_json::Value;
use slimm_discord::inbound::{list, says_something};
use uuid::Uuid;

use super::lost::LOST;
use super::{CARD_TEXTS, FORWARDED_TEXT, SAID_AT, TEXT};
use crate::store::Store;

const AT_ONCE: usize = 2000;
/// Kept beside a message, but its text or its line says it already, or it was about sending it.
const SAID: [&str; 15] = [
    TEXT,
    CARD_TEXTS,
    FORWARDED_TEXT,
    "reply_to",
    "type",
    "flags",
    "actor",
    "application",
    "call",
    "interaction",
    "purchase_notification",
    "resolved",
    "role_subscription_data",
    SAID_AT,
    LOST,
];
/// An animated drawing that is no picture.
const LOTTIE: i64 = 3;

pub(crate) type Unshown = BTreeMap<&'static str, i64>;

impl Store {
    pub(crate) async fn unshown_discord_parts(&self, guild: i64) -> anyhow::Result<Unshown> {
        let mut found = Unshown::new();
        let mut after = Uuid::nil();
        loop {
            let rows: Vec<(Uuid, String, i64)> = sqlx::query_as(
                "SELECT e.message_id, e.body,
                        (SELECT COUNT(*) FROM imported_reactions r WHERE r.message_id = e.message_id)
                   FROM imported_message_extras e CROSS JOIN messages m ON m.id = e.message_id
                  WHERE e.message_id > ? AND EXISTS
                        (SELECT 1 FROM discord_channels c WHERE c.channel_id = m.channel_id AND c.guild_id = ?)
                  ORDER BY e.message_id LIMIT ?",
            )
            .bind(after)
            .bind(guild)
            .bind(AT_ONCE as i64)
            .fetch_all(&self.pool)
            .await?;
            for (_, body, reactions) in &rows {
                count(&serde_json::from_str(body)?, *reactions, &mut found);
            }
            match rows.last() {
                Some((last, ..)) if rows.len() == AT_ONCE => after = *last,
                _ => break,
            }
        }
        found.retain(|_, count| *count > 0);
        Ok(found)
    }
}

/// Adds what one message lacks here; `reactions` is how many different ones it has.
fn count(extras: &Value, reactions: i64, found: &mut Unshown) {
    let mut add = |code, count: usize| *found.entry(code).or_default() += count as i64;
    let Some(extras) = extras.as_object() else {
        return;
    };
    let mut is_unknown = false;
    for (name, value) in extras {
        match name.as_str() {
            "attachments" => {
                let files = value.as_object().into_iter().flatten();
                let described = files.filter(|(_, file)| says_something(&file["description"]));
                add("file_descriptions", described.count());
            }
            "components" => add("bot_buttons", buttons(value)),
            "poll" => {
                let answers = list(&value["answers"]).iter();
                let emoji = answers.filter(|a| !a["poll_media"]["emoji"]["id"].is_null());
                add("poll_emoji", emoji.count());
            }
            "reactions" => {
                let there = list(value).iter();
                let there = there.filter(|r| r["count"].as_i64().unwrap_or(0) > 0);
                add(
                    "reaction_emoji",
                    there.count().saturating_sub(reactions as usize),
                );
            }
            "sticker_items" => {
                let stickers = list(value).iter();
                let moving = stickers.filter(|s| s["format_type"].as_i64() == Some(LOTTIE));
                add("moving_stickers", moving.count());
            }
            "embeds" => {
                let cards = list(value).iter();
                add("card_parts", cards.filter(|card| is_cut(card)).count());
            }
            "interaction_metadata" => add("command_use", 1),
            "activity" => add("activity_invites", 1),
            name => is_unknown |= !SAID.contains(&name),
        }
    }
    if is_unknown {
        add("unknown_parts", 1);
    }
}

/// Buttons and menus that ask the bot that sent them.
fn buttons(parts: &Value) -> usize {
    let one = |part: &Value| match part["type"].as_i64() {
        Some(2) => usize::from(!says_something(&part["url"])),
        Some(3 | 5..=8) => 1,
        _ => buttons(&part["components"]) + buttons(&part["accessory"]),
    };
    match parts {
        Value::Array(parts) => parts.iter().map(one).sum(),
        Value::Object(_) => one(parts),
        _ => 0,
    }
}

/// Whether a card a bot wrote has more than fits one of ours. Those made of links are made again here.
fn is_cut(card: &Value) -> bool {
    card["type"].as_str().unwrap_or("rich") == "rich"
        && [
            &card["video"],
            &card["footer"]["icon_url"],
            &card["author"]["icon_url"],
        ]
        .into_iter()
        .any(says_something)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn counted(extras: Value, reactions: i64) -> Vec<(&'static str, i64)> {
        let mut found = Unshown::new();
        count(&extras, reactions, &mut found);
        found.into_iter().filter(|(_, count)| *count > 0).collect()
    }

    #[test]
    fn what_is_here_in_another_form_is_no_loss() {
        let all = json!({
            "text": "<@1>", "reply_to": "7", "type": 7, "flags": 4096,
            "sticker_items": [{ "id": "1", "name": "wave", "format_type": 1 }],
            "components": [{ "type": 1, "components": [{ "type": 2, "url": "https://a.b" }] }],
            "attachments": { "5": { "title": "a" } },
            "embeds": [{ "type": "article", "video": { "url": "https://a.b" } }],
            "poll": { "answers": [{ "poll_media": { "text": "a", "emoji": { "id": null, "name": "x" } } }] },
            "reactions": [{ "count": 2, "count_details": { "burst": 1 } }],
        });
        assert_eq!(counted(all, 1), []);
    }

    #[test]
    fn what_is_missing_is_counted_one_by_one_and_unknown_fields_without_a_name() {
        let all = json!({
            "sticker_items": [{ "id": "1", "name": "wave", "format_type": 3 }],
            "components": [
                { "type": 1, "components": [{ "type": 2, "custom_id": "a" }, { "type": 2, "url": "https://a.b" }] },
                { "type": 17, "components": [
                    { "type": 9, "components": [], "accessory": { "type": 2, "custom_id": "b" } },
                    { "type": 1, "components": [{ "type": 3, "custom_id": "c" }] },
                ] },
            ],
            "attachments": { "5": { "description": "a cat" }, "6": { "description": "a dog" } },
            "embeds": [{ "footer": { "text": "a", "icon_url": "https://a.b" } }, { "title": "whole" }],
            "poll": { "answers": [{ "poll_media": { "emoji": { "id": "3", "name": "x" } } }] },
            "reactions": [{ "count": 2 }, { "count": 1 }],
            "interaction_metadata": { "id": "1" },
            "one_day": 1, "another": 2,
        });
        let expected = [
            ("bot_buttons", 3),
            ("card_parts", 1),
            ("command_use", 1),
            ("file_descriptions", 2),
            ("moving_stickers", 1),
            ("poll_emoji", 1),
            ("reaction_emoji", 1),
            ("unknown_parts", 1),
        ];
        assert_eq!(counted(all, 1), expected);
    }
}
