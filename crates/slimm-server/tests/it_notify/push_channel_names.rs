// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A channel named in a message reads by its name on the lock screen of those who see that
//! channel, and as `#channel` for everybody else.

use crypto_box::SecretKey;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use slimm_server::store::NewPrivateThread;
use tower::ServiceExt;

use crate::push_envelope_harness::*;

async fn reader(world: &World, name: &str) -> (UserId, SecretKey) {
    let token = account(&world.store, name, name).await;
    let secret = register_push(&world.app, &token, name, true).await;
    let id = world.store.live_user_id_by_username(name).await;
    let id = id.unwrap().unwrap();
    let everything = NotificationPreference::Everything;
    world
        .store
        .set_channel_notification_preference(id, world.channel_id, everything)
        .await
        .unwrap();
    (id, secret)
}

/// A channel that only `may` see.
async fn secret_channel(world: &World, name: &str, may: UserId) -> ChannelId {
    let store = &world.store;
    let id = store.create_channel(name, "text").await.unwrap().id;
    let (view, none) = (Permissions::VIEW_CHANNEL, Permissions::NONE);
    let roles = store.list_roles().await.unwrap();
    let everyone = roles.iter().find(|role| role.is_everyone).unwrap().id;
    store
        .set_role_overwrite(id, everyone, none, view)
        .await
        .unwrap();
    store
        .set_member_overwrite(id, may, view, none)
        .await
        .unwrap();
    id
}

fn body_of(sent: &Value, name: &str, secret: &SecretKey) -> Value {
    unseal(entry_for(sent, name), secret)["body"].clone()
}

#[tokio::test]
async fn a_channel_is_named_only_to_those_who_see_it() {
    let world = world().await;
    let (insider, insider_key) = reader(&world, "insider").await;
    let (_, outsider_key) = reader(&world, "outsider").await;
    let hidden = secret_channel(&world, "surprise-party", insider).await;
    let gone = world.store.create_channel("old-plans", "text").await;
    let gone = gone.unwrap().id;
    world.store.delete_channel(gone).await.unwrap();
    let (open, made_up) = (world.channel_id, ChannelId::generate());

    send(
        &world,
        &format!("<#{open}> <#{hidden}> <#{gone}> <#{made_up}>"),
    )
    .await;

    let sent = wait_for_capture(&world.captured).await;
    let open = format!("#{SENTINEL_CHANNEL}");
    assert_eq!(
        body_of(&sent, "insider", &insider_key),
        format!("{open} #surprise-party #channel #channel")
    );
    assert_eq!(
        body_of(&sent, "outsider", &outsider_key),
        format!("{open} #channel #channel #channel")
    );
}

#[tokio::test]
async fn a_direct_message_follows_what_its_reader_sees() {
    let world = world().await;
    let author = world.store.live_user_id_by_username("author").await;
    let author = author.unwrap().unwrap();
    let (peer, key) = reader(&world, "peer").await;
    let hidden = secret_channel(&world, "surprise-party", author).await;
    let dm = world.store.open_dm(author, peer).await.unwrap().id;
    let text = format!("<#{}> not <#{hidden}> or <#{dm}>", world.channel_id);

    let message = json!({ "id": uuid::Uuid::now_v7().to_string(), "content": text });
    let path = format!("/channels/{dm}/messages");
    let request = request("POST", &path, Some(&world.author_token), Some(message));
    let answer = world.app.clone().oneshot(request).await.unwrap();
    assert_eq!(answer.status(), axum::http::StatusCode::OK);

    let sent = wait_for_capture(&world.captured).await;
    assert_eq!(
        body_of(&sent, "peer", &key),
        format!("#{SENTINEL_CHANNEL} not #channel or #channel")
    );
}

#[tokio::test]
async fn a_private_thread_is_named_only_to_its_members() {
    let world = world().await;
    let (member, member_key) = reader(&world, "member").await;
    let (_, outsider_key) = reader(&world, "outsider").await;
    let store = &world.store;
    let author = store.live_user_id_by_username("author").await;
    let thread = ChannelId::generate();
    let new = NewPrivateThread {
        id: thread,
        under: world.channel_id,
        name: "ticket",
        slow_mode_seconds: 0,
        by: author.unwrap().unwrap(),
        invitable: true,
    };
    let turn = store.turn().await.unwrap();
    store.start_private_thread(turn, new).await.unwrap();
    let turn = store.turn().await.unwrap();
    store.join_thread(turn, thread, member).await.unwrap();

    send(&world, &format!("see <#{thread}>")).await;

    let sent = wait_for_capture(&world.captured).await;
    assert_eq!(body_of(&sent, "member", &member_key), "see #ticket");
    assert_eq!(body_of(&sent, "outsider", &outsider_key), "see #channel");
}

#[tokio::test]
async fn a_name_goes_only_to_the_reader_who_has_previews_on() {
    let world = world().await;
    let (on, on_key) = reader(&world, "on").await;
    let (off, off_key) = reader(&world, "off").await;
    assert!(world.store.set_push_preview(off, false).await.unwrap());
    let hidden = secret_channel(&world, "surprise-party", on).await;

    send(&world, &format!("<#{hidden}>")).await;

    let sent = wait_for_capture(&world.captured).await;
    assert_eq!(body_of(&sent, "on", &on_key), "#surprise-party");
    let off = unseal(entry_for(&sent, "off"), &off_key);
    assert!(off.get("body").is_none_or(Value::is_null), "{off}");
}

/// The text is cut after the names are in it, so a full one still fits what the relay takes.
#[tokio::test]
async fn a_text_full_of_long_names_still_fits() {
    let world = world().await;
    let (_, key) = reader(&world, "peer").await;
    let name = "\u{1F389}".repeat(60);
    let long = world.store.create_channel(&name, "text").await.unwrap().id;
    send(&world, &format!("<#{long}> ").repeat(40)).await;
    let sent = wait_for_capture(&world.captured).await;
    let body = body_of(&sent, "peer", &key);
    let body = body.as_str().expect("the text came along");
    assert!(body.starts_with("#\u{1F389}") && !body.contains("<#"));
    assert_eq!(body.chars().count(), 161);
}
