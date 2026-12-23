// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An edit of a message's files that waited for another one checks again what it may keep.

use std::time::Duration;

use slimm_server::ids::MessageId;
use slimm_server::store::{LinkError, NewMessage};

use crate::support;

#[tokio::test]
async fn a_file_that_was_taken_off_in_the_meantime_does_not_come_back() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-message-files").await;
    let author = store.create_user("nia", "Nia").await.unwrap().id;
    let channel_id = store.create_channel("general", "text").await.unwrap().id;
    let message_id = MessageId::generate();
    let message = NewMessage {
        channel_id,
        author_id: author,
        id: message_id,
        content: "with a file",
        attachment_ids: &[],
        spoiler_ids: &[],
        reply_to_id: None,
        forward: None,
    };
    store.send_message(message).await.unwrap();
    let file = vec![1_u8; 32];
    for sql in [
        "INSERT INTO attachments (sha256, size, content_type, created_at)
         VALUES (?1, 1, 'text/plain', 0) RETURNING ?2",
        "INSERT INTO message_attachments (sha256, message_id) VALUES (?1, ?2)",
    ] {
        let sql = sqlx::query(sql).bind(&file).bind(message_id);
        sql.execute(&pool).await.unwrap();
    }

    let mut writer = pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let (late, files) = (store.clone(), [file.clone()]);
    let edit = tokio::spawn(async move {
        let edit = late.replace_message_attachments(message_id, author, &files, &[]);
        edit.await
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!edit.is_finished(), "it waits for the write in flight");
    sqlx::query("DELETE FROM message_attachments")
        .execute(&mut *writer)
        .await
        .unwrap();
    writer.commit().await.unwrap();
    let edited = edit.await.unwrap();
    assert!(matches!(edited, Err(LinkError::NotFound)), "{edited:?}");
}
