// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever hears of changes to channels, and never asks for the list, has it right in the end.

use std::collections::BTreeMap;
use std::pin::pin;

use futures_util::future::join_all;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use slimm_server::ids::RoleId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use crate::support::app::{TestApp, register_id_token};
use crate::support::wait::{TIMEOUT, held_back, wait_until, wait_until_async};

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn of_orders_made_at_once_the_last_one_stored_is_told_last() {
    let hub = Hub::new();
    let mut events = hub.subscribe();
    let app = TestApp::start_with("news-order", |state| state.hub(hub)).await;
    for name in ["a", "b", "c", "d", "e"] {
        app.create_channel(name).await;
    }
    let admin = &app.admin.token;
    // Several, so that none of them asks too often.
    let role = app.create_role("Movers", Permissions::MANAGE_CHANNELS.bits());
    let role = RoleId(role.await.parse().unwrap());
    let mut movers = Vec::new();
    for name in ["ana", "ben", "cleo", "dan", "eve", "finn"] {
        let (id, token) = register_id_token(&app.store, name).await;
        app.store.assign_role(id, role).await.unwrap();
        movers.push(token);
    }
    let listed = async || -> Vec<(String, i64)> {
        let (_, all) = app.call("GET", "/channels", admin, None).await;
        let all = all.as_array().unwrap().iter();
        all.map(|one| {
            let id = one["id"].as_str().unwrap().to_owned();
            (id, one["position"].as_i64().unwrap())
        })
        .collect()
    };
    let mut known: BTreeMap<String, i64> = listed().await.into_iter().collect();
    for round in 0..28 {
        let ids: Vec<String> = known.keys().cloned().collect();
        let orders = movers.iter().enumerate().map(|(n, mover)| {
            let mut order = ids.clone();
            order.rotate_left((n + round) % ids.len());
            let body: Value = json!({"channel_ids": order});
            app.call("PUT", "/channels/order", mover, Some(body))
        });
        for (status, said) in join_all(orders).await {
            assert_eq!(status, 200, "{said}");
        }
        while let Ok(event) = events.try_recv() {
            if let Event::ChannelUpdated(channel, _) = event {
                known.insert(channel.id.to_string(), channel.position);
            }
        }
        let there: BTreeMap<String, i64> = listed().await.into_iter().collect();
        assert_eq!(known, there, "round {round}");
    }
}

/// Every channel row, as far as its news tells of it.
type Row = (String, i64, Option<Uuid>, Option<i64>);

async fn everything(app: &TestApp) -> Vec<Row> {
    let all = "SELECT name, position, category_id, deleted_at FROM channels ORDER BY id";
    sqlx::query_as(all).fetch_all(&app.pool).await.unwrap()
}

async fn make(app: &TestApp, path: &str, body: Value) -> String {
    let token = &app.admin.token;
    let (status, said) = app.call("POST", path, token, Some(body)).await;
    assert_eq!(status, 200, "{said}");
    said["id"].as_str().unwrap().to_owned()
}

/// Does not go by luck: while somebody else tells of a channel, no change is stored.
#[tokio::test]
async fn a_change_is_stored_only_once_the_one_before_was_told() {
    let hub = Hub::new();
    let telling = hub.clone();
    let app = TestApp::start_with("news-turn", |state| state.hub(hub)).await;
    let admin = &app.admin.token;
    let desk = json!({"id": Uuid::now_v7().to_string(), "name": "desk"});
    let category = make(&app, "/categories", desk).await;
    let (first, second) = (app.create_channel("a").await, app.create_channel("b").await);
    let gone = app.create_channel("c").await;
    let lobby = json!({"name": "lobby", "kind": "voice", "creates_rooms": true});
    let room = format!(
        "/channels/{}/voice/room",
        make(&app, "/channels", lobby).await
    );
    let board = json!({"name": "board", "kind": "canvas", "category_id": category});
    let board = make(&app, "/channels", board).await;
    let mine = Uuid::now_v7();
    let steps: Vec<(&str, String, Option<Value>)> = vec![
        (
            "PUT",
            "/channels/order".into(),
            Some(
                json!({"categories": [{"category_id": category, "channel_ids": [second, first, board]},
                {"category_id": null, "channel_ids": [app.general_channel().await, gone,
                    room.split('/').nth(2).unwrap()]}]}),
            ),
        ),
        (
            "PATCH",
            format!("/channels/{first}"),
            Some(json!({"name": "new"})),
        ),
        (
            "POST",
            "/channels".into(),
            Some(json!({"name": "d", "kind": "text"})),
        ),
        ("DELETE", format!("/channels/{gone}"), None),
        ("POST", room.clone(), None),
        (
            "POST",
            format!("/channels/{board}/canvas/export"),
            Some(json!({"id": mine.to_string(), "name": "copy"})),
        ),
        (
            "POST",
            format!("/channels/{first}/private-threads"),
            Some(json!({"id": Uuid::now_v7(), "name": "ticket"})),
        ),
        ("DELETE", format!("/categories/{category}"), None),
    ];
    let waits = async |method: &str, path: &str, body: Option<Value>| {
        let before = everything(&app).await;
        let told = telling.channel_news().await;
        let mut change = pin!(app.call(method, path, admin, body));
        held_back(change.as_mut(), &app.pool).await;
        assert_eq!(everything(&app).await, before, "{method} {path}");
        drop(told);
        let (status, said) = change.await;
        assert!(status.is_success(), "{method} {path} {said}");
        assert_ne!(everything(&app).await, before, "{method} {path}");
    };
    for (method, path, body) in steps {
        waits(method, &path, body).await;
    }
    let own = make(&app, &room, json!({})).await;
    let renamed = Some(json!({"name": "mine"}));
    waits("PATCH", &format!("/channels/{own}/room"), renamed).await;
}

#[tokio::test]
async fn a_change_is_still_made_and_told_when_its_caller_hangs_up() {
    let hub = Hub::new();
    let telling = hub.clone();
    let app = TestApp::start_with("news-hangup", |state| state.hub(hub)).await;
    let admin = &app.admin.token;
    let (first, second) = (app.create_channel("a").await, app.create_channel("b").await);
    let general = app.general_channel().await;
    let lobby = json!({"name": "lobby", "kind": "voice", "creates_rooms": true});
    let lobby = make(&app, "/channels", lobby).await;
    let order = json!({"channel_ids": [second, first, general, lobby]});
    let mut events = telling.subscribe();
    for (method, path, body) in [
        (
            "PATCH",
            format!("/channels/{first}"),
            Some(json!({"name": "new"})),
        ),
        ("PUT", "/channels/order".to_owned(), Some(order)),
        ("DELETE", format!("/channels/{second}"), None),
        ("POST", format!("/channels/{lobby}/voice/room"), None),
    ] {
        let told = telling.channel_news().await;
        {
            let mut change = pin!(app.call(method, &path, admin, body));
            held_back(change.as_mut(), &app.pool).await;
        }
        drop(told);
        let news = async {
            loop {
                match events.recv().await.unwrap() {
                    Event::ChannelCreated(..)
                    | Event::ChannelUpdated(..)
                    | Event::ChannelDeleted { .. } => break,
                    _ => {}
                }
            }
        };
        let heard = tokio::time::timeout(TIMEOUT, news).await;
        assert!(heard.is_ok(), "{method} {path} was never told");
        // The turn comes back once all of that change's news is out, and is dropped unread.
        drop(telling.channel_news().await);
        while events.try_recv().is_ok() {}
    }
}

#[tokio::test]
async fn a_room_renamed_by_an_account_deletion_is_told_only_in_its_turn() {
    let hub = Hub::new();
    let telling = hub.clone();
    let app = TestApp::start_with("news-turn-account", |state| state.hub(hub)).await;
    let lobby = json!({"name": "lobby", "kind": "voice", "creates_rooms": true});
    let lobby = make(&app, "/channels", lobby).await;
    let path = format!("/channels/{lobby}/voice/room");
    let (status, room) = app.call("POST", &path, &app.member.token, None).await;
    assert!(status.is_success(), "{room}");
    let mut events = telling.subscribe();
    let mut renamed = || {
        std::iter::from_fn(|| events.try_recv().ok())
            .any(|event| matches!(event, Event::ChannelUpdated(..)))
    };

    let told = telling.channel_news().await;
    let path = format!("/members/{}/account", app.member.id);
    // Answers without its clean-up once that has waited a second.
    let (status, said) = app.call("DELETE", &path, &app.admin.token, None).await;
    assert!(status.is_success(), "{said}");
    let name = "SELECT name FROM channels WHERE room_lobby_id IS NOT NULL";
    wait_until_async("the rename", || async {
        let now: String = sqlx::query_scalar(name).fetch_one(&app.pool).await.unwrap();
        now != room["name"]
    })
    .await;
    assert!(!renamed(), "told out of turn");
    drop(told);
    wait_until("the news of the room", renamed).await;
}
