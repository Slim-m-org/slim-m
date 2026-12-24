// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a member's send costs, and how many texts go past the filters unread,
//! while another member posts polls and a bot posts long embeds. A measurement,
//! not a gate: run it with `--release`, `--ignored --nocapture` (decision 0100).

use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::permissions::Permissions;
use sqlx::Connection;
use tower::ServiceExt;

use crate::support;
use support::module_hooks_world::{HookModule, interceptor, when_sent_turning};
use support::module_world::{World, world};

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
const LENGTH: Duration = Duration::from_secs(20);
/// Turns of a bare loop: about 1 ms of work in a release build, and 9.8 million fuel. The variables
/// `CHEAP_TURNS` and `EXPENSIVE_TURNS` set others.
const CHEAP: u32 = 210_000;
const EXPENSIVE: u32 = 1_092_000;

fn turns(variable: &str, usual: u32) -> u32 {
    let set = std::env::var(variable).ok();
    set.and_then(|n| n.parse().ok()).unwrap_or(usual)
}

async fn post(w: &World, token: &str, uri: &str, body: Value) -> (u16, Duration) {
    let request = Request::builder()
        .method("POST")
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let started = Instant::now();
    let response = w.router.clone().oneshot(request).await.unwrap();
    (response.status().as_u16(), started.elapsed())
}

/// Posts what `body` makes to `uri` every `gap`, not waiting for the last one; the times of those stored,
/// and how many were told to slow down.
async fn every(
    w: Arc<World>,
    (token, uri): (String, String),
    gap: Duration,
    body: fn(usize) -> Value,
) -> (Vec<Duration>, usize) {
    let mut ticks = tokio::time::interval(gap);
    let started = Instant::now();
    let mut sent = Vec::new();
    while started.elapsed() < LENGTH {
        ticks.tick().await;
        let (w, token, uri, body) = (w.clone(), token.clone(), uri.clone(), body(sent.len()));
        sent.push(tokio::spawn(
            async move { post(&w, &token, &uri, body).await },
        ));
    }
    let (mut times, mut slowed) = (Vec::new(), 0);
    for send in sent {
        let (status, took) = send.await.unwrap();
        if status == 200 {
            times.push(took);
        }
        slowed += usize::from(status == 429);
    }
    (times, slowed)
}

fn id() -> String {
    MessageId::generate().to_string()
}

fn chat(n: usize) -> Value {
    json!({ "id": id(), "content": format!("{BANNED} chat {n}") })
}

fn poll(n: usize) -> Value {
    let options: Vec<_> = (0..4).map(|o| format!("{BANNED} option {n} {o}")).collect();
    json!({
        "id": id(),
        "content": format!("{BANNED} poll {n}"),
        "question": format!("{BANNED} question {n}"),
        "options": options,
    })
}

fn embed(n: usize) -> Value {
    let fields: Vec<_> = (0..20)
        .map(|f| {
            json!({ "name": format!("{BANNED} name {n} {f}"), "value": format!("{BANNED} value {n} {f}") })
        })
        .collect();
    json!({ "id": id(), "content": format!("{BANNED} bot {n}"), "embeds": [{ "fields": fields }] })
}

/// Three filters: one that computes for its whole budget and answers, and two ordinary ones, the last of them masking.
async fn install_filters(w: &World) {
    let expensive = turns("EXPENSIVE_TURNS", EXPENSIVE);
    let cheap = turns("CHEAP_TURNS", CHEAP);
    let allow = json!({ "action": "allow" });
    for (id, turns) in [("expensive", expensive), ("cheap", cheap)] {
        w.install_hook_module(HookModule {
            id,
            wasm: when_sent_turning(turns, BANNED, &allow, &allow),
            hooks: vec![interceptor(SEND, "reject", &["content"])],
        })
        .await;
    }
    w.install_hook_module(HookModule {
        id: "masker",
        wasm: when_sent_turning(cheap, BANNED, &json!({ "content": "masked" }), &json!({})),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
}

/// How many stored texts still hold the word, and how many were masked.
async fn texts_in(w: &World, channel: ChannelId) -> (usize, usize) {
    let request = |before: Option<String>| {
        let before = before.map_or(String::new(), |b| format!("&before={b}"));
        Request::builder()
            .uri(format!("/channels/{channel}/messages?limit=100{before}"))
            .header("authorization", format!("Bearer {}", w.token))
            .body(Body::empty())
            .unwrap()
    };
    let (mut unread, mut masked, mut before) = (0, 0, None);
    loop {
        let page = w.send(request(before.take())).await;
        let page = page.as_array().unwrap().clone();
        let Some(last) = page.iter().filter_map(|m| m["seq"].as_i64()).min() else {
            return (unread, masked);
        };
        for message in &page {
            let text = message.to_string();
            unread += text.matches(BANNED).count();
            masked += text.matches("\"masked\"").count();
        }
        before = Some(last.to_string());
    }
}

async fn scenario(label: &str, lock_for: Option<Duration>) {
    let w = Arc::new(world("slimm-crowd").await);
    let mut channels = Vec::new();
    for name in ["chat", "polls", "bots"] {
        channels.push(w.store.create_channel(name, "text").await.unwrap().id);
    }
    let hog = w.store.create_user("hog", "Hog").await.unwrap().id;
    let hog = w.store.open_session(hog, "x").await.unwrap().access_token;
    let bot = w
        .store
        .create_bot("helper", "Helper", Permissions::NONE, w.user.id)
        .await
        .unwrap()
        .token;
    install_filters(&w).await;
    post(
        &w,
        &w.token,
        &format!("/channels/{}/messages", channels[0]),
        chat(0),
    )
    .await;

    let uri = |n: usize, tail: &str| format!("/channels/{}/messages{tail}", channels[n]);
    let chats = every(
        w.clone(),
        (w.token.clone(), uri(0, "")),
        Duration::from_millis(250),
        chat,
    );
    let polls = every(
        w.clone(),
        (hog, uri(1, "/polls")),
        Duration::from_millis(200),
        poll,
    );
    let embeds = every(w.clone(), (bot, uri(2, "")), Duration::from_secs(1), embed);
    let lock = async {
        let Some(length) = lock_for else { return };
        tokio::time::sleep(Duration::from_secs(6)).await;
        let url = format!("sqlite://{}", w.db_path);
        let mut holder = sqlx::SqliteConnection::connect(&url).await.unwrap();
        sqlx::query("PRAGMA busy_timeout = 5000")
            .execute(&mut holder)
            .await
            .unwrap();
        sqlx::query("BEGIN IMMEDIATE")
            .execute(&mut holder)
            .await
            .unwrap();
        tokio::time::sleep(length).await;
        sqlx::query("ROLLBACK").execute(&mut holder).await.unwrap();
    };
    let ((mut chats, slowed), polls, embeds, ()) = tokio::join!(chats, polls, embeds, lock);
    chats.sort();
    let at = |percent: usize| chats[(chats.len() - 1) * percent / 100];
    println!(
        "{label}: chat {} sent, p50 {:.1?}, p95 {:.1?}, max {:.1?}; {} polls, {} embeds; told to slow down: {slowed}, {}, {}",
        chats.len(),
        at(50),
        at(95),
        at(100),
        polls.0.len(),
        embeds.0.len(),
        polls.1,
        embeds.1
    );
    for (name, channel) in ["chat", "polls", "bots"].iter().zip(&channels) {
        let (unread, masked) = texts_in(&w, *channel).await;
        println!(
            "{label}: {name}: {unread} of {} texts past the last filter",
            unread + masked
        );
    }
    tokio::time::sleep(Duration::from_secs(1)).await;
    let stats = w.store.module_run_stats().await.unwrap();
    for id in ["expensive", "cheap", "masker"] {
        let hook = &stats[id][0];
        println!(
            "{label}: {id}: {} answers, {} not answered, up to {} fuel and {} ms",
            hook.run_count - hook.failure_count,
            hook.failure_count,
            hook.max_fuel_used,
            hook.max_duration_ms
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement; run with --release --ignored --nocapture"]
async fn a_members_sends_beside_a_poll_every_200_ms_and_long_embeds() {
    scenario("busy", None).await;
    scenario("busy, writes held 4 s", Some(Duration::from_secs(4))).await;
}
