// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Canvas frames (decision 0145): membership is `props.frame_id`, a drop is an edit, and a frame
//! moves, deletes and releases its members through the ordinary ops and `ops/batch`.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;

use crate::canvas_edges::{Rig, edge, end, note_at, rig};
use crate::canvas_ops::fixtures::{edit_op, id, member, move_op, remove, restore};

fn frame_body(at: (f64, f64, f64, f64), props: Value) -> Value {
    json!({ "id": id(), "kind": "frame", "x": at.0, "y": at.1, "w": at.2, "h": at.3, "props": props })
}

async fn batch(rig: &Rig, ops: Vec<Value>) -> (StatusCode, Value) {
    let response = rig
        .app
        .clone()
        .oneshot(
            Request::builder()
                .method("POST")
                .uri(format!("/channels/{}/canvas/ops/batch", rig.channel))
                .header("authorization", format!("Bearer {}", rig.root))
                .header("content-type", "application/json")
                .body(Body::from(
                    serde_json::to_vec(&json!({ "ops": ops })).unwrap(),
                ))
                .unwrap(),
        )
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

impl Rig {
    async fn frame(&self, at: (f64, f64, f64, f64)) -> String {
        let (status, body) = self
            .place(&self.root, frame_body(at, json!({ "title": "Doing" })))
            .await;
        assert_eq!(status, StatusCode::CREATED, "{body}");
        body["id"].as_str().unwrap().to_owned()
    }

    async fn frame_in(&self, parent: &str, at: (f64, f64, f64, f64)) -> (StatusCode, Value) {
        self.place(&self.root, frame_body(at, json!({ "frame_id": parent })))
            .await
    }

    async fn note_in(&self, frame: &str, x: f64, y: f64) -> String {
        let mut body = note_at(&id(), x, y);
        body["props"]["frame_id"] = json!(frame);
        let (status, placed) = self.place(&self.root, body).await;
        assert_eq!(status, StatusCode::CREATED, "{placed}");
        placed["id"].as_str().unwrap().to_owned()
    }

    async fn set_frame(&self, object: &str, frame: Value) -> (StatusCode, Value) {
        let body = edit_op(&id(), object, json!({ "frame_id": frame }));
        self.op(&self.root, body).await
    }

    async fn members_of(&self, frame: &str) -> i64 {
        self.count(&format!(
            "SELECT COUNT(*) FROM canvas_frame_members WHERE frame_id = X'{}'",
            frame.replace('-', "")
        ))
        .await
    }
}

#[tokio::test]
async fn a_frame_is_placed_with_a_title_and_holds_the_objects_that_name_it() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let inside = rig.note_in(&frame, 20.0, 40.0).await;
    assert_eq!(rig.props(&inside).await["frame_id"], json!(frame));
    assert_eq!(rig.props(&frame).await["title"], "Doing");
    assert_eq!(rig.members_of(&frame).await, 1);
}

#[tokio::test]
async fn a_frame_outside_the_board_is_refused() {
    let rig = rig().await;
    let (status, body) = rig
        .place(
            &rig.root,
            frame_body((2800.0, 0.0, 600.0, 400.0), json!({})),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(body["error"].as_str().unwrap().contains("inside the board"));
}

#[tokio::test]
async fn a_frame_id_must_name_a_live_frame_of_this_channel() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let plain = rig.note(&rig.root, 700.0, 0.0).await;

    for (frame_id, expected) in [
        (json!(plain), StatusCode::BAD_REQUEST),
        (json!(id()), StatusCode::NOT_FOUND),
        (json!("not a uuid"), StatusCode::BAD_REQUEST),
        (json!(7), StatusCode::BAD_REQUEST),
    ] {
        let mut body = note_at(&id(), 10.0, 10.0);
        body["props"]["frame_id"] = frame_id.clone();
        let (status, answer) = rig.place(&rig.root, body).await;
        assert_eq!(status, expected, "{frame_id}: {answer}");
    }
    let erased = rig.frame((0.0, 500.0, 300.0, 200.0)).await;
    rig.op(&rig.root, remove(&id(), &[&erased])).await;
    let mut body = note_at(&id(), 10.0, 510.0);
    body["props"]["frame_id"] = json!(erased);
    let (status, _) = rig.place(&rig.root, body).await;
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "an erased frame holds nothing new"
    );
    assert_eq!(rig.members_of(&frame).await, 0);
}

#[tokio::test]
async fn a_drop_is_an_edit_that_sets_the_frame_and_null_takes_it_out() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let n = rig.note(&rig.root, 20.0, 20.0).await;

    let (status, body) = rig.set_frame(&n, json!(frame)).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    assert_eq!(rig.props(&n).await["frame_id"], json!(frame));
    assert_eq!(rig.members_of(&frame).await, 1);

    let (status, body) = rig.set_frame(&n, Value::Null).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    assert!(rig.props(&n).await.get("frame_id").is_none());
    assert_eq!(rig.members_of(&frame).await, 0);
}

#[tokio::test]
async fn ink_and_stamps_can_sit_in_a_frame_but_nothing_else_about_them_edits() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let ink = rig
        .quick(
            "stroke",
            (10.0, 10.0, 5.0, 5.0),
            json!({ "points": [0, 0, 5, 5] }),
        )
        .await;
    let (status, body) = rig.set_frame(&ink, json!(frame)).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    let (status, _) = rig
        .op(&rig.root, edit_op(&id(), &ink, json!({ "width": 9 })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "only the frame edits");
}

#[tokio::test]
async fn a_text_box_keeps_its_frame_through_an_edit_that_does_not_name_one() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let text = rig
        .quick(
            "text",
            (10.0, 10.0, 100.0, 30.0),
            json!({ "text": "a", "frame_id": frame }),
        )
        .await;
    let (status, body) = rig
        .op(&rig.root, edit_op(&id(), &text, json!({ "text": "b" })))
        .await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    assert_eq!(rig.props(&text).await["frame_id"], json!(frame));
}

#[tokio::test]
async fn a_connection_cannot_sit_in_a_frame() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let a = rig.note(&rig.root, 20.0, 20.0).await;
    let b = rig.note(&rig.root, 200.0, 20.0).await;
    let mut body = edge(&id(), end(&a), end(&b));
    body["props"]["frame_id"] = json!(frame);
    let (status, _) = rig.place(&rig.root, body).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn a_frame_cannot_be_put_inside_itself_or_inside_what_it_holds() {
    let rig = rig().await;
    let outer = rig.frame((0.0, 0.0, 800.0, 600.0)).await;
    let (status, body) = rig.frame_in(&outer, (10.0, 10.0, 400.0, 300.0)).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    let inner = body["id"].as_str().unwrap().to_owned();

    let (status, body) = rig.set_frame(&outer, json!(outer)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "itself: {body}");
    let (status, body) = rig.set_frame(&outer, json!(inner)).await;
    assert_eq!(
        status,
        StatusCode::BAD_REQUEST,
        "its own descendant: {body}"
    );
    assert!(rig.props(&outer).await.get("frame_id").is_none());
    assert_eq!(rig.members_of(&inner).await, 0);
}

#[tokio::test]
async fn frames_nest_eight_deep_and_no_deeper() {
    let rig = rig().await;
    let mut parent = rig.frame((0.0, 0.0, 800.0, 600.0)).await;
    for depth in 2..=8 {
        let (status, body) = rig.frame_in(&parent, (0.0, 0.0, 700.0, 500.0)).await;
        assert_eq!(status, StatusCode::CREATED, "level {depth}: {body}");
        parent = body["id"].as_str().unwrap().to_owned();
    }
    let (status, body) = rig.frame_in(&parent, (0.0, 0.0, 600.0, 400.0)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(body["error"].as_str().unwrap().contains("8 deep"), "{body}");
    let inside = rig.note_in(&parent, 10.0, 10.0).await;
    assert_eq!(rig.props(&inside).await["frame_id"], json!(parent));
}

#[tokio::test]
async fn moving_a_frame_into_another_counts_the_frames_it_holds() {
    let rig = rig().await;
    let mut deep = rig.frame((0.0, 0.0, 800.0, 600.0)).await;
    for _ in 2..=7 {
        let (_, body) = rig.frame_in(&deep, (0.0, 0.0, 700.0, 500.0)).await;
        deep = body["id"].as_str().unwrap().to_owned();
    }
    let holder = rig.frame((900.0, 0.0, 500.0, 400.0)).await;
    let (_, body) = rig.frame_in(&holder, (910.0, 10.0, 300.0, 200.0)).await;
    let nested = body["id"].as_str().unwrap().to_owned();
    let (status, _) = rig.set_frame(&holder, json!(deep)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "7 + holder + nested is 9");
    let (status, _) = rig.set_frame(&nested, json!(deep)).await;
    assert_eq!(status, StatusCode::CREATED, "7 + nested is 8");
}

#[tokio::test]
async fn a_frame_holds_one_batch_worth_of_objects_nested_ones_included() {
    let rig = rig().await;
    let frame = rig.frame((-900.0, -500.0, 3700.0, 2000.0)).await;
    for slot in 0..199u32 {
        let (col, row) = (slot % 24, slot / 24);
        let at = (
            -890.0 + f64::from(col) * 120.0,
            -490.0 + f64::from(row) * 80.0,
        );
        rig.quick(
            "note",
            (at.0, at.1, 100.0, 50.0),
            json!({ "text": "n", "frame_id": frame }),
        )
        .await;
    }
    assert_eq!(rig.members_of(&frame).await, 199);
    let extra = rig.note(&rig.root, 0.0, 1400.0).await;
    let (status, body) = rig.set_frame(&extra, json!(frame)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(body["error"].as_str().unwrap().contains("199"), "{body}");
}

#[tokio::test]
async fn one_batch_moves_a_frame_and_exactly_its_members() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let a = rig.note_in(&frame, 20.0, 40.0).await;
    let (status, body) = rig.frame_in(&frame, (200.0, 100.0, 300.0, 200.0)).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    let inner = body["id"].as_str().unwrap().to_owned();
    let deep = rig.note_in(&inner, 210.0, 140.0).await;
    let outside = rig.note(&rig.root, 800.0, 0.0).await;

    let ops = vec![
        move_op(&id(), &frame, (100.0, 50.0, 600.0, 400.0)),
        move_op(&id(), &a, (120.0, 90.0, 100.0, 50.0)),
        move_op(&id(), &inner, (300.0, 150.0, 300.0, 200.0)),
        move_op(&id(), &deep, (310.0, 190.0, 100.0, 50.0)),
    ];
    let (status, body) = batch(&rig, ops).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");

    assert_eq!(rig.bounds(&frame).await, (100.0, 50.0, 600.0, 400.0));
    assert_eq!(rig.bounds(&a).await, (120.0, 90.0, 100.0, 50.0));
    assert_eq!(rig.bounds(&deep).await, (310.0, 190.0, 100.0, 50.0));
    assert_eq!(rig.bounds(&outside).await, (800.0, 0.0, 100.0, 50.0));
}

#[tokio::test]
async fn a_frame_move_that_pushes_one_member_off_the_board_changes_nothing() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let a = rig.note_in(&frame, 20.0, 40.0).await;
    let b = rig.note_in(&frame, 300.0, 40.0).await;
    let ops = vec![
        move_op(&id(), &frame, (300.0, 0.0, 600.0, 400.0)),
        move_op(&id(), &a, (320.0, 40.0, 100.0, 50.0)),
        move_op(&id(), &b, (9000.0, 40.0, 100.0, 50.0)),
    ];
    let (status, body) = batch(&rig, ops).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(rig.bounds(&frame).await, (0.0, 0.0, 600.0, 400.0));
    assert_eq!(rig.bounds(&a).await, (20.0, 40.0, 100.0, 50.0));
}

#[tokio::test]
async fn erasing_a_frame_with_its_contents_in_one_op_comes_back_whole_with_its_membership() {
    let rig = rig().await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let a = rig.note_in(&frame, 20.0, 40.0).await;
    let (_, body) = rig.frame_in(&frame, (200.0, 100.0, 300.0, 200.0)).await;
    let inner = body["id"].as_str().unwrap().to_owned();
    let b = rig.note_in(&inner, 210.0, 140.0).await;

    let removal = id();
    let (status, body) = rig
        .op(&rig.root, remove(&removal, &[&frame, &a, &inner, &b]))
        .await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    for object in [&frame, &a, &inner, &b] {
        assert!(!rig.is_live(object).await);
    }
    let (status, body) = rig.op(&rig.root, restore(&id(), &removal)).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    for object in [&frame, &a, &inner, &b] {
        assert!(rig.is_live(object).await);
    }
    assert_eq!(rig.members_of(&frame).await, 2);
    assert_eq!(rig.props(&b).await["frame_id"], json!(inner));
}

#[tokio::test]
async fn removing_only_the_frame_releases_its_members_where_they_lie() {
    let rig = rig().await;
    let outer = rig.frame((0.0, 0.0, 800.0, 600.0)).await;
    let (_, body) = rig.frame_in(&outer, (100.0, 100.0, 400.0, 300.0)).await;
    let inner = body["id"].as_str().unwrap().to_owned();
    let child = rig.note_in(&inner, 110.0, 140.0).await;
    let before = rig.bounds(&child).await;

    let ops = vec![
        edit_op(&id(), &child, json!({ "frame_id": outer })),
        edit_op(&id(), &inner, json!({ "frame_id": null })),
        remove(&id(), &[&inner]),
    ];
    let (status, body) = batch(&rig, ops).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    assert!(rig.is_live(&child).await && !rig.is_live(&inner).await);
    assert_eq!(rig.props(&child).await["frame_id"], json!(outer));
    assert_eq!(rig.bounds(&child).await, before);
    assert_eq!(rig.members_of(&outer).await, 1);
}

#[tokio::test]
async fn someone_elses_object_needs_the_edit_right_to_enter_a_frame() {
    let rig = rig().await;
    let (token, _) = member(&rig.store, "guest").await;
    let frame = rig.frame((0.0, 0.0, 600.0, 400.0)).await;
    let mine = rig.note(&rig.root, 20.0, 20.0).await;
    let (status, _) = rig
        .op(&token, edit_op(&id(), &mine, json!({ "frame_id": frame })))
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, body) = rig
        .place(&token, {
            let mut body = note_at(&id(), 30.0, 30.0);
            body["props"]["frame_id"] = json!(frame);
            body
        })
        .await;
    assert_eq!(
        status,
        StatusCode::CREATED,
        "anyone may place into a frame: {body}"
    );
}

#[tokio::test]
async fn an_exported_board_keeps_every_object_in_the_copy_of_its_frame() {
    use crate::canvas_export::{Rig as ExportRig, props_of};
    use slimm_server::ids::ChannelId;

    let rig = ExportRig::new().await;
    let frame = rig
        .place_in(
            rig.source,
            "frame",
            (0.0, 0.0, 600.0, 400.0),
            json!({ "title": "T" }),
        )
        .await;
    let inner = rig
        .place_in(
            rig.source,
            "frame",
            (50.0, 50.0, 300.0, 200.0),
            json!({ "frame_id": frame.to_string() }),
        )
        .await;
    rig.place_in(
        rig.source,
        "note",
        (60.0, 60.0, 100.0, 50.0),
        json!({ "text": "n", "frame_id": inner.to_string() }),
    )
    .await;
    let id = ChannelId::generate();

    let (status, body) = rig.export(ExportRig::body(id, "copy")).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let after = rig.rows(id).await;
    let props: Vec<Value> = after.iter().map(props_of).collect();
    assert_eq!(props[1]["frame_id"], json!(after[0].id.to_string()));
    assert_eq!(props[2]["frame_id"], json!(after[1].id.to_string()));
    let members: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM canvas_frame_members m JOIN canvas_objects o ON o.id = m.object_id \
         WHERE o.channel_id = ?",
    )
    .bind(id)
    .fetch_one(&rig.pool)
    .await
    .unwrap();
    assert_eq!(members, 2, "the copy walks its own frames");
}
