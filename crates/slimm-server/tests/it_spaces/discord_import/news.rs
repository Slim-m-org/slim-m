// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an app that is open hears when copied people change.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use uuid::Uuid;

use super::api::{ask, owner};
use super::claims::{busiest, copied, links, until, written_by};
use super::world::Side;
use crate::support::ws::{Client, connect, serve, settle, user_ticket, wait_for_frame};

/// A member with the app open: their token and their live connection.
async fn onlooker(side: &Side) -> (String, Client) {
    let (token, ticket, _) = user_ticket(&side.state.store, "sam").await;
    let mut live = connect(serve(side.state.clone()).await, &ticket).await;
    settle(&mut live).await;
    (token, live)
}

/// The kinds of news that come within a second, without who is online.
async fn heard(live: &mut Client) -> Vec<Value> {
    let mut news = Vec::new();
    let window = tokio::time::Instant::now() + Duration::from_secs(1);
    while let Ok(frame) =
        tokio::time::timeout_at(window, crate::support::ws::read_frame(live)).await
    {
        if frame["type"] != "presence.changed" {
            news.push(frame);
        }
    }
    news
}

/// Where to read one of `person`'s messages in a channel that `token` may see.
async fn message_seen_by(side: &Side, token: &str, person: UserId) -> String {
    let all: Vec<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT channel_id, max(id) FROM messages WHERE author_id = ? AND deleted_at IS NULL GROUP BY channel_id",
    )
    .bind(person)
    .fetch_all(&side.pool)
    .await
    .unwrap();
    for (channel, message) in all {
        let path = format!("/channels/{channel}/messages/{message}");
        let (status, _) = ask(side, token, ("GET", &path), Value::Null).await;
        if status == StatusCode::OK {
            return path;
        }
    }
    panic!("nothing they wrote is in a channel everybody sees");
}

async fn name_of(side: &Side, token: &str, person: &str) -> Value {
    let path = format!("/users?ids={person}");
    let (status, found) = ask(side, token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{found}");
    found[0]["display_name"].clone()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_open_app_hears_that_the_copied_names_are_hidden() {
    let side = copied("import-names-news").await;
    // The first request of an owner tells everybody who owns the Space, which is other news.
    side.state.store.settle_space_owner().await.unwrap();
    let owner = owner(&side).await;
    let (_, person, _) = busiest(&side).await;
    let person = person.to_string();
    let (token, mut live) = onlooker(&side).await;
    let before = name_of(&side, &token, &person).await;

    let hide = ("PUT", "/discord-import/names");
    let (status, _) = ask(&side, &owner, hide, json!({ "shown": false })).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let after = name_of(&side, &token, &person).await;
    assert_eq!(after, "Discord member");
    assert_ne!(before, after);
    let news = heard(&mut live).await;
    assert!(
        !news.is_empty(),
        "nothing tells an open app that it still shows {before}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn an_open_app_hears_that_one_person_was_claimed() {
    let side = copied("import-claim-news").await;
    let (discord, _, _) = busiest(&side).await;
    let (_, mut live) = onlooker(&side).await;
    let robin = side
        .state
        .store
        .create_user("robin", "Robin")
        .await
        .unwrap();
    links(&side, robin.id, discord).await;
    let told = wait_for_frame(&mut live, "profile.changed", Duration::from_secs(5)).await;
    assert_eq!(told.unwrap()["user_id"], robin.id.to_string());
}

#[tokio::test(flavor = "multi_thread")]
async fn an_open_app_hears_that_claimed_messages_have_another_author() {
    let side = copied("import-moved-news").await;
    let (discord, person, messages) = busiest(&side).await;
    let (token, mut live) = onlooker(&side).await;
    let robin = side
        .state
        .store
        .create_user("robin", "Robin")
        .await
        .unwrap();
    let path = message_seen_by(&side, &token, person).await;
    let (_, read) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(read["author_id"], person.to_string());

    links(&side, robin.id, discord).await;
    until(async || written_by(&side, robin.id).await == messages).await;
    let (_, read) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(read["author_id"], robin.id.to_string());

    let mut news = heard(&mut live).await;
    news.retain(|frame| frame["type"] != "profile.changed" && frame["type"] != "role.changed");
    assert!(
        !news.is_empty(),
        "nothing tells an open app that {messages} messages have another author"
    );
}
