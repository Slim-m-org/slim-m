// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Message Content Intent is switched off while a copy runs: Discord goes on answering, with
//! messages that have nothing in them.

use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;

use super::world::Side;

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

/// Every message with the parts of it that Discord leaves out then.
async fn everything(side: &Side) -> Vec<(Vec<u8>, String, i64, i64, i64)> {
    sqlx::query_as(
        "SELECT m.id, m.content,
                (SELECT COUNT(*) FROM message_attachments a WHERE a.message_id = m.id),
                (SELECT COUNT(*) FROM message_embeds e WHERE e.message_id = m.id),
                (SELECT COUNT(*) FROM message_components c WHERE c.message_id = m.id)
           FROM messages m WHERE m.deleted_at IS NULL ORDER BY m.id",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap()
}

async fn paused(side: &Side) {
    let status = side.until(|s| s.state != "running").await;
    let why = status.problem.unwrap_or_default();
    assert_eq!(status.state, "paused", "{why}");
    assert!(why.contains("Message Content Intent"), "{why}");
}

fn sends_words(side: &Side, does: bool) {
    side.fake.faults().change(|plan| plan.no_content = !does);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_waits_until_discord_sends_words_again() {
    let whole = Side::new("import-words-whole", small()).await;
    whole.copy(Options::default()).await;
    let side = Side::new("import-words", small()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 300).await;
    sends_words(&side, false);
    paused(&side).await;
    // Looked at again without anything having changed, it waits again.
    side.imports().start(&side.state, None).await.unwrap();
    paused(&side).await;
    sends_words(&side, true);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    side.assert_same().await;
    // Ids differ, also those in the texts, because every Space has a key of its own.
    let texts = |all: Vec<(Vec<u8>, String, i64, i64, i64)>| {
        let mut all: Vec<_> = all
            .into_iter()
            .map(|m| (m.1.len(), m.2, m.3, m.4))
            .collect();
        all.sort_unstable();
        all
    };
    let (theirs, ours) = (
        texts(everything(&whole).await),
        texts(everything(&side).await),
    );
    assert_eq!(theirs.len(), ours.len());
    let differs = theirs.iter().zip(&ours).find(|(a, b)| a != b);
    assert_eq!(differs, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_takes_no_words_away() {
    let side = Side::new("import-words-later", small()).await;
    side.copy(Options::default()).await;
    let general = &side.fake.world().channels[6];
    let edited = side.expected(general)[20];
    side.fake
        .rewrite(edited, json!({ "content": "said otherwise" }));
    let before = everything(&side).await;
    side.begin_agreed().await;
    sends_words(&side, false);
    side.start(Options::default()).await;
    paused(&side).await;
    assert_eq!(everything(&side).await, before);
    sends_words(&side, true);
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    let words = "SELECT content FROM messages WHERE id = ?";
    let words: String = sqlx::query_scalar(words)
        .bind(side.id(Kind::Message, edited).await)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(words, "said otherwise");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_that_came_without_words_gets_them_from_the_next_copy() {
    let side = Side::new("import-words-healed", small()).await;
    side.copy(Options::default()).await;
    let before = everything(&side).await;
    // As a copy leaves them that was told the switch is on. Titles and lines to threads are made here.
    let blank = "UPDATE messages SET content = '' WHERE content NOT LIKE '**%**' || char(10) || '%'
                    AND content NOT LIKE '*started a thread%'";
    sqlx::query(blank).execute(&side.pool).await.unwrap();
    for table in [
        "message_attachments",
        "message_embeds",
        "message_components",
        "discord_import_files",
    ] {
        let sql = format!(
            "DELETE FROM {table} WHERE message_id IN (SELECT id FROM messages WHERE content = '')"
        );
        let sql = sqlx::AssertSqlSafe(sql);
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    side.copy(Options::default()).await;
    let after = everything(&side).await;
    let differs = before.iter().zip(&after).find(|(a, b)| a != b);
    assert_eq!(differs, None);
}
