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
