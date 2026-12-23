// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The edges of rewriting a welcome post: whose message, what the template joins to the name,
//! and how many of its copies are announced live.

use axum::Router;
use axum::http::StatusCode;
use serde_json::json;
use slimm_server::hub::{Event, Hub, MessageEvent};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{NewMessage, Store, welcome_message_id};

use super::space_welcome::{join, messages};
use crate::support;
use support::app::call_as as call;
use support::overwrite_harness::{app, general_channel_id, new_store, register};

pub(super) async fn set_template(router: &Router, root: &str, channel: &str, template: &str) {
    let (status, body) = call(
        router,
        "PATCH",
        "/space/settings",
        root,
        Some(json!({
            "welcome_enabled": true,
            "welcome_channel_id": channel,
            "welcome_message": template,
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

pub(super) async fn joined(router: &Router, store: &Store, root: &str, name: &str) -> UserId {
    let (_, token) = join(router, store, root, name).await;
    let (_, me) = call(router, "GET", "/me", &token, None).await;
    UserId(me["id"].as_str().unwrap().parse().unwrap())
}

pub(super) async fn contents(router: &Router, root: &str, channel: &str) -> Vec<String> {
    messages(router, root, channel)
        .await
        .iter()
        .map(|m| m["content"].as_str().unwrap().to_owned())
        .collect()
}

#[tokio::test]
async fn a_members_own_message_under_the_derived_id_stays_as_written() {
    let (store, _guard) = new_store("slimm-welcome-own-id").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    let sam = store.create_account("sam", "Sam", "h").await.unwrap();
    store.welcome_author().await.unwrap();
    store
        .send_message(NewMessage::plain(
            ChannelId(general.parse().unwrap()),
            UserId(root_id.parse().unwrap()),
            welcome_message_id(sam.id),
            "I wrote @sam here",
        ))
        .await
        .unwrap();

    store.delete_account(sam.id).await.unwrap();

    assert_eq!(
        contents(&router, &root, &general).await,
        ["I wrote @sam here"]
    );
}

#[tokio::test]
async fn a_name_the_template_joins_to_other_characters_is_still_replaced() {
    let (store, _guard) = new_store("slimm-welcome-joined-name").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    set_template(
        &router,
        &root,
        &general,
        "{user}s desk, {user}-san, {user}_ x{user}x",
    )
    .await;
    let sam = joined(&router, &store, &root, "sam").await;

    store.delete_account(sam).await.unwrap();

    assert_eq!(
        contents(&router, &root, &general).await,
        ["Deleted users desk, Deleted user-san, Deleted user_ xDeleted userx"]
    );
}

#[tokio::test]
async fn only_the_newest_copies_are_announced_live_and_all_are_rewritten() {
    const COPIES: usize = 205;
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-many-copies").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let hub = Hub::new();
    let router = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    set_template(&router, &root, &general, "hi {user}").await;
    let sam = joined(&router, &store, &root, "sam").await;
    let post = welcome_message_id(sam);
    let source = store.forward_source(post).await.unwrap().unwrap();
    let channel = ChannelId(general.parse().unwrap());
    let root_id = UserId(root_id.parse().unwrap());
    let mut copies = Vec::new();
    for _ in 0..COPIES {
        let id = MessageId::generate();
        let mut message = NewMessage::plain(channel, root_id, id, "");
        message.forward = Some(source.clone());
        store.send_message(message).await.unwrap();
        copies.push(id);
    }
    let mut rx = hub.subscribe();

    let (status, body) = call(
        &router,
        "DELETE",
        &format!("/members/{}/account", sam.0),
        &root,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    let mut announced = Vec::new();
    while let Ok(event) = rx.try_recv() {
        let event = match event {
            Event::Stamped { event, .. } => *event,
            other => other,
        };
        if let Event::Message(MessageEvent::Edited { message, .. }) = event {
            announced.push(message.id);
        }
    }
    let mut expected = copies[COPIES - 199..].to_vec();
    expected.push(post);
    assert_eq!(announced, expected);
    let still_named: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM message_forwards WHERE origin_content <> 'hi Deleted user'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(still_named, 0);
    let ops = store.message_ops_since(channel, 0, 500).await.unwrap();
    assert_eq!(ops.ops.len(), COPIES + 1);
}
