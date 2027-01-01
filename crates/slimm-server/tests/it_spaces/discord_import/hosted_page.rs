// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the app hears of the host's page for a move: where the owner goes on, and why nothing moves.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::discord::import::Imports;

use super::api::{ask, owner};
use super::hosted::{MOVE, host, hosted, wish};
use super::world::{Side, config};

#[derive(Default)]
struct Says {
    status: StatusCode,
    said: Value,
    asked: u32,
    slow: Duration,
}

type Page = Arc<Mutex<Says>>;

async fn answer(State(page): State<Page>, headers: HeaderMap) -> (StatusCode, Json<Value>) {
    assert_eq!(headers["authorization"], format!("Bot {TOKEN}"));
    let (slow, answer) = {
        let mut page = page.lock().unwrap();
        page.asked += 1;
        (page.slow, (page.status, Json(page.said.clone())))
    };
    tokio::time::sleep(slow).await;
    answer
}

/// From here on `side` is behind a gate that says what the test wants.
async fn behind(side: &mut Side, said: Value) -> Page {
    hosted_behind(side, said, false).await
}

async fn hosted_behind(side: &mut Side, said: Value, has_line: bool) -> Page {
    let page = Page::default();
    page.lock().unwrap().said =
        json!({ "bot": { "name": "Mover", "picture": null }, "move": said });
    let line = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/api/v10", line.local_addr().unwrap());
    let routes = Router::new().route("/api/v10/hosted/move", get(answer));
    let routes = routes.with_state(page.clone());
    tokio::spawn(async move { axum::serve(line, routes).await });
    let hosted = if has_line {
        Imports::hosted_with_line
    } else {
        Imports::hosted
    };
    side.state.discord_imports = hosted(config(&side.base), (url, TOKEN.to_owned()));
    page
}

fn chosen() -> Value {
    json!({
        "state": "chosen", "server": "Chess", "page": "https://host.example/space/1/discord",
        "percent": null, "trouble": null, "bot_left_at": null,
    })
}

async fn overview(side: &Side) -> Value {
    let token = owner(side).await;
    let (status, said) = ask(side, &token, ("GET", "/discord-import"), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    said["host_move"].clone()
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_hears_where_the_move_goes_on() {
    let mut side = Side::new("import-host-page", Spec::default()).await;
    assert_eq!(overview(&side).await, Value::Null, "nobody hosts it");
    let page = behind(&mut side, chosen()).await;
    let mut wanted = chosen();
    wanted["bot_name"] = json!("Mover");
    assert_eq!(overview(&side).await, wanted);
    // Many open pages ask the host no more than one does.
    assert_eq!(overview(&side).await, wanted);
    assert_eq!(page.lock().unwrap().asked, 1);
    behind(&mut side, Value::Null).await;
    assert_eq!(overview(&side).await, Value::Null, "nothing to show");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_that_speaks_to_its_host_sends_nobody_to_a_page() {
    let mut side = Side::new("import-host-line", Spec::default()).await;
    hosted_behind(&mut side, chosen(), true).await;
    let said = overview(&side).await;
    assert_eq!(
        (&said["state"], &said["page"]),
        (&json!("chosen"), &Value::Null)
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_host_that_refuses_or_hangs_costs_the_page_nothing() {
    let mut side = Side::new("import-host-away", Spec::default()).await;
    let page = behind(&mut side, chosen()).await;
    page.lock().unwrap().status = StatusCode::UNAUTHORIZED;
    assert_eq!(overview(&side).await, Value::Null, "not known");
    let page = behind(&mut side, chosen()).await;
    page.lock().unwrap().slow = Duration::from_secs(30);
    let begun = std::time::Instant::now();
    assert_eq!(overview(&side).await, Value::Null);
    assert!(begun.elapsed() < Duration::from_secs(10));
}

/// The app can be closed right after that, and nobody would ask for a day.
#[tokio::test(flavor = "multi_thread")]
async fn the_host_is_asked_when_a_copy_was_stopped_here() {
    let mut side = hosted("import-host-stopped", 3000).await;
    side.fake.faults().change(|plan| plan.latency_ms = 5);
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.until(|status| status.progress.messages > 200).await;
    host(&side, "POST", "/hosted/move/pause", Value::Null).await;
    let page = behind(&mut side, chosen()).await;
    let token = owner(&side).await;
    let (status, said) = ask(&side, &token, ("DELETE", "/discord-import"), Value::Null).await;
    assert!(status.is_success(), "{said}");
    for _ in 0..100 {
        if page.lock().unwrap().asked > 0 {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the host never heard of it");
}
