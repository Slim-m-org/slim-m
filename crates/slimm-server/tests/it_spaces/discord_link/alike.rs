// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What comes while the sync runs looks the same as what was copied.

use axum::http::StatusCode;
use serde_json::json;
use slimm_fake_discord::Limits;
use slimm_server::discord::import::Options;
use slimm_server::hub::{Event, MessageEvent};
use uuid::Uuid;

use super::media::{file_there, files};
use super::world::{Linked, small, until};

#[tokio::test(flavor = "multi_thread")]
async fn a_file_that_comes_after_its_message_reaches_open_apps() {
    let link = Linked::new("link-late-file").await;
    let general = link.channel("general");
    let mut events = link.side.state.hub.subscribe();
    let (file, _) = file_there(&link, general, "theirs.bin");
    let parts = json!({ "content": "look at this", "attachments": [file] });
    let said = link.fake().post(general, 5, parts);
    let copy = link.copy_of(said).await;
    until("open apps to hear of the file", async || {
        while let Ok(event) = events.try_recv() {
            if let Event::Message(MessageEvent::AttachmentsChanged {
                message_id,
                attachments,
                ..
            }) = event
                && message_id.0 == copy
                && attachments.len() == 1
            {
                return Some(());
            }
        }
        None
    })
    .await;
}

/// The bytes are not as many as Discord said, as with a picture that was made smaller.
#[tokio::test(flavor = "multi_thread")]
async fn an_edit_there_keeps_a_file_that_is_smaller_here() {
    let link = Linked::new("link-edit-small").await;
    let general = link.channel("general");
    link.fake().faults().change(|plan| plan.photos = 1);
    let (file, told) = file_there(&link, general, "theirs.png");
    let parts = json!({ "content": "look at this", "attachments": [file] });
    let said = link.fake().post(general, 5, parts);
    let copy = link.copy_of(said).await;
    let size = until("the file here", async || {
        files(&link, copy).await.first().map(|(_, size)| *size)
    })
    .await;
    assert_ne!(size, told);
    link.fake().say_anew(general, said, "look at that");
    link.until_words(copy, Some("look at that")).await;
    assert_eq!(files(&link, copy).await.len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_edit_there_does_not_bring_back_the_link_to_a_file() {
    let link = Linked::new("link-edit-linked").await;
    let general = link.channel("general");
    let (file, _) = file_there(&link, general, "theirs.bin");
    let url = file["url"].as_str().unwrap().to_owned();
    let said = link.fake().say(general, 5, &url);
    let copy = link.copy_of(said).await;
    until("the file here instead of its link", async || {
        let words = link.words(copy).await?;
        (words.is_empty() && files(&link, copy).await.len() == 1).then_some(())
    })
    .await;
    // Discord sends it anew, with a second link for a while, and then as it was.
    let both = format!("{url} https://example.org/page");
    link.fake().say_anew(general, said, &both);
    until("the new words", async || {
        let words = link.words(copy).await?;
        words.contains("example.org").then_some(())
    })
    .await;
    link.fake().say_anew(general, said, &url);
    link.until_words(copy, Some("")).await;
    assert_eq!(files(&link, copy).await.len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_picture_of_a_webhook_post_is_kept_here() {
    let options = Options {
        identity: false,
        ..Options::default()
    };
    let limits = Limits {
        off: true,
        ..Limits::default()
    };
    let link = Linked::copied_as("link-faces", (small(), limits), options).await;
    link.begin().await;
    let general = link.channel("general");
    let author = json!({ "id": "4242", "username": "Bridge", "bot": true,
        "avatar": "0123456789abcdef0123456789abcdef" });
    let parts = json!({ "content": "from a bridge", "webhook_id": "4242", "author": author });
    let said = link.fake().post(general, 5, parts);
    let copy = link.copy_of(said).await;
    until("the picture to be here", async || {
        let sql = "SELECT url FROM webhook_message_pictures WHERE message_id = ?";
        let url: Option<String> = sqlx::query_scalar(sql)
            .bind(copy)
            .fetch_optional(&link.side.pool)
            .await
            .unwrap();
        url?.starts_with("slimm-picture:post/").then_some(())
    })
    .await;
}

/// The words of a forward stay in the Space, so an answer that carries one cannot leave it.
#[tokio::test(flavor = "multi_thread")]
async fn an_answer_with_a_forward_does_not_go_to_discord() {
    let link = Linked::for_answers("link-forward").await;
    let there = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(there)).await;
    link.begin().await;
    let general = link.channel("general");
    let asked = link.fake().say(general, 5, "a question");
    let to = link.copy_of(asked).await;
    let kept = link.say(&ann, general, "kept here").await;
    let path = format!("/channels/{}/messages", link.here(general).await);
    let body = json!({ "id": Uuid::now_v7(), "content": "see", "reply_to_id": to,
        "forwarded_from_id": kept, "to_discord": true });
    let (status, answer) = link.ask(&ann, ("POST", &path), body).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{answer}");
}
