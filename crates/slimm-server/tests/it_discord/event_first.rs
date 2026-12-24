// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot that makes or deletes something has the event on its connection before it has the answer.

use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World};

/// An answer that took this long may have stopped waiting for its event.
const MOST: Duration = Duration::from_millis(100);
const ROUNDS: usize = 3;

#[tokio::test]
async fn the_event_is_there_before_the_answer() {
    let rights = Permissions::MANAGE_ROLES.union(Permissions::MANAGE_CHANNELS);
    let world = World::with("event-first", PLAIN | rights.bits()).await;
    for at in 0..40 {
        let name = format!("room {at}");
        let store = &world.app.store;
        store.create_channel(&name, "text").await.unwrap();
    }
    let mut live = Live::start(&world, EVERYTHING).await;
    let guild = format!("/guilds/{}", world.guild);
    let general = format!("/channels/{}", world.general);
    let mut late = Vec::new();
    for (path, body, what) in [
        (
            format!("{guild}/channels"),
            json!({"name": "new"}),
            "CHANNEL",
        ),
        (
            format!("{general}/threads"),
            json!({"name": "new", "type": 11}),
            "THREAD",
        ),
        (
            format!("{guild}/roles"),
            json!({"name": "new"}),
            "GUILD_ROLE",
        ),
        (
            format!("{general}/messages"),
            json!({"content": "hi"}),
            "MESSAGE",
        ),
    ] {
        for _ in 0..ROUNDS {
            let made = format!("{what}_CREATE");
            let one = first(&world, &mut live, ("POST", &path, &body), &made, &mut late).await;
            let id = one["id"].as_str().unwrap();
            let address = match what {
                "CHANNEL" | "THREAD" => format!("/channels/{id}"),
                _ => format!("{path}/{id}"),
            };
            let gone = format!("{what}_DELETE");
            let ask = ("DELETE", address.as_str(), &Value::Null);
            first(&world, &mut live, ask, &gone, &mut late).await;
        }
    }
    assert!(late.is_empty(), "came after the answer: {late:?}");
}

/// Makes one call and has the server answer a heartbeat after it: what is written before that
/// was there with the answer. Notes the event in `late` if it was not.
async fn first(
    world: &World,
    live: &mut Live,
    (method, path, body): (&str, &str, &Value),
    event: &str,
    late: &mut Vec<String>,
) -> Value {
    let request = Request::builder()
        .method(method)
        .uri(format!("/api/v10{path}"))
        .header("authorization", format!("Bot {}", world.bot))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let asked = Instant::now();
    let reply = world.raw(request).await;
    let took = asked.elapsed();
    assert!(reply.status.is_success(), "{path} {}", reply.body);
    let here = live.already_here().await;
    if !here.iter().any(|name| name == event) {
        if took < MOST {
            late.push(event.to_owned());
        }
        live.next(event).await;
    }
    reply.body
}
