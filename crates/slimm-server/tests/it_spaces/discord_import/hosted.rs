// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy that the host begins with its own bot, through its gate and without a code at Discord.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::world::Form;
use slimm_server::discord::import::Imports;

use super::api::{ask, token_with};
use super::world::{SPACE, Side, about, config};
use slimm_server::permissions::Permissions;

pub const MOVE: &str = "/hosted/move";

/// A Space behind a gate. The made-up Discord plays the gate as well, so its token is the key.
pub async fn hosted(prefix: &str, messages: u64) -> Side {
    let spec = Spec {
        messages,
        ..Spec::default()
    };
    let mut side = Side::new(prefix, spec).await;
    let gate = (format!("{}/api/v10", side.base), TOKEN.to_owned());
    // Only what goes to the gate arrives.
    let mut reader = config(&side.base);
    reader.api = "http://127.0.0.1:9".into();
    side.state.discord_imports = Imports::hosted(reader, gate);
    side
}

pub fn wish(side: &Side, files: &str) -> Value {
    json!({
        "guild_id": side.fake.world().guild.to_string(), "guild_name": "Chess",
        "owner_id": side.fake.owner().to_string(), "agreed_at": 1_798_000_000_000_i64,
        "space": SPACE, "files": files,
    })
}

pub async fn host(side: &Side, method: &str, path: &str, body: Value) -> (StatusCode, Value) {
    ask(side, TOKEN, (method, path), body).await
}

async fn assert_open_channels_are_here(side: &Side) {
    let world = side.fake.world();
    for chan in world.channels.iter().filter(|c| !matches!(c.kind, 4 | 14)) {
        let wanted = match chan.form {
            Form::Private => Vec::new(),
            _ => side.expected(chan),
        };
        assert_eq!(side.held(chan.id).await, wanted, "{}", chan.name);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_host_reaches_it_and_only_where_there_is_one() {
    let side = Side::new("import-hosted-none", Spec::default()).await;
    let (status, _) = host(&side, "GET", MOVE, Value::Null).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let side = hosted("import-hosted-rights", 100).await;
    let admin = token_with(&side, Permissions::ALL).await;
    for token in [admin.as_str(), "", "made-up.token.for-test"] {
        for (method, path) in [
            ("GET", MOVE),
            ("POST", MOVE),
            ("DELETE", MOVE),
            ("POST", "/hosted/move/pause"),
            ("POST", "/hosted/move/invite"),
        ] {
            let (status, _) = ask(&side, token, (method, path), Value::Null).await;
            assert_eq!(status, StatusCode::UNAUTHORIZED, "{method} {path}");
        }
    }
    let (status, said) = host(&side, "GET", MOVE, Value::Null).await;
    assert_eq!((status, &said["import"]), (StatusCode::OK, &Value::Null));
    assert_eq!(said["can_optimize_files"], true);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_host_can_have_pictures_made_smaller_and_one_that_does_not_ask_gets_them_as_sent() {
    for asked in [None, Some(true)] {
        let side = hosted("import-hosted-smaller", 400).await;
        side.fake.faults().change(|plan| plan.photos = 4);
        let mut wish = wish(&side, "all");
        if let Some(asked) = asked {
            wish["optimize_files"] = json!(asked);
        }
        let (status, said) = host(&side, "POST", MOVE, wish).await;
        assert_eq!(status, StatusCode::OK, "{said}");
        let report = side.done().await.report.unwrap();
        assert_eq!(report.smaller_pictures > 0, asked.is_some());
        let small = side.count("SELECT COUNT(*) FROM attachments WHERE full_size > 0");
        assert_eq!(small.await, report.smaller_pictures);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_host_copies_pauses_and_goes_on_without_a_code() {
    let mut side = hosted("import-hosted-whole", 3000).await;
    side.fake.faults().change(|plan| plan.latency_ms = 5);
    let (status, said) = host(&side, "POST", MOVE, wish(&side, "all")).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    let import = &said["import"];
    assert_eq!(import["state"], "running", "{said}");
    assert!(import["invite_url"].is_null() && import["code"].is_null());
    let id = import["id"].clone();
    // Its answer was lost.
    let (_, said) = host(&side, "POST", MOVE, wish(&side, "all")).await;
    assert_eq!(said["import"]["id"], id);
    let mut other = wish(&side, "all");
    other["guild_id"] = json!("12345678901234567");
    let (status, _) = host(&side, "POST", MOVE, other).await;
    assert_eq!(status, StatusCode::CONFLICT);

    side.until(|status| status.progress.messages > 200 && !status.progress.now.is_empty())
        .await;
    let (_, said) = host(&side, "POST", "/hosted/move/pause", Value::Null).await;
    assert_eq!(said["import"]["state"], "paused");
    side.restarted_hosted().await;
    let (_, said) = host(&side, "POST", MOVE, wish(&side, "all")).await;
    assert_eq!(said["import"]["id"], id, "it goes on in the same copy");
    side.done().await;
    assert_open_channels_are_here(&side).await;

    let (_, said) = host(&side, "GET", MOVE, Value::Null).await;
    let helpers = said["helpers"].as_array().unwrap();
    assert!(!helpers.is_empty(), "{said}");
    assert!(helpers.iter().all(|it| it["role"] != "Booster"), "{said}");
    let (status, invite) = host(&side, "POST", "/hosted/move/invite", Value::Null).await;
    assert_eq!(status, StatusCode::CREATED);
    assert!(invite["code"].as_str().unwrap().len() >= 6);
    let left: i64 =
        sqlx::query_scalar("SELECT expires_at - created_at FROM invites WHERE code = ?")
            .bind(invite["code"].as_str().unwrap())
            .fetch_one(&side.pool)
            .await
            .unwrap();
    let day = 24 * 60 * 60 * 1000;
    assert!((29 * day..=31 * day).contains(&left), "{left}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_with_a_bot_of_the_owners_own_is_none_of_the_hosts() {
    let side = hosted("import-hosted-own", 100).await;
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.until(|status| {
        status
            .progress
            .recent
            .iter()
            .any(|done| done.name.is_some())
    })
    .await;
    let hold = |token: Option<&'static str>| {
        sqlx::query("UPDATE discord_imports SET token = ?, state = 'paused'")
            .bind(token)
            .execute(&side.pool)
    };
    hold(Some("their.own.token")).await.unwrap();
    side.imports().halt().await;
    let (_, said) = host(&side, "GET", MOVE, Value::Null).await;
    let progress = &said["import"]["progress"];
    let recent = progress["recent"].as_array().unwrap();
    assert!(!recent.is_empty(), "{said}");
    assert!(recent.iter().all(|done| done["name"].is_null()), "{said}");
    for (method, path) in [("DELETE", MOVE), ("POST", "/hosted/move/pause")] {
        let (status, _) = host(&side, method, path, Value::Null).await;
        assert_eq!(status, StatusCode::CONFLICT, "{method} {path}");
    }
    // Ours, after the gate closed.
    hold(None).await.unwrap();
    let (status, said) = host(&side, "DELETE", MOVE, Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    assert_eq!(said["import"]["state"], "cancelled");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stopped_copy_keeps_no_key_and_what_it_brought() {
    let side = hosted("import-hosted-stop", 3000).await;
    side.fake.faults().change(|plan| plan.latency_ms = 10);
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.until(|status| status.progress.messages > 100).await;
    let (status, said) = host(&side, "DELETE", MOVE, Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(said["import"]["state"], "cancelled");
    let held: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL")
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert_eq!(held, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_newest_files_come_when_there_is_no_room_for_all() {
    let mut side = hosted("import-hosted-fit", 6000).await;
    const ROOM: u64 = 100_000;
    side.state.media = side.state.media.clone().with_total_ceiling(Some(ROOM));
    host(&side, "POST", MOVE, wish(&side, "newest")).await;
    tokio::time::sleep(Duration::from_millis(50)).await;
    let report = side.done().await.report.unwrap();
    assert_open_channels_are_here(&side).await;
    let left_out = about(&report.differences, "files_left_out");
    assert_eq!(left_out.len(), 1, "{:?}", report.differences);
    assert!(about(&report.differences, "file_missing").is_empty());
    let held: i64 = side.state.store.total_attachment_bytes().await.unwrap();
    assert!((ROOM * 7 / 10..=ROOM).contains(&(held as u64)), "{held}");
    // The messages with files that came are newer than those whose files did not, but for single large ones.
    let (oldest_here, newest_left): (i64, i64) = sqlx::query_as(
        "SELECT (SELECT MIN(m.created_at) FROM messages m JOIN message_attachments a ON a.message_id = m.id),
                (SELECT MAX(m.created_at) FROM messages m JOIN discord_import_files f ON f.message_id = m.id
                  WHERE f.size <= ?)",
    )
    .bind((ROOM * 9 / 10 / 20) as i64)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert!(oldest_here >= newest_left, "{oldest_here} {newest_left}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_second_copy_brings_what_is_new_and_leaves_the_name() {
    let side = hosted("import-hosted-again", 100).await;
    let count = || async {
        sqlx::query_scalar::<_, i64>("SELECT COUNT(*) FROM messages")
            .fetch_one(&side.pool)
            .await
            .unwrap()
    };
    let name = || async {
        let sql = "SELECT value FROM server_meta WHERE key = 'deployment_name'";
        sqlx::query_scalar::<_, String>(sql)
            .fetch_one(&side.pool)
            .await
            .unwrap()
    };
    let (status, first) = host(&side, "POST", MOVE, wish(&side, "all")).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    side.done().await;
    assert_ne!(name().await, "slim-m", "the first copy gives its name");
    side.state.store.set_deployment_name("Ours").await.unwrap();
    let before = count().await;

    let (status, second) = host(&side, "POST", MOVE, wish(&side, "all")).await;
    assert_eq!(status, StatusCode::OK, "{second}");
    assert_ne!(second["import"]["id"], first["import"]["id"]);
    side.done().await;
    assert_eq!(name().await, "Ours");
    assert_eq!(count().await, before);
}
