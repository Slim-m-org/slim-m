// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The made-up server is itself consistent: ids rise, pages join up, limits refuse.

use serde_json::Value;
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::world::Form;
use slimm_fake_discord::{Fake, Limits, Spec, World, serve};

fn world() -> World {
    World::new(Spec::default())
}

async fn open(limits: Limits) -> (String, Fake) {
    serve(world(), limits, 60).await.unwrap()
}

fn off() -> Limits {
    Limits {
        off: true,
        ..Limits::default()
    }
}

/// A bare GET over a socket, so this crate needs no HTTP client.
async fn get(base: &str, path: &str) -> (u16, String, Value) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let host = base.trim_start_matches("http://");
    let mut stream = tokio::net::TcpStream::connect(host).await.unwrap();
    let ask = format!(
        "GET /api/v10{path} HTTP/1.0\r\nHost: {host}\r\nAuthorization: Bot {TOKEN}\r\n\r\n"
    );
    stream.write_all(ask.as_bytes()).await.unwrap();
    let mut answer = String::new();
    let _ = stream.read_to_string(&mut answer).await;
    let (head, body) = answer.split_once("\r\n\r\n").unwrap();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    let body = serde_json::from_str(body).unwrap_or_default();
    (status, head.to_ascii_lowercase(), body)
}

#[test]
fn ids_rise_and_are_found_again() {
    let world = world();
    for chan in &world.channels {
        let mut last = 0;
        for n in 0..chan.size {
            let id = world.id_at(chan, n);
            assert!(id > last, "{} slot {n}", chan.name);
            assert_eq!(world.slot_below(chan, id + 1), Some(n));
            last = id;
        }
    }
}

#[test]
fn every_form_of_thread_exists() {
    let world = World::new(Spec {
        messages: 40_000,
        ..Spec::default()
    });
    for form in [
        Form::FromMessage,
        Form::FromDeleted,
        Form::Bare,
        Form::Private,
        Form::Post,
    ] {
        assert!(world.threads().any(|t| t.form == form), "{form:?}");
    }
}

#[tokio::test]
async fn pages_join_up_to_the_whole_channel() {
    let (base, fake) = open(off()).await;
    let general = &fake.world().channels[6];
    let mut seen = Vec::new();
    let mut before = String::new();
    loop {
        let (status, _, page) = get(
            &base,
            &format!("/channels/{}/messages?limit=100{before}", general.id),
        )
        .await;
        assert_eq!(status, 200);
        let page = page.as_array().unwrap().clone();
        let Some(last) = page.last() else { break };
        before = format!("&before={}", last["id"].as_str().unwrap());
        seen.extend(
            page.iter()
                .map(|m| m["id"].as_str().unwrap().parse::<u64>().unwrap()),
        );
    }
    seen.reverse();
    assert_eq!(seen, fake.visible(general));
}

#[tokio::test]
async fn a_channel_answers_five_times_and_then_refuses_with_a_wait() {
    let (base, fake) = open(Limits::default()).await;
    let general = fake.world().channels[6].id;
    let path = format!("/channels/{general}/messages?limit=1");
    let (_, head, _) = get(&base, &path).await;
    assert!(head.contains("x-ratelimit-limit: 5"), "{head}");
    assert!(head.contains("x-ratelimit-remaining: 4"), "{head}");
    assert!(head.contains("x-ratelimit-reset-after: 1.0"), "{head}");
    for _ in 0..4 {
        assert_eq!(get(&base, &path).await.0, 200);
    }
    let (status, head, body) = get(&base, &path).await;
    assert_eq!(status, 429);
    assert!(head.contains("retry-after: 1"), "{head}");
    assert_eq!(body["global"], false);
    let other = fake.world().channels[7].id;
    assert_eq!(
        get(&base, &format!("/channels/{other}/messages")).await.0,
        200
    );
}

#[tokio::test]
async fn faults_arrive_on_request() {
    let (base, fake) = open(off()).await;
    let general = fake.world().channels[6].id;
    let path = format!("/channels/{general}/messages");
    fake.faults().change(|plan| plan.error_every = 1);
    assert_eq!(get(&base, &path).await.0, 500);
    fake.faults().change(|plan| {
        plan.error_every = 0;
        plan.forbidden.insert(general);
    });
    assert_eq!(get(&base, &path).await.0, 403);
}

#[tokio::test]
async fn a_message_can_go_while_somebody_reads() {
    let (_, fake) = open(off()).await;
    let general = &fake.world().channels[6];
    let last = *fake.visible(general).last().unwrap();
    fake.delete(general.id, last);
    let said = fake.say(general.id, 3, "hello");
    let now = fake.visible(general);
    assert!(!now.contains(&last));
    assert_eq!(now.last(), Some(&said));
}
