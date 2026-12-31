// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copied video says the size it is shown at, as one that was uploaded here does.

use axum::http::StatusCode;
use serde_json::{Value, json};

use super::lost_files::{export, file, message};
use super::world::Desk;

#[tokio::test(flavor = "multi_thread")]
async fn a_copied_video_has_the_size_it_is_shown_at() {
    let desk = Desk::new("slack-video").await;
    let clip = file(&desk, "F0CLIP", "clip.mp4", "made-up");
    let day = json!([message(0, "look", vec![clip])]);
    // Refuses a video that would be readable on its message before its size is.
    let size_first = "CREATE TRIGGER size_first AFTER INSERT ON message_attachments
                      WHEN EXISTS (SELECT 1 FROM attachments a WHERE a.sha256 = NEW.sha256
                                     AND a.content_type LIKE 'video/%')
                       AND NOT EXISTS (SELECT 1 FROM attachment_video_sizes s
                                        WHERE s.sha256 = NEW.sha256)
                      BEGIN SELECT RAISE(ABORT, 'a video was hung before its size'); END";
    sqlx::query(size_first).execute(&desk.pool).await.unwrap();
    desk.copy(&export(&desk, day)).await;

    let id = "SELECT c.id FROM channels c JOIN messages m ON m.channel_id = c.id
               WHERE m.content = 'look'";
    let id: uuid::Uuid = sqlx::query_scalar(id).fetch_one(&desk.pool).await.unwrap();
    let path = format!("/channels/{id}/messages");
    let (status, history) = desk.ask(("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    let all = history.as_array().unwrap().iter();
    let mut copied = all.filter(|one| one["content"] == "look");
    let clip = &copied.next().unwrap()["attachments"][0];
    assert_eq!(
        (&clip["filename"], &clip["width"], &clip["height"]),
        (&json!("clip.mp4"), &json!(1080), &json!(1920)),
        "{clip}"
    );
}
