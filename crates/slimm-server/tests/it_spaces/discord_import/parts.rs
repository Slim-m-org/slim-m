// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every part of every message, read back from the Space and held against Discord's own object.

use std::collections::{HashMap, HashSet};

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::{Spec, messages};
use slimm_server::discord::import::Options;
use sqlx::Row;
use uuid::Uuid;

use super::world::Side;

fn list(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}

fn number(value: &Value) -> Option<u64> {
    value.as_str()?.parse().ok()
}

/// One row per message with everything that hangs off it, counted.
async fn here(side: &Side) -> HashMap<Uuid, sqlx::sqlite::SqliteRow> {
    let rows = sqlx::query(
        "SELECT m.id, m.content, m.edited_at, m.created_at, m.reply_to_id, u.username, u.is_webhook,
                (SELECT group_concat(filename, '|') FROM (SELECT filename FROM message_attachments
                  WHERE message_id = m.id ORDER BY position)) AS files,
                (SELECT COUNT(*) FROM message_embeds WHERE message_id = m.id) AS cards,
                (SELECT COALESCE(SUM(count), 0) FROM imported_reactions WHERE message_id = m.id) AS reacted,
                (SELECT COUNT(*) FROM poll_options WHERE message_id = m.id) AS options,
                (SELECT COALESCE(SUM(count), 0) FROM imported_poll_votes WHERE message_id = m.id) AS votes,
                (SELECT origin_content FROM message_forwards WHERE message_id = m.id) AS forward,
                (SELECT origin_message_id FROM message_forwards WHERE message_id = m.id) AS forward_of,
                (SELECT username FROM webhook_message_usernames WHERE message_id = m.id) AS shown_as,
                (SELECT p.address FROM webhook_message_pictures w JOIN discord_post_pictures p ON p.name = w.url
                  WHERE w.message_id = m.id) AS shown_with,
                (SELECT multiple FROM polls WHERE message_id = m.id) AS several,
                EXISTS (SELECT 1 FROM pinned_messages WHERE message_id = m.id) AS pinned,
                (SELECT COUNT(*) FROM channels WHERE parent_message_id = m.id AND deleted_at IS NULL) AS threads,
                (SELECT body FROM imported_message_extras WHERE message_id = m.id) AS extras
           FROM messages m LEFT JOIN users u ON u.id = m.author_id WHERE m.deleted_at IS NULL",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    rows.into_iter().map(|row| (row.get("id"), row)).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn every_part_of_every_message_is_here() {
    let side = Side::new(
        "import-parts",
        Spec {
            messages: 3000,
            ..Spec::default()
        },
    )
    .await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    let report = side.done().await.report.unwrap();
    let key = side.key().await;
    let here = here(&side).await;
    let world = side.fake.world();
    let alive: HashSet<u64> = world
        .channels
        .iter()
        .flat_map(|c| side.expected(c))
        .collect();
    let mut seen: HashMap<&str, usize> = HashMap::new();
    for chan in &world.channels {
        for id in side.expected(chan) {
            let there = messages::message(
                world,
                &side.base,
                chan,
                world.slot_below(chan, id + 1).unwrap(),
            );
            let row = &here[&Snowflake(id).imported_uuid(Kind::Message, &key)];
            compare(&there, row, &alive, &key, &mut seen);
        }
    }
    println!("{seen:?}");
    for part in [
        "files",
        "cards",
        "reactions",
        "poll",
        "forward",
        "forward from elsewhere",
        "webhook",
        "webhook picture",
        "reply",
        "edited",
        "pinned",
        "thread",
    ] {
        assert!(
            seen.get(part).is_some_and(|n| *n > 0),
            "the made-up server had no {part}: {seen:?}"
        );
    }
    let told = |kind: &str| report.differences.iter().find(|d| d.kind == kind);
    for kind in ["bot_buttons", "file_descriptions", "unknown_parts"] {
        assert!(told(kind).is_some_and(|d| d.count > 0), "{kind}");
    }
    assert!(told("message_part").is_none());
    assert!(
        report.differences.iter().all(|d| d.kind != "file_missing"),
        "{:?}",
        report.differences
    );
    assert_eq!(
        side.count("SELECT COUNT(*) FROM discord_import_files")
            .await,
        0
    );
    assert_eq!(
        side.count("SELECT COUNT(*) FROM discord_import_replies")
            .await,
        0
    );
}

fn compare(
    there: &Value,
    row: &sqlx::sqlite::SqliteRow,
    alive: &HashSet<u64>,
    key: &[u8; 32],
    seen: &mut HashMap<&'static str, usize>,
) {
    let mut has = |part: &'static str| *seen.entry(part).or_default() += 1;
    let about = || format!("{there:#}");
    let extras: Option<String> = row.get("extras");
    let extras: Value = extras.map_or(Value::Null, |text| serde_json::from_str(&text).unwrap());
    let written = there["content"].as_str().unwrap_or("");
    let content: String = row.get("content");
    if there["type"] == 0 || there["type"] == 19 {
        assert!(
            content == written || extras["text"] == written || written.is_empty(),
            "{content}: {}",
            about()
        );
    } else {
        assert!(!content.is_empty(), "{}", about());
        has("system");
    }
    let forwarded = &there["message_snapshots"][0]["message"];
    let mut files: Vec<String> = list(&there["attachments"])
        .iter()
        .chain(list(&forwarded["attachments"]))
        .map(|f| {
            f["filename"]
                .as_str()
                .unwrap()
                .trim_start_matches("SPOILER_")
                .to_owned()
        })
        .collect();
    let stickers = list(&there["sticker_items"])
        .iter()
        .filter(|s| s["format_type"] != 3);
    files.extend(stickers.map(|s| s["name"].as_str().unwrap().to_owned()));
    let held: Option<String> = row.get("files");
    let held: Vec<_> = held
        .as_deref()
        .map(|f| f.split('|').collect())
        .unwrap_or_default();
    let pictures = list(&there["embeds"]).iter().filter(|e| {
        e["image"]["url"]
            .as_str()
            .is_some_and(|u| u.contains("/attachments/"))
    });
    assert_eq!(
        held.len(),
        files.len() + pictures.count(),
        "{held:?} {}",
        about()
    );
    for (held, file) in held.iter().zip(&files) {
        assert!(held.starts_with(file.as_str()), "{held} {file}");
        has("files");
    }
    let cards = list(&there["embeds"])
        .iter()
        .chain(list(&forwarded["embeds"]))
        .filter(|e| e["type"] == "rich" || e["type"].is_null());
    let cards = cards.count() as i64;
    assert_eq!(row.get::<i64, _>("cards"), cards, "{}", about());
    if cards > 0 {
        has("cards");
    }
    let reactions = list(&there["reactions"]);
    let all: i64 = reactions.iter().map(|r| r["count"].as_i64().unwrap()).sum();
    if all > 0 {
        assert!(
            row.get::<i64, _>("reacted") == all || !extras["reactions"].is_null(),
            "{}",
            about()
        );
        has("reactions");
    }
    let answers = list(&there["poll"]["answers"]).len() as i64;
    assert_eq!(row.get::<i64, _>("options"), answers);
    if answers > 0 {
        let votes: i64 = list(&there["poll"]["results"]["answer_counts"])
            .iter()
            .map(|c| c["count"].as_i64().unwrap())
            .sum();
        assert_eq!(row.get::<i64, _>("votes"), votes);
        assert_eq!(
            row.get::<Option<bool>, _>("several"),
            there["poll"]["allow_multiselect"].as_bool()
        );
        has("poll");
    }
    if there["message_reference"]["type"] == 1 {
        assert!(
            row.get::<Option<String>, _>("forward").is_some(),
            "{}",
            about()
        );
        let from = &there["message_reference"];
        let of = number(&from["message_id"]).unwrap();
        let is_here = from["channel_id"] == there["channel_id"] && alive.contains(&of);
        let original = match is_here {
            true => Snowflake(of).imported_uuid(Kind::Message, key),
            false => Uuid::nil(),
        };
        assert_eq!(row.get::<Uuid, _>("forward_of"), original, "{}", about());
        has(if is_here {
            "forward"
        } else {
            "forward from elsewhere"
        });
    }
    if there["webhook_id"].is_string() && there["webhook_id"] == there["author"]["id"] {
        assert_eq!(
            row.get::<Option<String>, _>("shown_as").as_deref(),
            there["author"]["username"].as_str()
        );
        let shown_with: Option<String> = row.get("shown_with");
        let picture = there["author"]["avatar"].as_str();
        assert_eq!(shown_with.is_some(), picture.is_some(), "{}", about());
        if let (Some(url), Some(picture)) = (shown_with, picture) {
            assert!(url.contains(picture), "{}", about());
            has("webhook picture");
        }
        has("webhook");
    }
    if there["type"] == 19 {
        let parent = number(&there["message_reference"]["message_id"]).unwrap();
        let linked: Option<Uuid> = row.get("reply_to_id");
        if alive.contains(&parent) {
            assert_eq!(
                linked,
                Some(Snowflake(parent).imported_uuid(Kind::Message, key)),
                "{}",
                about()
            );
            has("reply");
        } else {
            assert_eq!(
                (linked, number(&extras["reply_to"])),
                (None, Some(parent)),
                "{}",
                about()
            );
            has("reply without original");
        }
    }
    let edited = there["edited_timestamp"]
        .as_str()
        .and_then(slimm_discord::time::parse);
    assert_eq!(row.get::<Option<i64>, _>("edited_at"), edited);
    if edited.is_some() {
        has("edited");
    }
    assert_eq!(
        row.get::<bool, _>("pinned"),
        there["pinned"] == true,
        "{}",
        about()
    );
    if there["pinned"] == true {
        has("pinned");
    }
    if row.get::<i64, _>("threads") > 0 {
        has("thread");
    }
    assert_eq!(
        row.get::<i64, _>("created_at"),
        there["timestamp"]
            .as_str()
            .and_then(slimm_discord::time::parse)
            .unwrap()
    );
    assert!(
        row.get::<Option<bool>, _>("is_webhook") == Some(true),
        "{}",
        about()
    );
}
