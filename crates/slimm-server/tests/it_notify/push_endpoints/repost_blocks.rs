// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's re-post of a member's words does not wake a member who blocked that member.

use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde_json::Value;
use slimm_server::hub::Hub;
use slimm_server::ids::{MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::push::{PushSender, SentMessage};
use slimm_server::store::NewMessage;

use crate::push_endpoints::harness::{
    SHORT_DEBOUNCE_MS, app, push_config, register_push, register_user, seeded_store,
    spawn_mock_relay, wait_until,
};
use crate::push_endpoints::missed_call_preview::register_with_content;

/// The pushes bob gets for a bot post that names him, optionally a re-post of carol, whom bob blocked.
async fn pushes_to_bob(reposts_carol: bool) -> usize {
    let (store, channel_id, _guard) = seeded_store().await;
    let (mock, relay_url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&relay_url), SHORT_DEBOUNCE_MS)
        .expect("push sender");
    let app = app(store.clone(), push.clone());
    let (_, alice_id) = register_user(&store, "alice").await;
    let (bob_token, bob_id) = register_user(&store, "bob").await;
    let (_, carol_id) = register_user(&store, "carol").await;
    register_push(&app, &bob_token, "bobs-token").await;
    let alice = UserId(alice_id.parse().unwrap());
    let bob = UserId(bob_id.parse().unwrap());
    let carol = UserId(carol_id.parse().unwrap());
    store.block_user(bob, carol).await.unwrap();
    let bot = store
        .create_bot("starbot", "Star", Permissions::NONE, alice)
        .await
        .expect("bot")
        .bot
        .user_id;
    let message_id = MessageId::generate();
    let sent = store
        .send_message(NewMessage::plain(
            channel_id,
            bot,
            message_id,
            "from carol: hi @bob",
        ))
        .await
        .unwrap();
    if reposts_carol {
        store.set_repost_author(message_id, carol).await.unwrap();
    }

    push.notify_message(
        store.clone(),
        SentMessage {
            channel_id,
            author_id: bot,
            message_id,
            seq: sent.message.seq,
            content: sent.message.content.clone(),
            presence: Hub::new().presence(),
            reply_ping: None,
            mass_authority: None,
            mention_only: None,
        },
    );

    wait_until(|| mock.call_count() >= 1, Duration::from_millis(1500)).await;
    mock.all_messages().len()
}

#[tokio::test]
async fn a_repost_of_a_blocked_member_does_not_wake_the_blocker() {
    assert_eq!(pushes_to_bob(true).await, 0);
}

#[tokio::test]
async fn the_same_bot_post_without_a_repost_still_wakes_a_mentioned_member() {
    assert_eq!(pushes_to_bob(false).await, 1);
}

/// The preview bob's phone is sent for alice forwarding carol's words with no note of her own.
async fn bobs_preview_of_a_forward(bob_blocked_carol: bool) -> Option<String> {
    let (store, channel_id, _guard) = seeded_store().await;
    let (mock, relay_url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&relay_url), SHORT_DEBOUNCE_MS)
        .expect("push sender");
    let app = app(store.clone(), push.clone());
    let (_, alice_id) = register_user(&store, "alice").await;
    let (bob_token, bob_id) = register_user(&store, "bob").await;
    let (_, carol_id) = register_user(&store, "carol").await;
    let secret = register_with_content(&app, &bob_token, "bobs-token").await;
    let alice = UserId(alice_id.parse().unwrap());
    let bob = UserId(bob_id.parse().unwrap());
    let carol = UserId(carol_id.parse().unwrap());
    if bob_blocked_carol {
        store.block_user(bob, carol).await.unwrap();
    }
    let original = MessageId::generate();
    store
        .send_message(NewMessage::plain(
            channel_id,
            carol,
            original,
            "carol's secret words",
        ))
        .await
        .unwrap();
    let source = store.forward_source(original).await.unwrap().unwrap();
    let message_id = MessageId::generate();
    let mut new = NewMessage::plain(channel_id, alice, message_id, "");
    new.forward = Some(source);
    let sent = store.send_message(new).await.unwrap();

    push.notify_message(
        store.clone(),
        SentMessage {
            channel_id,
            author_id: alice,
            message_id,
            seq: sent.message.seq,
            content: String::new(),
            presence: Hub::new().presence(),
            reply_ping: None,
            mass_authority: None,
            mention_only: None,
        },
    );

    wait_until(|| mock.call_count() >= 1, Duration::from_millis(1500)).await;
    mock.all_messages()
        .iter()
        .filter(|m| m["token"] == "bobs-token")
        .filter_map(|m| {
            let sealed = BASE64.decode(m["payload"].as_str()?).ok()?;
            let plain = secret.unseal(&sealed).ok()?;
            let envelope: Value = serde_json::from_slice(&plain).ok()?;
            Some(envelope["body"].as_str().unwrap_or("").to_owned())
        })
        .next()
}

#[tokio::test]
async fn a_forward_of_a_blocked_member_shows_the_blocker_no_words_of_theirs() {
    let body = bobs_preview_of_a_forward(true)
        .await
        .expect("bob is still notified");
    assert!(!body.contains("secret"), "the lock screen read: {body}");
}

#[tokio::test]
async fn a_forward_of_a_member_nobody_blocked_previews_the_forwarded_words() {
    let body = bobs_preview_of_a_forward(false)
        .await
        .expect("bob is notified");
    assert_eq!(body, "carol's secret words");
}
