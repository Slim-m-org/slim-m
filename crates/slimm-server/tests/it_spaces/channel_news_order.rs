// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever hears of changes to channels, and never asks for the list, has it right in the end.

use std::collections::BTreeMap;

use futures_util::future::join_all;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use slimm_server::ids::RoleId;
use slimm_server::permissions::Permissions;

use crate::support::app::{TestApp, register_id_token};

#[tokio::test]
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

/// Does not go by luck: while somebody else tells of a channel, no change is stored.
#[tokio::test]
async fn a_change_is_stored_only_once_the_one_before_was_told() {
    let hub = Hub::new();
    let telling = hub.clone();
    let app = TestApp::start_with("news-turn", |state| state.hub(hub)).await;
    let admin = &app.admin.token;
    let category = app.call("POST", "/categories", admin, Some(json!({"name": "e"})));
    let category = category.await.1["id"].as_str().unwrap().to_owned();
    let filed = json!({"name": "b", "kind": "text", "category_id": category});
    let filed = app.call("POST", "/channels", admin, Some(filed)).await;
    assert!(filed.0.is_success(), "{}", filed.1);
    let first = app.create_channel("a").await;
    let gone = app.create_channel("c").await;
    let everything = async || -> Vec<(String, i64, Option<Vec<u8>>)> {
        let all =
            "SELECT name, position, category_id FROM channels WHERE deleted_at IS NULL ORDER BY id";
        sqlx::query_as(all).fetch_all(&app.pool).await.unwrap()
    };
    let all = app.call("GET", "/channels", admin, None).await.1;
    let mut order: Vec<_> = all
        .as_array()
        .unwrap()
        .iter()
        .map(|one| &one["id"])
        .collect();
    order.reverse();
    let order = json!({"channel_ids": order});
    for (method, path, body) in [
        ("PUT", "/channels/order".to_owned(), Some(order)),
        (
            "PATCH",
            format!("/channels/{first}"),
            Some(json!({"name": "new"})),
        ),
        (
            "POST",
            "/channels".to_owned(),
            Some(json!({"name": "d", "kind": "text"})),
        ),
        ("DELETE", format!("/channels/{gone}"), None),
        ("DELETE", format!("/categories/{category}"), None),
    ] {
        let before = everything().await;
        let told = telling.channel_news().await;
        let change = app.call(method, &path, admin, body);
        let look = async {
            tokio::time::sleep(std::time::Duration::from_millis(150)).await;
            assert_eq!(everything().await, before, "{method} {path}");
            drop(told);
        };
        let ((status, said), ()) = tokio::join!(change, look);
        assert!(status.is_success(), "{method} {path} {said}");
        assert_ne!(everything().await, before, "{method} {path}");
    }
}
