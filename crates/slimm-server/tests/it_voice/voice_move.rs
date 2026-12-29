// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving someone between voice calls (decision 0071): the permission in
//! both channels, who may be moved where, the audit entry, and the frame
//! that reaches only the moved account.

use std::sync::atomic::Ordering;
use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::http;
use slimm_server::permissions::Permissions;
use slimm_server::store::ChannelPatch;
use tokio::net::TcpListener;
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, request_json};
use world::{connect, frames, world};

mod world;

#[tokio::test]
async fn a_mover_takes_someone_to_the_other_call_and_it_is_audited() {
    let w = world().await;
    let status = w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(w.present(w.lobby), vec![w.carol.0.to_string()]);

    let response = http::router(w.state.clone())
        .oneshot(support::app::request(
            "GET",
            "/reports/history?limit=20",
            Some(&w.admin),
            None,
        ))
        .await
        .unwrap();
    let history = json_body(response).await;
    let entry = history
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["action"] == "voice_move")
        .unwrap_or_else(|| panic!("no voice_move in {history}"));
    assert_eq!(entry["subject_id"], json!(w.bob.0.to_string()));
    assert_eq!(entry["actor_id"], json!(w.mover.0.to_string()));
    assert_eq!(entry["reason"], "lobby to games");
}

#[tokio::test]
async fn moving_needs_the_permission_in_both_channels() {
    let w = world().await;
    assert_eq!(
        w.move_to(&w.carol.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::FORBIDDEN,
        "joining a call is not moving people out of it"
    );
    for denied in [w.lobby, w.games] {
        w.state
            .store
            .set_member_overwrite(
                denied,
                w.mover.0,
                Permissions::NONE,
                Permissions::MOVE_MEMBERS,
            )
            .await
            .unwrap();
        assert_eq!(
            w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
            StatusCode::FORBIDDEN
        );
        w.state
            .store
            .set_member_overwrite(denied, w.mover.0, Permissions::NONE, Permissions::NONE)
            .await
            .unwrap();
    }
    assert_eq!(w.present(w.lobby).len(), 2, "nothing moved");
}

#[tokio::test]
async fn a_timeout_takes_the_right_to_move_people_away() {
    let w = world().await;
    let store = &w.state.store;
    let actor = store.authenticate(&w.admin).await.unwrap().unwrap().user_id;
    let far = std::time::UNIX_EPOCH.elapsed().unwrap() + Duration::from_secs(60);
    let until = far.as_millis() as i64;
    store
        .set_member_timeout(w.mover.0, until, None, actor)
        .await
        .unwrap();
    let uri = format!("/channels/{}/voice/participants/{}/move", w.lobby, w.bob.0);
    let body = json!({ "to_channel_id": w.games.to_string() });
    let response = http::router(w.state.clone())
        .oneshot(request_json("POST", &uri, &w.mover.1, body))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::FORBIDDEN);
    assert_eq!(json_body(response).await["code"], "timed_out");
    assert_eq!(w.present(w.lobby).len(), 2, "nobody moved");

    store.clear_member_timeout(w.mover.0, actor).await.unwrap();
    let status = w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn an_administrator_can_move_and_a_bot_can_hold_the_permission() {
    let w = world().await;
    assert_eq!(
        w.move_to(&w.admin, w.lobby, w.bob.0, w.games).await,
        StatusCode::NO_CONTENT
    );
    let admin_id = w
        .state
        .store
        .authenticate(&w.admin)
        .await
        .unwrap()
        .unwrap()
        .user_id;
    let bot = w
        .state
        .store
        .create_bot(
            "mover-bot",
            "mover-bot",
            Permissions::MOVE_MEMBERS,
            admin_id,
        )
        .await
        .unwrap();
    assert_eq!(
        w.move_to(&bot.token, w.lobby, w.carol.0, w.games).await,
        StatusCode::NO_CONTENT
    );
    assert!(w.present(w.lobby).is_empty());
}

#[tokio::test]
async fn someone_who_cannot_see_the_destination_is_not_moved() {
    let w = world().await;
    w.state
        .store
        .set_member_overwrite(
            w.games,
            w.bob.0,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::CONFLICT
    );
    assert!(w.present(w.lobby).contains(&w.bob.0.to_string()));
}

#[tokio::test]
async fn a_full_destination_refuses_the_move() {
    let w = world().await;
    w.state
        .store
        .update_channel_settings(
            w.games,
            ChannelPatch {
                user_limit: Some(1),
                ..ChannelPatch::default()
            },
        )
        .await
        .unwrap();
    w.put(w.games, &[w.mover.0]);
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::CONFLICT
    );
    assert_eq!(
        w.move_to(&w.admin, w.lobby, w.bob.0, w.games).await,
        StatusCode::CONFLICT,
        "not even for an administrator"
    );
}

#[tokio::test]
async fn someone_who_is_not_in_the_call_cannot_be_moved() {
    let w = world().await;
    w.put(w.lobby, &[w.carol.0]);
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn the_destination_must_be_another_voice_channel() {
    let w = world().await;
    let text = w
        .state
        .store
        .create_channel("chat", "text")
        .await
        .unwrap()
        .id;
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, text).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.lobby).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        w.move_raw(
            &w.mover.1,
            &w.lobby.to_string(),
            &w.bob.0.to_string(),
            json!({ "to_channel_id": "nope" })
        )
        .await,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn only_the_moved_account_hears_about_it() {
    let w = world().await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let router = http::router(w.state.clone());
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    let mut bob = connect(&w, addr, &w.bob.1).await;
    let mut carol = connect(&w, addr, &w.carol.1).await;

    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::NO_CONTENT
    );

    let heard = frames(&mut bob).await;
    assert_eq!(heard.len(), 1, "{heard:?}");
    assert_eq!(heard[0]["from_channel_id"], json!(w.lobby.to_string()));
    assert_eq!(heard[0]["to_channel_id"], json!(w.games.to_string()));
    assert_eq!(heard[0]["to_channel_name"], "games");
    assert_eq!(heard[0]["moved_by_name"], "mover");
    assert!(frames(&mut carol).await.is_empty());
}

#[tokio::test]
async fn a_moderator_who_cannot_see_a_call_reads_a_placeholder_instead_of_its_name() {
    let w = world().await;
    let readers = w
        .state
        .store
        .create_role("readers", Permissions::MANAGE_MESSAGES, false)
        .await
        .unwrap();
    let reader = support::app::register_id_token(&w.state.store, "reader").await;
    w.state.store.assign_role(reader.0, readers).await.unwrap();
    w.state
        .store
        .set_member_overwrite(
            w.games,
            reader.0,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::NO_CONTENT
    );

    let response = http::router(w.state.clone())
        .oneshot(support::app::request(
            "GET",
            "/reports/history?limit=20",
            Some(&reader.1),
            None,
        ))
        .await
        .unwrap();
    let history = json_body(response).await;
    let entry = history
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["action"] == "voice_move")
        .unwrap_or_else(|| panic!("no voice_move in {history}"));
    assert_eq!(entry["reason"], "lobby to a private channel");
}

#[tokio::test]
async fn a_failed_sfu_removal_publishes_no_move_and_writes_no_audit_row() {
    let w = world().await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let router = http::router(w.state.clone());
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    let mut bob = connect(&w, addr, &w.bob.1).await;
    w.sfu_failing.store(true, Ordering::SeqCst);

    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, w.bob.0, w.games).await,
        StatusCode::SERVICE_UNAVAILABLE
    );

    assert!(frames(&mut bob).await.is_empty(), "the move was announced");
    let response = http::router(w.state.clone())
        .oneshot(support::app::request(
            "GET",
            "/reports/history?limit=20",
            Some(&w.admin),
            None,
        ))
        .await
        .unwrap();
    let history = json_body(response).await;
    assert!(
        history
            .as_array()
            .unwrap()
            .iter()
            .all(|e| e["action"] != "voice_move"),
        "the move was audited: {history}"
    );
}

#[tokio::test]
async fn a_bot_cannot_be_moved() {
    let w = world().await;
    let admin_id = w
        .state
        .store
        .authenticate(&w.admin)
        .await
        .unwrap()
        .unwrap()
        .user_id;
    let bot = w
        .state
        .store
        .create_bot("music", "music", Permissions::NONE, admin_id)
        .await
        .unwrap();
    w.put(w.lobby, &[w.bob.0, bot.bot.user_id]);
    assert_eq!(
        w.move_to(&w.mover.1, w.lobby, bot.bot.user_id, w.games)
            .await,
        StatusCode::CONFLICT
    );
    assert!(w.present(w.lobby).contains(&bot.bot.user_id.to_string()));
}
