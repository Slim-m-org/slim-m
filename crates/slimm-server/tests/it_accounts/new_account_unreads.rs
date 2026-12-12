// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A new account starts with nothing unread: everything said before it joined is history, not news.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{MessageId, UserId};
use slimm_server::store::NewMessage;

use super::trial_accounts::world;
use crate::support::app::call;

async fn unread_total(w: &super::trial_accounts::World, token: &str) -> i64 {
    let (status, body) = call(&w.router, "GET", "/read-states", Some(token), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body.as_array()
        .unwrap()
        .iter()
        .map(|row: &Value| row["unread"].as_i64().unwrap_or(0))
        .sum()
}

async fn history(w: &super::trial_accounts::World) -> UserId {
    let admin = w.store.create_user("poster", "poster").await.unwrap().id;
    for name in ["general", "lounge"] {
        let channel = w.store.create_channel(name, "text").await.unwrap();
        for i in 0..3 {
            w.store
                .send_message(NewMessage::plain(
                    channel.id,
                    admin,
                    MessageId::generate(),
                    &format!("before {i} @everyone"),
                ))
                .await
                .unwrap();
        }
    }
    let empty = w.store.create_channel("quiet", "text").await.unwrap();
    assert_eq!(empty.name, "quiet");
    admin
}

#[tokio::test]
async fn a_trial_account_starts_with_no_unreads() {
    let w = world(true).await;
    history(&w).await;
    let (token, _) = w.trial("newcomer").await;
    assert_eq!(unread_total(&w, &token).await, 0);
}

#[tokio::test]
async fn an_invited_account_starts_with_no_unreads() {
    let w = world(false).await;
    history(&w).await;
    let code = w.invite(false).await;
    let (status, body) = call(
        &w.router,
        "POST",
        "/auth/register",
        None,
        Some(json!({
            "username": "invited",
            "password": "hunter2hunter2",
            "device_name": "cli",
            "invite_code": code,
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let token = body["access_token"].as_str().unwrap();
    assert_eq!(unread_total(&w, token).await, 0);
}

#[tokio::test]
async fn what_is_said_after_joining_is_unread() {
    let w = world(true).await;
    let admin = history(&w).await;
    let (token, _) = w.trial("newcomer").await;
    let general = w.store.list_channels().await.unwrap();
    let general = general.iter().find(|c| c.name == "general").unwrap();
    w.store
        .send_message(NewMessage::plain(
            general.id,
            admin,
            MessageId::generate(),
            "after",
        ))
        .await
        .unwrap();
    assert_eq!(unread_total(&w, &token).await, 1);
}
