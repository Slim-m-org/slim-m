// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A video carries the size it is shown at, wherever its attachment is sent, and an upload never
//! fails over a header that makes no sense.

use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub, MessageEvent};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;
use uuid::Uuid;

use crate::attachments::fixtures::*;
use crate::attachments::text_search::{World, world};
use crate::support::video_files::{Clip, mp4, phone_video, webm};

const UPRIGHT: (Option<i64>, Option<i64>) = (Some(1080), Some(1920));

fn size(attachment: &Value) -> (Option<i64>, Option<i64>) {
    (attachment["width"].as_i64(), attachment["height"].as_i64())
}

async fn ask(world: &World, method: &str, path: &str, body: Value) -> Value {
    let request = match body.is_null() {
        true => request_plain(method, path, &world.token),
        false => request_json(method, path, &world.token, body),
    };
    let response = world.app.clone().oneshot(request).await.unwrap();
    assert!(response.status().is_success(), "{method} {path}");
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX).await;
    serde_json::from_slice(&bytes.unwrap()).unwrap_or(Value::Null)
}

/// Every attachment anywhere in `value`.
fn attachments(value: &Value) -> Vec<Value> {
    match value {
        Value::Array(all) => all.iter().flat_map(attachments).collect(),
        Value::Object(fields) => {
            let own = fields.get("attachments").and_then(Value::as_array);
            let inside = fields.values().flat_map(attachments);
            own.into_iter().flatten().cloned().chain(inside).collect()
        }
        _ => Vec::new(),
    }
}

#[tokio::test]
async fn a_phone_video_has_its_upright_size_everywhere_it_is_sent() {
    let world = world().await;
    let (mods, may_pin) = ("mods", Permissions::MANAGE_MESSAGES);
    let mods = world.store.create_role(mods, may_pin, false).await.unwrap();
    let alice = "SELECT id FROM users WHERE username = 'alice'";
    let alice = sqlx::query_scalar(alice).fetch_one(&world.pool).await;
    let role = world.store.assign_role(UserId(alice.unwrap()), mods);
    role.await.unwrap();
    let uploaded = upload(&world.app, &world.token, "clip.mp4", phone_video()).await;
    assert_eq!(size(&uploaded), UPRIGHT, "{uploaded}");

    let messages = format!("/channels/{}/messages", world.channel);
    let id = Uuid::now_v7().to_string();
    let body = json!({ "id": id, "content": "holiday", "attachment_ids": [uploaded["id"]] });
    let sent = ask(&world, "POST", &messages, body).await;
    let body = json!({ "id": Uuid::now_v7(), "content": "", "attachment_ids": [uploaded["id"]], "forwarded_from_id": id });
    let forward = ask(&world, "POST", &messages, body).await;
    ask(&world, "PUT", &format!("{messages}/{id}/pin"), Value::Null).await;
    let edit = json!({ "content": "a holiday" });
    ask(&world, "PATCH", &format!("{messages}/{id}"), edit).await;
    let edited = ask(&world, "GET", &format!("{messages}/{id}"), Value::Null).await;
    let history = ask(&world, "GET", &messages, Value::Null).await;
    let pins = format!("/channels/{}/pins", world.channel);
    let pins = ask(&world, "GET", &pins, Value::Null).await;
    let found = world.search("holiday").await;

    let places = [
        ("send", sent, 1),
        ("forward", forward, 1),
        ("read after an edit", edited, 1),
        ("history", history, 2),
        ("pins", pins, 1),
        (
            "search, which finds the forward too",
            Value::Array(found),
            2,
        ),
    ];
    for (place, answer, count) in places {
        let sizes: Vec<_> = attachments(&answer).iter().map(size).collect();
        assert_eq!(sizes, vec![UPRIGHT; count], "{place}: {answer}");
    }
}

#[tokio::test]
async fn the_live_message_tells_the_size() {
    let (mut world, hub) = (world().await, Hub::new());
    world.app = crate::support::app::builder(world.store.clone())
        .media(world.media.clone())
        .hub(hub.clone())
        .router();
    let mut live = hub.subscribe();
    world.send("look", "clip.mp4", phone_video()).await;
    let size = loop {
        if let Event::Message(MessageEvent::Created { attachments, .. }) =
            live.recv().await.unwrap()
        {
            break attachments[0].video.unwrap();
        }
    };
    assert_eq!((size.width, size.height), (1080, 1920));
}

#[tokio::test]
async fn a_video_sent_in_parts_has_its_size() {
    let world = world().await;
    let bytes = webm(&[(0xB0, 720), (0xBA, 576), (0x54B0, 1024), (0x54BA, 576)]);
    let body = json!({ "filename": "clip.webm", "size": bytes.len() });
    let session = ask(&world, "POST", "/attachments/uploads", body).await;
    let place = format!("/attachments/uploads/{}", session["id"].as_str().unwrap());
    let part = format!("{place}?offset=0");
    let request = request_bytes("PUT", &part, &world.token, bytes);
    assert_eq!(
        world.app.clone().oneshot(request).await.unwrap().status(),
        200
    );
    let done = format!("{place}/complete");
    let first = ask(&world, "POST", &done, Value::Null).await;
    let again = ask(&world, "POST", &done, Value::Null).await;
    assert_eq!(size(&first), (Some(1024), Some(576)), "{first}");
    assert_eq!(size(&again), size(&first), "the repeated answer");
}

#[tokio::test]
async fn what_has_no_size_is_stored_without_a_word_of_one() {
    let world = world().await;
    let mut cut = mp4(&Clip::default());
    cut.truncate(300);
    let files = [
        ("cut.mp4", cut),
        (
            "junk.mp4",
            b"\0\0\0\x18ftypisom\xff\xff\xff\xff\xff\xff".to_vec(),
        ),
        ("photo.png", png(20)),
    ];
    for (name, bytes) in files {
        let uploaded = upload(&world.app, &world.token, name, bytes).await;
        for side in ["width", "height"] {
            assert!(uploaded.get(side).is_none(), "{name}: {uploaded}");
        }
    }
    let marked = "SELECT COUNT(*) FROM attachment_video_sizes WHERE width IS NULL";
    let marked: i64 = sqlx::query_scalar(marked)
        .fetch_one(&world.pool)
        .await
        .unwrap();
    assert_eq!(marked, 2, "the two videos are not read again");
}
