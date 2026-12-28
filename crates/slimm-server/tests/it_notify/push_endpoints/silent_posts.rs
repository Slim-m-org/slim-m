// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a bot's silent post wakes, in a thread or a DM: only somebody who asked for every message
//! there, and then as a message and not as a mention, also from a server that starts later.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use slimm_server::push::PushSender;
use slimm_server::store::NewMessage;
use tower::ServiceExt;
use uuid::Uuid;

use super::outbox::world;
use crate::support::app::call;

use crate::push_endpoints::harness::{
    SHORT_DEBOUNCE_MS, app, json_body, push_config, register_push, register_user, request,
    seeded_store, spawn_mock_relay, wait_until,
};

/// The kinds of push that alice, who chose every message, and bob, who did not, get.
async fn pushes(silent: bool) -> Vec<String> {
    let (store, channel, _guard) = seeded_store().await;
    let (mock, relay_url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&relay_url), SHORT_DEBOUNCE_MS)
        .expect("push sender");
    let app = app(store.clone(), push);
    let (alice_token, alice) = register_user(&store, "alice").await;
    let (bob_token, bob) = register_user(&store, "bob").await;
    let [alice, bob] = [alice, bob].map(|id| UserId(id.parse().unwrap()));
    let everything = NotificationPreference::Everything;
    store
        .set_channel_notification_preference(alice, channel, everything)
        .await
        .unwrap();
    let may = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let bot = store.create_bot("claude", "Claude", may, alice).await;
    let bot = bot.expect("bot");

    let task = NewMessage::plain(channel, alice, MessageId::generate(), "the task");
    let task = store.send_message(task).await.unwrap().message.id;
    let path = format!("/channels/{channel}/messages/{task}/thread");
    let opened = request("POST", &path, Some(&alice_token), None);
    let thread = json_body(app.clone().oneshot(opened).await.unwrap()).await;
    let thread = thread["id"].as_str().unwrap().to_owned();
    let place = ChannelId(thread.parse().unwrap());
    let answer = NewMessage::plain(place, bob, MessageId::generate(), "on it");
    store.send_message(answer).await.unwrap();
    register_push(&app, &alice_token, "alices-token").await;
    register_push(&app, &bob_token, "bobs-token").await;

    let path = format!("/channels/{thread}/messages");
    let body = json!({"id": Uuid::now_v7(), "content": "done, @bob", "silent": silent});
    let sent = request("POST", &path, Some(&bot.token), Some(body));
    let sent = app.oneshot(sent).await.unwrap();
    assert_eq!(sent.status(), StatusCode::OK);

    let wanted = if silent { 1 } else { 2 };
    wait_until(
        || mock.all_messages().len() >= wanted,
        Duration::from_secs(5),
    )
    .await;
    // Whoever was not to be woken would have been in the same call.
    let told = mock.all_messages();
    let mut told: Vec<String> = told
        .iter()
        .map(|one| format!("{} {}", one["token"].as_str().unwrap(), one["kind"]))
        .collect();
    told.sort();
    told
}

#[tokio::test]
async fn a_silent_post_wakes_only_whoever_chose_every_message() {
    assert_eq!(pushes(true).await, [r#"alices-token "message""#]);
}

#[tokio::test]
async fn an_ordinary_post_mentions_everybody_in_the_thread() {
    let both = [r#"alices-token "mention""#, r#"bobs-token "mention""#];
    assert_eq!(pushes(false).await, both);
}

#[tokio::test]
async fn a_silent_direct_message_is_unread_and_wakes_nobody() {
    let world = world().await;
    let router = slimm_server::http::router(world.state.clone());
    let store = world.store();
    let bot = store.create_bot("claude", "Claude", Permissions::NONE, world.alice.1);
    let bot = bot.await.expect("bot");
    let dm = store
        .open_dm(bot.bot.user_id, world.bob.1)
        .await
        .unwrap()
        .id;
    let path = format!("/channels/{dm}/messages");
    for (silent, pushes) in [(true, 0), (false, 1)] {
        let body = json!({"id": Uuid::now_v7(), "content": "done", "silent": silent});
        let sent = call(&router, "POST", &path, Some(&bot.token), Some(body)).await;
        assert_eq!(sent.0, StatusCode::OK, "{}", sent.1);
        world.settles().await;
        assert_eq!(world.relay.attempt_count(), pushes, "silent: {silent}");
    }
    assert_eq!(store.unread_count(world.bob.1, dm).await.unwrap(), 2);
}

/// The relay refuses the first try, and what is sent later goes by what was stored.
#[tokio::test]
async fn a_silent_post_that_is_pushed_later_is_no_mention_either() {
    let world = world().await;
    let everything = NotificationPreference::Everything;
    let store = world.store();
    store
        .set_channel_notification_preference(world.bob.1, world.channel, everything)
        .await
        .unwrap();
    let may = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let bot = store.create_bot("claude", "Claude", may, world.alice.1);
    let bot = bot.await.expect("bot");
    let router = slimm_server::http::router(world.state.clone());
    let path = format!("/channels/{}/messages", world.channel);
    for (silent, kind) in [(true, "message"), (false, "mention")] {
        world.relay.refuse_next_call(404, None);
        let body = json!({"id": Uuid::now_v7(), "content": "done, @bob", "silent": silent});
        let sent = call(&router, "POST", &path, Some(&bot.token), Some(body)).await;
        assert_eq!(sent.0, StatusCode::OK, "{}", sent.1);
        world.has_postponed(1).await;
        world.make_due().await;
        world.wake_up().await;
        world.settles().await;
        let last = world.relay.all_messages().pop().unwrap();
        assert_eq!(last["kind"], kind, "silent: {silent}");
    }
}
