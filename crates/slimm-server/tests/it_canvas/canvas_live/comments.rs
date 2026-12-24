// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Comment threads pinned to canvas objects: the routes, their gates, the live frame, mention
//! resolution, and the cascade when an object is erased for good.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::http::{self, AppState};
use slimm_server::ids::{CanvasObjectId, ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{PlaceRequest, Store};
use tower::ServiceExt;
use uuid::Uuid;

use super::fixtures::{connect, new_store, post_json, read_frame, serve, user_ticket};
use crate::support;

struct Board {
    state: AppState,
    channel: ChannelId,
    object: String,
    alice: (String, UserId),
    bob: (String, UserId),
}

async fn call(
    state: &AppState,
    method: &str,
    uri: &str,
    token: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let mut builder = Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"));
    let body = match body {
        Some(body) => {
            builder = builder.header("content-type", "application/json");
            Body::from(body.to_string())
        }
        None => Body::empty(),
    };
    let response = http::router(state.clone())
        .oneshot(builder.body(body).unwrap())
        .await
        .unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

async fn place_note(state: &AppState, channel: ChannelId, token: &str) -> String {
    let body = json!({
        "id": Uuid::now_v7().to_string(), "kind": "note",
        "x": 1.0, "y": 1.0, "w": 100.0, "h": 60.0,
        "props": { "text": "hi", "color": "annotation" },
    });
    let request = post_json(&format!("/channels/{channel}/canvas/objects"), token, body);
    let response = http::router(state.clone()).oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::CREATED);
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    let placed: Value = serde_json::from_slice(&bytes).unwrap();
    placed["id"].as_str().unwrap().to_owned()
}

/// Alice administers the deployment; bob is an ordinary member of a canvas channel with one note.
async fn board() -> (Board, support::TestDbGuard) {
    let (store, guard) = new_store().await;
    let state = support::app::state(store.clone());
    let (alice_access, _ticket, alice) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(alice).await.unwrap();
    let (bob_access, _ticket, bob) = user_ticket(&store, "bob").await;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let object = place_note(&state, channel, &bob_access).await;
    let board = Board {
        state,
        channel,
        object,
        alice: (alice_access, alice),
        bob: (bob_access, bob),
    };
    (board, guard)
}

impl Board {
    fn comments(&self) -> String {
        format!(
            "/channels/{}/canvas/objects/{}/comments",
            self.channel, self.object
        )
    }

    async fn comment(&self, token: &str, body: &str) -> (StatusCode, Value) {
        let payload = json!({ "id": Uuid::now_v7().to_string(), "body": body });
        call(&self.state, "POST", &self.comments(), token, Some(payload)).await
    }
}

#[tokio::test]
async fn a_thread_round_trips_and_a_replay_stores_and_publishes_nothing() {
    let (store, _guard) = new_store().await;
    let state = support::app::state(store.clone());
    let (alice_access, _alice_ticket, alice) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(alice).await.unwrap();
    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;
    let object = place_note(&state, channel, &alice_access).await;
    assert_eq!(
        read_frame(&mut bob_ws).await["type"],
        "canvas.object.placed"
    );

    let uri = format!("/channels/{channel}/canvas/objects/{object}/comments");
    let id = Uuid::now_v7().to_string();
    let payload = json!({ "id": id, "body": "needs a source" });
    for _ in 0..2 {
        let (status, comment) =
            call(&state, "POST", &uri, &alice_access, Some(payload.clone())).await;
        assert_eq!(status, StatusCode::CREATED);
        assert_eq!(comment["id"], id);
    }
    let (status, thread) = call(&state, "GET", &uri, &alice_access, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(thread["comments"].as_array().unwrap().len(), 1);
    assert_eq!(thread["resolved"], false);

    let created = read_frame(&mut bob_ws).await;
    assert_eq!(created["type"], "canvas.comment.changed");
    assert_eq!(created["action"], "created");
    assert_eq!(created["comment"]["body"], "needs a source");
    let (_, counts) = call(
        &state,
        "GET",
        &format!("/channels/{channel}/canvas/comment-counts"),
        &alice_access,
        None,
    )
    .await;
    let after = counts["version"].as_i64().unwrap();
    assert_eq!(
        created["version"].as_i64().unwrap(),
        after,
        "the replay took no version"
    );
}

#[tokio::test]
async fn only_the_author_edits_and_a_moderator_may_delete_any() {
    let (board, _guard) = board().await;
    let (status, mine) = board.comment(&board.bob.0, "first").await;
    assert_eq!(status, StatusCode::CREATED);
    let one = format!("{}/{}", board.comments(), mine["id"].as_str().unwrap());

    let edit = Some(json!({ "body": "rewritten" }));
    let (status, _) = call(&board.state, "PATCH", &one, &board.alice.0, edit.clone()).await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "a moderator does not edit for someone"
    );
    let (status, edited) = call(&board.state, "PATCH", &one, &board.bob.0, edit).await;
    assert_eq!(status, StatusCode::OK);
    assert!(edited["edited_at"].is_i64());

    let (_, other) = board.comment(&board.alice.0, "second").await;
    let theirs = format!("{}/{}", board.comments(), other["id"].as_str().unwrap());
    let (status, _) = call(&board.state, "DELETE", &theirs, &board.bob.0, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    for token in [&board.alice.0, &board.alice.0] {
        let (status, _) = call(&board.state, "DELETE", &one, token, None).await;
        assert_eq!(
            status,
            StatusCode::NO_CONTENT,
            "a moderator deletes, and a repeat is quiet"
        );
    }
    let (_, thread) = call(&board.state, "GET", &board.comments(), &board.bob.0, None).await;
    let bodies: Vec<&str> = thread["comments"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["body"].as_str().unwrap())
        .collect();
    assert_eq!(bodies, ["second"]);
}

#[tokio::test]
async fn resolving_is_idempotent_and_a_new_comment_reopens_the_thread() {
    let (board, _guard) = board().await;
    let resolution = format!(
        "/channels/{}/canvas/objects/{}/comment-resolution",
        board.channel, board.object
    );
    let (status, _) = call(&board.state, "PUT", &resolution, &board.bob.0, None).await;
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "an empty thread has nothing to resolve"
    );

    board.comment(&board.bob.0, "question").await;
    for _ in 0..2 {
        let (status, _) = call(&board.state, "PUT", &resolution, &board.bob.0, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }
    let (_, thread) = call(&board.state, "GET", &board.comments(), &board.bob.0, None).await;
    assert_eq!(thread["resolved"], true);

    board.comment(&board.alice.0, "one more thing").await;
    let (_, thread) = call(&board.state, "GET", &board.comments(), &board.bob.0, None).await;
    assert_eq!(
        thread["resolved"], false,
        "a new comment reopens a resolved thread"
    );
    let (status, _) = call(&board.state, "DELETE", &resolution, &board.bob.0, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn a_spectator_reads_but_cannot_write_and_a_member_who_cannot_see_the_channel_reads_nothing()
{
    let (store, _guard) = new_store().await;
    let state = support::app::state(store.clone());
    let (alice_access, _t, alice) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(alice).await.unwrap();
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let (carol_access, _t, carol) = user_ticket(&store, "carol").await;
    let (dave_access, _t, dave) = user_ticket(&store, "dave").await;
    store
        .set_member_overwrite(channel, carol, Permissions::NONE, Permissions::USE_CANVAS)
        .await
        .unwrap();
    store
        .set_member_overwrite(channel, dave, Permissions::NONE, Permissions::VIEW_CHANNEL)
        .await
        .unwrap();
    let object = place_note(&state, channel, &alice_access).await;
    let uri = format!("/channels/{channel}/canvas/objects/{object}/comments");
    let payload = json!({ "id": Uuid::now_v7().to_string(), "body": "hello" });
    let (status, _) = call(&state, "POST", &uri, &alice_access, Some(payload.clone())).await;
    assert_eq!(status, StatusCode::CREATED);

    let (status, thread) = call(&state, "GET", &uri, &carol_access, None).await;
    assert_eq!(
        (status, thread["comments"].as_array().map(Vec::len)),
        (StatusCode::OK, Some(1))
    );
    let write = json!({ "id": Uuid::now_v7().to_string(), "body": "let me in" });
    let (status, _) = call(&state, "POST", &uri, &carol_access, Some(write)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = call(&state, "GET", &uri, &dave_access, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn counts_list_live_commented_objects_with_their_resolved_flag() {
    let (board, _guard) = board().await;
    let other = place_note(&board.state, board.channel, &board.bob.0).await;
    board.comment(&board.bob.0, "one").await;
    board.comment(&board.alice.0, "two").await;
    let counts_uri = format!("/channels/{}/canvas/comment-counts", board.channel);
    let (_, counts) = call(&board.state, "GET", &counts_uri, &board.bob.0, None).await;
    let rows = counts["objects"].as_array().unwrap();
    assert_eq!(rows.len(), 1, "the uncommented note is absent: {other}");
    assert_eq!(
        (rows[0]["object_id"].as_str(), rows[0]["count"].as_i64()),
        (Some(board.object.as_str()), Some(2))
    );

    let resolution = format!(
        "/channels/{}/canvas/objects/{}/comment-resolution",
        board.channel, board.object
    );
    call(&board.state, "PUT", &resolution, &board.bob.0, None).await;
    let (_, counts) = call(&board.state, "GET", &counts_uri, &board.bob.0, None).await;
    assert_eq!(counts["objects"][0]["resolved"], true);
}

#[tokio::test]
async fn a_mention_reaches_a_viewer_and_skips_a_blocker_and_someone_who_cannot_see_the_board() {
    let (store, _guard) = new_store().await;
    let state = support::app::state(store.clone());
    let (alice_access, _t, alice) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(alice).await.unwrap();
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let (_t1, _t2, bob) = user_ticket(&store, "bob").await;
    let (_t1, _t2, blocker) = user_ticket(&store, "carol").await;
    let (_t1, _t2, hidden) = user_ticket(&store, "dave").await;
    store.block_user(blocker, alice).await.unwrap();
    store
        .set_member_overwrite(
            channel,
            hidden,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let object = place_note(&state, channel, &alice_access).await;
    let uri = format!("/channels/{channel}/canvas/objects/{object}/comments");
    let payload = json!({ "id": Uuid::now_v7().to_string(), "body": "@bob @carol @dave look" });
    let (status, comment) = call(&state, "POST", &uri, &alice_access, Some(payload)).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(comment["mentions"], json!([bob.to_string()]));

    let one = format!("{uri}/{}", comment["id"].as_str().unwrap());
    let edited = json!({ "body": "no names now" });
    let (_, comment) = call(&state, "PATCH", &one, &alice_access, Some(edited)).await;
    assert_eq!(
        comment["mentions"],
        json!([]),
        "an edit resolves mentions again"
    );
}

#[tokio::test]
async fn erasing_an_object_for_good_takes_its_comments_with_it() {
    let (path, _guard) = support::TestDbGuard::new("slimm-canvas-comments");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    let store = Store::new(pool.clone());
    let user = store.create_user("alice", "alice").await.unwrap().id;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let object = CanvasObjectId::generate();
    let request = PlaceRequest {
        kind: "stroke",
        bounds: (0.0, 0.0, 10.0, 10.0),
        props: "{}",
        attachment: None,
    };
    store
        .place_canvas_object(channel, user, object, request)
        .await
        .unwrap();
    let id = slimm_server::ids::CanvasCommentId::generate();
    store
        .create_canvas_comment((channel, object), (id, user), "gone soon", &[user])
        .await
        .unwrap();
    store.set_message_retention_days(30).await.unwrap();
    store
        .submit_canvas_op(
            channel,
            user,
            slimm_server::ids::CanvasOpId::generate(),
            true,
            slimm_server::store::CanvasOpRequest::Remove(vec![object]),
        )
        .await
        .unwrap();
    support::canvas::age_canvas_history(&pool, 40).await;

    let before: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM canvas_comment_mentions")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(before, 1, "the mention was stored before the sweep");

    store.sweep_canvas_ops().await.unwrap();

    for table in ["canvas_comments", "canvas_comment_mentions"] {
        let rows: i64 =
            sqlx::query_scalar(sqlx::AssertSqlSafe(format!("SELECT COUNT(*) FROM {table}")))
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(rows, 0, "{table} outlived its object");
    }
}

#[tokio::test]
async fn each_change_is_one_frame_and_the_versions_only_climb() {
    let (store, _guard) = new_store().await;
    let state = support::app::state(store.clone());
    let (alice_access, _alice_ticket, alice) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(alice).await.unwrap();
    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let object = place_note(&state, channel, &alice_access).await;
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    let comments = format!("/channels/{channel}/canvas/objects/{object}/comments");
    let id = Uuid::now_v7().to_string();
    let one = format!("{comments}/{id}");
    let resolution = format!("/channels/{channel}/canvas/objects/{object}/comment-resolution");
    let body = Some(json!({ "id": id, "body": "first" }));
    call(&state, "POST", &comments, &alice_access, body).await;
    let edit = Some(json!({ "body": "second" }));
    call(&state, "PATCH", &one, &alice_access, edit).await;
    call(&state, "PUT", &resolution, &alice_access, None).await;
    call(&state, "DELETE", &resolution, &alice_access, None).await;
    call(&state, "DELETE", &one, &alice_access, None).await;

    let mut actions = Vec::new();
    let mut versions = Vec::new();
    for _ in 0..5 {
        let frame = read_frame(&mut bob_ws).await;
        assert_eq!(frame["type"], "canvas.comment.changed");
        actions.push(frame["action"].as_str().unwrap().to_owned());
        versions.push(frame["version"].as_i64().unwrap());
    }
    assert_eq!(
        actions,
        ["created", "edited", "resolved", "reopened", "deleted"]
    );
    assert!(
        versions.windows(2).all(|pair| pair[0] < pair[1]),
        "{versions:?}"
    );
}

#[tokio::test]
async fn a_blocked_authors_comments_are_not_counted_even_once_their_account_is_gone() {
    let (board, _guard) = board().await;
    let (alice, alice_id) = (&board.alice.0, board.alice.1);
    let (bob, bob_id) = (&board.bob.0, board.bob.1);
    assert_eq!(board.comment(alice, "mine").await.0, StatusCode::CREATED);
    assert_eq!(board.comment(bob, "theirs").await.0, StatusCode::CREATED);
    board
        .state
        .store
        .block_user(alice_id, bob_id)
        .await
        .unwrap();

    let counts = format!("/channels/{}/canvas/comment-counts", board.channel);
    let count_for = async |token: &str| {
        let (_, body) = call(&board.state, "GET", &counts, token, None).await;
        body["objects"][0]["count"].as_i64()
    };
    assert_eq!(count_for(alice).await, Some(1));
    assert_eq!(count_for(bob).await, Some(2));

    board.state.store.delete_account(bob_id).await.unwrap();

    assert_eq!(count_for(alice).await, Some(1));
    let (_, thread) = call(&board.state, "GET", &board.comments(), alice, None).await;
    assert_eq!(thread["comments"][1]["author_id"], bob_id.to_string());
}
