// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message as the `payload_json` of an url-encoded form, as a library sends one that could
//! have had files and has none.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::body::{Body, Bytes};
use axum::http::Request;
use serde_json::{Value, json};
use url::form_urlencoded::byte_serialize;

use super::description::judge;
use super::interactions::stage;
use super::webhooks::{MANAGES, address, make, native_webhook};
use super::world::{Reply, World};

fn field(name: &str, value: &str) -> String {
    let value: String = byte_serialize(value.as_bytes()).collect();
    format!("{name}={value}")
}

async fn send(world: &World, (method, path): (&str, &str), body: Body) -> Reply {
    let request = Request::builder()
        .method(method)
        .uri(format!("/api/v10{path}"))
        .header("authorization", format!("Bot {}", world.bot))
        .header("content-type", "application/x-www-form-urlencoded")
        .body(body);
    let reply = world.raw(request.unwrap()).await;
    judge(method, path, reply.status, &reply.body);
    reply
}

async fn payload(world: &World, asked: (&str, &str), body: &Value) -> Reply {
    let body = field("payload_json", &body.to_string());
    send(world, asked, body.into()).await
}

/// Everything the encoding gives a meaning of its own.
const TEXT: &str = "a+b & c=d 100% \u{e9}\n%2B";

#[tokio::test]
async fn a_message_may_be_an_urlencoded_form() {
    let world = World::with("form-message", MANAGES).await;
    let path = format!("/channels/{}/messages", world.general);
    let sent = payload(&world, ("POST", &path), &json!({"content": TEXT})).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["content"], TEXT);
    let one = format!("{path}/{}", sent.body["id"].as_str().unwrap());
    let edited = payload(&world, ("PATCH", &one), &json!({"content": "b"})).await;
    assert_eq!(edited.body["content"], "b", "{}", edited.body);

    let path = format!("{}?wait=true", address(&make(&world, "h").await));
    let posted = payload(&world, ("POST", &path), &json!({"content": TEXT})).await;
    assert_eq!(posted.body["content"], TEXT, "{}", posted.body);
}

#[tokio::test]
async fn an_answer_and_a_further_one_may_be_urlencoded_forms() {
    let mut stage = stage("form-answer", json!({"name": "a", "description": "x"})).await;
    let asked = stage.run(json!([]), None).await;
    let (id, token) = (asked["id"].as_str().unwrap(), asked["token"].as_str());
    let path = format!(
        "/interactions/{id}/{}/callback?with_response=1",
        token.unwrap()
    );
    let answer = json!({"type": 4, "data": {"content": TEXT}});
    let reply = payload(&stage.world, ("POST", &path), &answer).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    assert_eq!(reply.body["resource"]["message"]["content"], TEXT);
    let more = stage.webhook(&asked);
    let reply = payload(&stage.world, ("POST", &more), &json!({"content": "more"})).await;
    assert_eq!(reply.body["content"], "more", "{}", reply.body);
}

#[tokio::test]
async fn an_urlencoded_form_meets_the_rules_of_the_other_one() {
    let world = World::start("form-rules").await;
    let path = format!("/channels/{}/messages", world.general);
    let asked = ("POST", path.as_str());
    let one = field("payload_json", r#"{"content":"a"}"#);

    let twice = send(&world, asked, format!("{one}&{one}").into()).await;
    assert_eq!(twice.status, 400);
    assert!(twice.body["errors"]["payload_json"].is_object());
    let broken = send(&world, asked, field("payload_json", "{").into()).await;
    assert_eq!(
        (broken.status.as_u16(), &broken.body["code"]),
        (400, &json!(50109))
    );
    let without = send(&world, asked, field("content", "a").into()).await;
    assert_eq!(
        (without.status.as_u16(), &without.body["code"]),
        (400, &json!(50006))
    );
    let beside = format!("{}&{one}", field("other", "x"));
    assert_eq!(send(&world, asked, beside.into()).await.status, 200);

    // More than a form's JSON may have, in fewer bytes than the whole form may have.
    let long = json!({"content": "a".repeat((1 << 20) + 1)});
    let long = payload(&world, asked, &long).await;
    assert_eq!(
        (long.status.as_u16(), &long.body["code"]),
        (413, &json!(40005))
    );

    let read = Arc::new(AtomicUsize::new(0));
    let counted = read.clone();
    let pieces = (0..300).map(move |_| {
        counted.fetch_add(1, Ordering::Relaxed);
        Ok::<_, std::io::Error>(Bytes::from(vec![b'a'; 1 << 20]))
    });
    let endless = Body::from_stream(futures_util::stream::iter(pieces));
    assert_eq!(send(&world, asked, endless).await.status, 413);
    let read = read.load(Ordering::Relaxed);
    assert!(read < 8, "{read} MiB were read first");
}

#[tokio::test]
async fn a_body_that_is_no_object_is_refused_at_any_webhook() {
    let world = World::with("form-odd", MANAGES).await;
    let (id, token) = native_webhook(&world).await;
    let person = format!("/webhooks/{id}/{token}");
    let bots = address(&make(&world, "h").await);
    for path in [person, bots] {
        for odd in ["[]", "\"x\"", "5", "true", "null"] {
            for (kind, body) in [
                ("application/json", odd.to_owned()),
                (
                    "application/x-www-form-urlencoded",
                    field("payload_json", odd),
                ),
            ] {
                let request = Request::post(format!("/api/v10{path}"))
                    .header("content-type", kind)
                    .body(Body::from(body));
                let reply = world.raw(request.unwrap()).await;
                assert_eq!(reply.status, 400, "{path} {kind} {odd}: {}", reply.body);
            }
        }
    }
}
