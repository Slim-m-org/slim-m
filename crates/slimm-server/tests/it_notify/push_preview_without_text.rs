// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message with no text of its own still says something on a lock screen.
//!
//! Bots post embeds with empty `content`; the iOS extension refuses an empty
//! preview body and leaves the relay's generic "New message", which is what
//! the owner saw for every bot post. The reader chose "everything" for the
//! channel, since a bot post only wakes someone who did.

use crate::push_envelope_harness;
use push_envelope_harness::*;
use serde_json::json;
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

/// The 8-byte PNG magic number is all the upload route sniffs.
const PNG: [u8; 8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

async fn upload(world: &World, token: &str) -> String {
    let response = world
        .app
        .clone()
        .oneshot(
            axum::http::Request::builder()
                .method("POST")
                .uri("/attachments?filename=poster.png")
                .header("authorization", format!("Bearer {token}"))
                .body(axum::body::Body::from(PNG.to_vec()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), axum::http::StatusCode::CREATED);
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    serde_json::from_slice::<serde_json::Value>(&bytes).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned()
}

/// Somebody who wants a preview of every message in the channel, by their key, and a bot, by its token.
async fn reader_and_bot(world: &World) -> (crypto_box::SecretKey, String) {
    let reader = account(&world.store, "reader", "Reader").await;
    let secret = register_push(&world.app, &reader, "reader-token", true).await;
    let reader_id = world
        .store
        .live_user_id_by_username("reader")
        .await
        .unwrap()
        .unwrap();
    world
        .store
        .set_channel_notification_preference(
            reader_id,
            world.channel_id,
            NotificationPreference::Everything,
        )
        .await
        .unwrap();
    let owner = world.store.create_user("owner", "Owner").await.unwrap();
    let bot = world
        .store
        .create_bot(
            "radarr",
            "Radarr",
            Permissions::VIEW_CHANNEL
                .union(Permissions::SEND_MESSAGES)
                .union(Permissions::ATTACH_FILES),
            owner.id,
        )
        .await
        .expect("bot");
    (secret, bot.token)
}

/// What the Jellyfin bot posts for a new library item: no text, a poster
/// image, and an embed naming the item.
#[tokio::test]
async fn a_poster_and_embed_post_with_no_text_previews_the_embed() {
    let world = world().await;
    let (secret, bot) = reader_and_bot(&world).await;
    let poster = upload(&world, &bot).await;

    let response = world
        .app
        .clone()
        .oneshot(request(
            "POST",
            &format!("/channels/{}/messages", world.channel_id),
            Some(&bot),
            Some(json!({
                "id": uuid::Uuid::now_v7().to_string(),
                "content": "",
                "attachment_ids": [poster],
                "embeds": [{ "title": "Dune: Part Two downloaded", "description": "2160p" }],
            })),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), axum::http::StatusCode::OK);

    let body = wait_for_capture(&world.captured).await;
    let envelope = unseal(entry_for(&body, "reader-token"), &secret);
    assert_eq!(envelope["sender"], "Radarr");
    assert_eq!(envelope["body"], "Dune: Part Two downloaded");
}

/// The lock screen has no badge, so the name says that a bot chose it.
#[tokio::test]
async fn an_agents_post_is_from_the_agent_and_says_it_is_a_bot() {
    let world = world().await;
    let (secret, bot) = reader_and_bot(&world).await;
    let path = format!("/channels/{}/messages", world.channel_id);
    let body = json!({"id": uuid::Uuid::now_v7(), "content": "done", "agent_name": "reviewer"});
    let sent = request("POST", &path, Some(&bot), Some(body));
    let answer = world.app.clone().oneshot(sent).await.unwrap();
    assert_eq!(answer.status(), axum::http::StatusCode::OK);

    let body = wait_for_capture(&world.captured).await;
    let envelope = unseal(entry_for(&body, "reader-token"), &secret);
    assert_eq!(envelope["sender"], "reviewer (Bot)");
}
