// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copied forward leads only to the very message it came from.

use axum::http::StatusCode;
use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};
use slimm_server::http::link_preview::LinkPreviews;
use slimm_server::ids::{MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::api::ask;
use super::world::Side;

/// The forward as somebody reads it in the app.
async fn forwarded(side: &Side, token: &str, (channel, id): (u64, u64)) -> Value {
    let channel = side.id(Kind::Channel, channel).await;
    let id = side.id(Kind::Message, id).await;
    let path = format!("/channels/{channel}/messages/{id}");
    let (status, shown) = ask(side, token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    shown["forwarded"].clone()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_id_in_use_elsewhere_lends_a_forward_neither_name_nor_picture() {
    let spec = Spec {
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let mut side = Side::new("import-forwards", spec).await;
    side.state.link_previews = LinkPreviews::for_test();
    side.with_keeper().await;
    let world = side.fake.world();
    let (from, to) = (world.channels[7].id, world.channels[6].id);
    let (used, free) = (
        side.fake.say(from, 3, "first"),
        side.fake.say(from, 3, "second"),
    );
    let of_used = side.fake.forward((to, 3), (from, used), "first words");
    let of_free = side.fake.forward((to, 3), (from, free), "second words");

    // A post of a webhook in a private channel has the id the first one would get.
    side.begin_agreed().await;
    let store = &side.state.store;
    let lobby = store.create_channel("lobby", "text").await.unwrap().id;
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1");
    let everyone = everyone.fetch_one(&side.pool).await.unwrap();
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    let rule = store.set_role_overwrite(lobby, everyone, none, view).await;
    rule.unwrap();
    let id = side.id(Kind::Message, used).await;
    let post = NewMessage::plain(lobby, side.admin, MessageId(id), "secret");
    store.send_message(post).await.unwrap();
    for sql in [
        "INSERT INTO webhook_message_usernames (message_id, username) VALUES (?, 'Secret')",
        "INSERT INTO webhook_message_pictures (message_id, url) VALUES (?, 'https://example.org/a.png')",
    ] {
        sqlx::query(sql).bind(id).execute(&side.pool).await.unwrap();
    }

    let token = store.open_session(side.admin, "cli").await.unwrap();
    let token = token.access_token;
    let only = Options {
        channels: Some(vec![Snowflake(to)]),
        ..Options::default()
    };
    let full = Options {
        check: Check::Full,
        ..Options::default()
    };
    let nothing = Uuid::nil().to_string();
    let author = side.id(Kind::User, world.people.id(3)).await;
    // Its channel is not chosen, then copied later, then read again after an edit.
    for (options, is_there) in [(only, false), (full.clone(), true), (full, true)] {
        side.start(options).await;
        side.done().await;
        let shown = forwarded(&side, &token, (to, of_used)).await;
        assert_eq!(shown["message_id"], nothing.as_str(), "{shown}");
        assert_eq!(shown["content"], "first words");
        assert!(shown["author_id"].is_null(), "{shown}");
        assert!(shown["webhook_username"].is_null(), "{shown}");
        assert!(shown["webhook_avatar_token"].is_null(), "{shown}");

        let shown = forwarded(&side, &token, (to, of_free)).await;
        let original = side.id(Kind::Message, free).await.to_string();
        let original = if is_there { &original } else { &nothing };
        assert_eq!(shown["message_id"], original.as_str(), "{shown}");
        assert_eq!(shown["content"], "second words");
        let author = is_there.then_some(author.to_string());
        assert_eq!(shown["author_id"].as_str(), author.as_deref(), "{shown}");
        side.fake.edit(to, of_used, "with a word of their own");
        side.begin_agreed().await;
    }
}

/// The channel with the forward is chosen only after its original was deleted on Discord.
#[tokio::test(flavor = "multi_thread")]
async fn a_forward_outlives_an_original_that_was_gone_before_it_came() {
    let spec = Spec {
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new("import-forward-of-gone", spec).await;
    side.with_keeper().await;
    let world = side.fake.world();
    let (from, to) = (world.channels[7].id, world.channels[6].id);
    let original = side.fake.say(from, 3, "first");
    let forward = side.fake.forward((to, 3), (from, original), "first words");
    let only = |channel| Options {
        channels: Some(vec![Snowflake(channel)]),
        check: Check::Full,
        ..Options::default()
    };
    side.begin_agreed().await;
    side.start(only(from)).await;
    side.done().await;
    side.fake.delete(from, original);
    side.begin_agreed().await;
    side.start(only(from)).await;
    side.done().await;
    let gone = "SELECT deleted_at IS NOT NULL FROM messages WHERE id = ?";
    let id = side.id(Kind::Message, original).await;
    let is_gone: bool = sqlx::query_scalar(gone)
        .bind(id)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert!(is_gone, "the original is gone here too");

    side.begin_agreed().await;
    side.start(only(to)).await;
    side.done().await;
    let id = side.id(Kind::Message, forward).await;
    let before: bool = sqlx::query_scalar(gone)
        .bind(id)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    // What every start of the server does.
    side.state.store.backfill_orphaned_forwards().await.unwrap();
    let after: bool = sqlx::query_scalar(gone)
        .bind(id)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert!(!before && !after, "Discord still shows it");
}

/// The Space's last channel stays and is only emptied, so each of its messages leaves a blank row.
#[tokio::test(flavor = "multi_thread")]
async fn a_removed_forward_keeps_neither_words_nor_a_name() {
    let spec = Spec {
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new("import-forward-removed", spec).await;
    side.with_keeper().await;
    let world = side.fake.world();
    let last = world.channels.iter().find(|c| c.name == "archive-2019");
    let last = last.unwrap().id;
    let original = side.fake.say(last, 3, "first");
    side.fake
        .forward((last, 4), (last, original), "words of person 3");
    side.copy(Options::default()).await;
    let named = "SELECT COUNT(*) FROM message_forwards WHERE origin_content = 'words of person 3'
                    AND origin_author_id IS NOT NULL";
    assert_eq!(side.count(named).await, 1);

    let name = side.status().await.guild.unwrap().1;
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    super::removal::removed(&side).await;
    let rows = "SELECT COUNT(*) FROM message_forwards";
    assert!(side.count(rows).await > 0, "no blank row to look at");
    for sql in [
        "SELECT COUNT(*) FROM message_forwards WHERE origin_content <> '' OR origin_author_id IS NOT NULL",
        "SELECT COUNT(*) FROM messages WHERE content <> '' OR author_id IS NOT NULL OR deleted_at IS NULL",
        "SELECT COUNT(*) FROM discord_forward_origins",
        "SELECT COUNT(*) FROM imported_message_extras",
        "SELECT COUNT(*) FROM webhook_message_usernames",
        "SELECT COUNT(*) FROM webhook_message_pictures",
        "SELECT COUNT(*) FROM message_extra_text",
    ] {
        assert_eq!(side.count(sql).await, 0, "{sql}");
    }
}

/// Its original was edited here since, so only the copied forward says who is mentioned in it.
#[tokio::test(flavor = "multi_thread")]
async fn a_forward_passed_on_here_loses_the_name_of_an_erased_person_too() {
    let spec = Spec {
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new("import-forward-passed-on", spec).await;
    side.with_keeper().await;
    let world = side.fake.world();
    let (from, to) = (world.channels[7].id, world.channels[6].id);
    let person = world.people.id(3);
    let said = format!("so <@{person}>");
    let original = side.fake.say(from, 4, &said);
    let forward = side.fake.forward((to, 4), (from, original), &said);
    side.copy(Options::default()).await;

    let store = &side.state.store;
    let token = store.open_session(side.admin, "cli").await.unwrap();
    let copied = side.id(Kind::Message, forward).await;
    let channel = side.id(Kind::Channel, to).await;
    let body =
        serde_json::json!({ "id": Uuid::now_v7(), "content": "", "forwarded_from_id": copied });
    let path = format!("/channels/{channel}/messages");
    let (status, sent) = ask(&side, &token.access_token, ("POST", &path), body).await;
    assert!(status.is_success(), "{status} {sent}");
    let first = MessageId(side.id(Kind::Message, original).await);
    let edited = store.edit_message(first, "something else", side.admin);
    edited.await.unwrap();
    // One of the same original from another time was not passed on from this one.
    let other = "INSERT INTO message_forwards
                 SELECT m.id, f.origin_message_id, f.origin_channel_id, NULL, 5, f.origin_content, NULL
                   FROM messages m, message_forwards f WHERE f.message_id = ? AND m.deleted_at IS NULL
                    AND m.id NOT IN (SELECT message_id FROM message_forwards) LIMIT 1";
    let other = sqlx::query(other).bind(copied);
    other.execute(&side.pool).await.unwrap();
    let named = "SELECT COUNT(*) FROM message_forwards WHERE origin_content = 'so \\@Person 3'";
    assert_eq!(side.count(named).await, 3);

    let who = UserId(side.id(Kind::User, person).await);
    super::erase::erased(&side, who).await;
    assert_eq!(side.count(named).await, 1, "only the one nobody passed on");
    let changed =
        "SELECT COUNT(*) FROM message_forwards WHERE origin_content = 'so \\@Deleted user'";
    assert_eq!(side.count(changed).await, 2);
    let told = "SELECT COUNT(DISTINCT o.message_id) FROM message_ops o JOIN message_forwards f USING (message_id)
                 WHERE o.kind = 'edit' AND f.origin_content = 'so \\@Deleted user'";
    assert_eq!(side.count(told).await, 2);
}
