// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Running the copy again: whatever was written, edited or deleted since is the same here,
//! wherever it is and however old.

use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};
use uuid::Uuid;

use super::world::{Side, about};

/// The largest channel has far more than a quick copy reads again.
fn deep() -> Spec {
    Spec {
        messages: 4000,
        biggest: 0.7,
        people: 40,
        ..Spec::default()
    }
}

async fn text(side: &Side, message: u64) -> String {
    sqlx::query_scalar("SELECT content FROM messages WHERE id = ?")
        .bind(side.id(Kind::Message, message).await)
        .fetch_one(&side.pool)
        .await
        .unwrap()
}

async fn number(side: &Side, sql: &'static str, message: u64) -> i64 {
    sqlx::query_scalar(sql)
        .bind(side.id(Kind::Message, message).await)
        .fetch_one(&side.pool)
        .await
        .unwrap()
}

const CARDS: &str = "SELECT COUNT(*) FROM message_embeds WHERE message_id = ?";
const FILES: &str = "SELECT COUNT(*) FROM message_attachments WHERE message_id = ?";

/// An old message of the largest channel, found by what is beside it.
async fn old_one(side: &Side, sql: &'static str) -> u64 {
    let general = side.fake.world().channels[6].id;
    let id: Uuid = sqlx::query_scalar(sql)
        .bind(side.id(Kind::Channel, general).await)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    slimm_discord::ids::Snowflake::from_uuid(id).unwrap().0
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_brings_everything_that_changed_since() {
    let side = Side::new("import-again-all", deep()).await;
    side.copy(Options::default()).await;
    let fake = &side.fake;
    let world = fake.world();
    let general = &world.channels[6];
    let thread = world.threads().find(|t| t.size > 6).unwrap();
    let all = side.expected(general);
    assert!(all.len() > 2000, "{}", all.len());

    // Written: in an old channel, an old thread, a new thread, a new post and a new channel.
    let added = fake.add_channel(general.parent, "founded-since", &[]);
    let on = all[10];
    let opened = fake.open_thread(general.id, Some(on), "on an old one");
    let post = fake.open_thread(world.channels[11].id, None, "a post since");
    fake.say_as(Some(post), (post, 3), "the post itself");
    for place in [general.id, thread.id, added, opened, post] {
        for n in 0..3 {
            fake.say(place, 4, &format!("since {n}"));
        }
    }
    // Pinned: something new, something old, and the first pin of a channel.
    let news = fake.say(general.id, 4, "read this");
    let first = fake.say(added, 4, "the rules");
    for (place, message) in [(general.id, news), (general.id, all[5]), (added, first)] {
        fake.pin(place, message);
    }
    // Deleted and written in equal numbers, so that no count shows it.
    for id in [all[1], all[700], side.expected(thread)[2]] {
        fake.delete(general.id, id);
    }
    // Edited: the oldest of the channel, one in the thread, and one with a file and a card.
    let in_thread = side.expected(thread)[1];
    for id in [all[2], in_thread] {
        fake.rewrite(id, json!({ "content": "said otherwise" }));
    }
    let with_file = old_one(
        &side,
        "SELECT m.id FROM messages m JOIN message_attachments a ON a.message_id = m.id
          WHERE m.channel_id = ? AND m.deleted_at IS NULL ORDER BY m.seq LIMIT 1",
    )
    .await;
    let with_card = old_one(
        &side,
        "SELECT m.id FROM messages m JOIN message_embeds e ON e.message_id = m.id
          WHERE m.channel_id = ? AND m.deleted_at IS NULL ORDER BY m.seq LIMIT 1",
    )
    .await;
    fake.rewrite(
        with_file,
        json!({ "content": "no file", "attachments": [] }),
    );
    fake.rewrite(with_card, json!({ "content": "no card", "embeds": [] }));
    // Reactions change without an edit.
    let reacted = old_one(
        &side,
        "SELECT m.id FROM messages m JOIN imported_reactions r ON r.message_id = m.id
          WHERE m.channel_id = ? AND m.deleted_at IS NULL ORDER BY m.seq LIMIT 1",
    )
    .await;
    let thumb = json!([{ "emoji": { "id": null, "name": "\u{1F44D}" }, "count": 77 }]);
    fake.change(reacted, json!({ "reactions": thumb }));

    // The copy itself noted what this one answered, which is deleted on Discord.
    let answer = old_one(
        &side,
        "SELECT m.id FROM messages m JOIN imported_message_extras e ON e.message_id = m.id
          WHERE m.channel_id = ? AND m.deleted_at IS NULL AND json_extract(e.body, '$.reply_to') IS NOT NULL
          ORDER BY m.seq LIMIT 1",
    )
    .await;
    fake.rewrite(answer, json!({ "content": "answered otherwise" }));

    side.copy(Options::default()).await;
    side.assert_same().await;
    assert_eq!(text(&side, answer).await, "answered otherwise");
    let note = "SELECT COUNT(*) FROM imported_message_extras
                 WHERE message_id = ? AND json_extract(body, '$.reply_to') IS NOT NULL";
    assert_eq!(number(&side, note, answer).await, 1);
    for (place, messages) in [(added, 4), (opened, 3), (post, 4)] {
        assert_eq!(side.held(place).await.len(), messages, "{place}");
    }
    let pinned = "SELECT COUNT(*) FROM pinned_messages WHERE message_id = ?";
    for message in [news, all[5], first] {
        assert_eq!(number(&side, pinned, message).await, 1, "{message}");
    }
    assert_eq!(text(&side, all[2]).await, "said otherwise");
    assert_eq!(text(&side, in_thread).await, "said otherwise");
    assert_eq!(text(&side, with_file).await, "no file");
    assert_eq!(number(&side, FILES, with_file).await, 0);
    assert_eq!(text(&side, with_card).await, "no card");
    assert_eq!(number(&side, CARDS, with_card).await, 0);
    let sum = "SELECT SUM(count) FROM imported_reactions WHERE message_id = ?";
    assert_eq!(number(&side, sum, reacted).await, 77);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_of_the_same_server_changes_nothing() {
    let side = Side::new("import-again-same", deep()).await;
    side.copy(Options::default()).await;
    let ops = "SELECT COUNT(*) FROM message_ops";
    let rows = "SELECT (SELECT COUNT(*) FROM message_attachments) + (SELECT COUNT(*) FROM message_embeds)
                     + (SELECT COUNT(*) FROM imported_reactions) + (SELECT COUNT(*) FROM imported_message_extras)";
    let before = (side.count(ops).await, side.count(rows).await);
    let report = side.copy(Options::default()).await;
    assert_eq!(about(&report, "repaired"), Vec::<&str>::new(), "{report:?}");
    assert_eq!((side.count(ops).await, side.count(rows).await), before);
    let progress = side.status().await.progress;
    assert!(
        progress.messages_checked >= progress.messages,
        "{progress:?}"
    );
    assert_eq!(progress.messages_checked, progress.messages_to_check);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_quick_copy_reads_only_the_newest_again() {
    let side = Side::new("import-again-quick", deep()).await;
    side.copy(Options::default()).await;
    let general = &side.fake.world().channels[6];
    let all = side.expected(general);
    let (old, new) = (all[2], all[all.len() - 5]);
    for id in [old, new] {
        side.fake
            .rewrite(id, json!({ "content": "said otherwise" }));
    }
    let quick = Options {
        check: Check::Quick,
        ..Options::default()
    };
    side.copy(quick).await;
    assert_ne!(text(&side, old).await, "said otherwise");
    assert_eq!(text(&side, new).await, "said otherwise");
    side.copy(Options::default()).await;
    assert_eq!(text(&side, old).await, "said otherwise");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_edit_can_bring_other_files() {
    let side = Side::new("import-again-files", deep()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let donor = old_one(
        &side,
        "SELECT m.id FROM messages m JOIN message_attachments a ON a.message_id = m.id
          WHERE m.channel_id = ? AND m.deleted_at IS NULL ORDER BY m.seq LIMIT 1",
    )
    .await;
    let general = world.channels[6].id;
    let sent = side.fake.message_now(general, donor).unwrap()["attachments"].clone();
    let plain = old_one(
        &side,
        "SELECT m.id FROM messages m WHERE m.channel_id = ? AND m.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM message_attachments a WHERE a.message_id = m.id)
          ORDER BY m.seq LIMIT 1",
    )
    .await;
    side.fake.rewrite(
        plain,
        json!({ "content": "with files", "attachments": sent }),
    );
    side.copy(Options::default()).await;
    assert_eq!(text(&side, plain).await, "with files");
    let (theirs, ours) = (
        number(&side, FILES, donor).await,
        number(&side, FILES, plain).await,
    );
    assert!(ours > 0);
    assert_eq!(ours, theirs);
}
