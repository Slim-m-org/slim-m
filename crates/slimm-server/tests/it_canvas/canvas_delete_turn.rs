// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A deleted channel is told of before its board is purged, and nothing of the board stays.

use std::pin::pin;

use futures_util::poll;
use serde_json::json;
use slimm_server::hub::Hub;
use slimm_server::ids::{CanvasObjectId, ChannelId, UserId};
use slimm_server::store::PlaceRequest;

use crate::support::app::TestApp;
use crate::support::wait::held_back;

/// Several batches of the purge, so that it is still at work when the next change gets its turn.
const OBJECTS: i64 = 1000;

async fn board(app: &TestApp, actor: UserId) -> ChannelId {
    let body = json!({"name": "board", "kind": "canvas"});
    let (status, made) = app
        .call("POST", "/channels", &app.admin.token, Some(body))
        .await;
    assert!(status.is_success(), "{made}");
    let id = ChannelId(made["id"].as_str().unwrap().parse().unwrap());
    let request = PlaceRequest {
        kind: "stroke",
        bounds: (0.0, 0.0, 1.0, 1.0),
        props: "{}",
        attachment: None,
    };
    app.store
        .place_canvas_object(id, actor, CanvasObjectId::generate(), request)
        .await
        .expect("placed");
    // The rest are copies of the first, far quicker than placing each.
    let columns: Vec<String> = sqlx::query_scalar(
        "SELECT name FROM pragma_table_info('canvas_objects') WHERE name NOT IN ('id', 'seq', 'rt_id')",
    )
    .fetch_all(&app.pool)
    .await
    .unwrap();
    let columns = columns.join(", ");
    let copies = format!(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {}) \
         INSERT INTO canvas_objects (id, seq, {columns}) \
         SELECT randomblob(16), seq + n.i, {columns} FROM canvas_objects, n",
        OBJECTS - 1
    );
    sqlx::query(sqlx::AssertSqlSafe(copies))
        .execute(&app.pool)
        .await
        .unwrap();
    assert_eq!(left(app, id).await, OBJECTS);
    id
}

async fn left(app: &TestApp, channel: ChannelId) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM canvas_objects WHERE channel_id = ?")
        .bind(channel)
        .fetch_one(&app.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn the_next_change_has_its_turn_before_the_board_is_purged() {
    let hub = Hub::new();
    let telling = hub.clone();
    let app = TestApp::start_with("delete-turn", |state| state.hub(hub)).await;
    let actor = app.admin.id;
    let id = board(&app, actor).await;

    let told = telling.channel_news().await;
    let path = format!("/channels/{id}");
    let mut delete = pin!(app.call("DELETE", &path, &app.admin.token, None));
    held_back(delete.as_mut(), &app.pool).await;
    // Queued behind the delete, so it has the turn as soon as the delete gives it up.
    let mut next = pin!(telling.channel_news());
    assert!(poll!(next.as_mut()).is_pending());
    drop(told);
    let (said, then) = tokio::join!(delete, async {
        let _turn = next.await;
        left(&app, id).await
    });
    assert!(said.0.is_success(), "{}", said.1);
    assert!(then > 0, "the turn was held until the board was gone");
    assert_eq!(left(&app, id).await, 0);
}

#[tokio::test]
async fn what_a_failed_purge_leaves_the_canvas_sweep_takes() {
    let app = TestApp::start("delete-purge-failed").await;
    let id = board(&app, app.admin.id).await;
    let refuse = "CREATE TRIGGER boom BEFORE DELETE ON canvas_objects \
                  BEGIN SELECT RAISE(ABORT, 'boom'); END";
    sqlx::query(refuse).execute(&app.pool).await.unwrap();

    let path = format!("/channels/{id}");
    let (status, said) = app.call("DELETE", &path, &app.admin.token, None).await;
    assert!(status.is_success(), "{said}");
    assert_eq!(left(&app, id).await, OBJECTS);

    sqlx::query("DROP TRIGGER boom")
        .execute(&app.pool)
        .await
        .unwrap();
    app.store.sweep_canvas_ops().await.unwrap();
    assert_eq!(left(&app, id).await, 0);
}
