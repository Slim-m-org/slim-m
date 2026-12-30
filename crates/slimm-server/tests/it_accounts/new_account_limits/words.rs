// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What counts as a link or a crowd, and when the first hours start and stop.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::store::{
    InstallModuleRequest, ModuleExtensionPointSpec, ModulePermissionSpec, ModuleRuntimeLimits,
};
use uuid::Uuid;

use super::{LINK, Limited, passed, refused};
use crate::support;
use support::app::{call, register_account};
use support::wasm_fixtures::{canned_raw_wasm, echo_request_wasm, sha256_hex};

/// A link with a control character in it, which is stripped before the text is stored.
const SPLIT: &str = "ht\u{1}tps://a.io";

async fn install_board(t: &Limited) {
    install_board_that(t, canned_raw_wasm(br#"{"ok":true,"output":"hi"}"#)).await;
}

async fn install_board_that(t: &Limited, wasm: Vec<u8>) {
    let point = |kind, name, command| ModuleExtensionPointSpec {
        kind,
        name,
        description: None,
        permission: Some("play"),
        command,
        language: None,
    };
    let store = &t.app.store;
    store
        .install_module_with_artifact(
            InstallModuleRequest {
                id: "board",
                name: "Board",
                version: "0.1.0",
                artifact_sha256: &sha256_hex(&wasm),
                approved_capabilities: &[],
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &[ModulePermissionSpec {
                    key: "play",
                    name: "Play",
                    description: "play",
                }],
                extension_points: &[
                    point("command", "run", None),
                    point("app", "Board", Some("run")),
                ],
            },
            &wasm,
        )
        .await
        .unwrap();
    store.set_module_enabled("board", true).await.unwrap();
    let role = store
        .create_role("players", Permissions::NONE, false)
        .await
        .unwrap();
    store.assign_role(t.app.member.id, role).await.unwrap();
    store
        .grant_module_permission(role, "board", "play")
        .await
        .unwrap();
}

#[tokio::test]
async fn an_app_launch_is_read_as_it_will_be_stored() {
    let t = Limited::start().await;
    install_board(&t).await;
    let uri = format!("{}/apps", t.messages());
    let launch = |content: &str| json!({ "id": Uuid::now_v7(), "module_id": "board", "command": "run", "content": content });
    refused(t.member("POST", &uri, Some(launch(SPLIT))).await);
    passed(t.member("POST", &uri, Some(launch("a game"))).await);
}

#[tokio::test]
async fn a_poll_caption_is_read_as_it_will_be_stored() {
    let t = Limited::start().await;
    let uri = format!("{}/polls", t.messages());
    let poll = json!({ "id": Uuid::now_v7(), "content": SPLIT, "question": "well?", "options": ["yes", "no"] });
    refused(t.member("POST", &uri, Some(poll)).await);
}

#[tokio::test]
async fn canvas_comments_are_read_as_they_will_be_stored() {
    let t = Limited::start().await;
    let board = t
        .app
        .store
        .create_channel("board", "canvas")
        .await
        .unwrap()
        .id;
    let note = json!({
        "id": Uuid::now_v7(), "kind": "note", "x": 1.0, "y": 1.0, "w": 100.0, "h": 60.0,
        "props": { "text": "hi", "color": "annotation" },
    });
    let objects = format!("/channels/{board}/canvas/objects");
    let (status, placed) = t.admin("POST", &objects, Some(note)).await;
    assert!(status.is_success(), "{placed}");
    let uri = format!("{objects}/{}/comments", placed["id"].as_str().unwrap());
    let id = Uuid::now_v7();
    let comment = |body: &str| json!({ "id": id, "body": body });
    refused(t.member("POST", &uri, Some(comment(SPLIT))).await);
    passed(t.member("POST", &uri, Some(comment("fine"))).await);
    let edit = json!({ "body": SPLIT });
    refused(t.member("PATCH", &format!("{uri}/{id}"), Some(edit)).await);
}

#[tokio::test]
async fn a_batch_of_objects_with_one_link_is_refused_whole() {
    let t = Limited::start().await;
    let board = t
        .app
        .store
        .create_channel("board", "canvas")
        .await
        .unwrap()
        .id;
    let note = |text: &str| {
        json!({
            "id": Uuid::now_v7(), "kind": "note", "x": 1.0, "y": 1.0, "w": 100.0, "h": 60.0,
            "props": { "text": text, "color": "annotation" },
        })
    };
    let uri = format!("/channels/{board}/canvas/objects/batch");
    let linked = json!({ "objects": [note("one"), note(LINK)] });
    refused(t.member("POST", &uri, Some(linked)).await);
    let plain = json!({ "objects": [note("one"), note("two")] });
    passed(t.member("POST", &uri, Some(plain)).await);
}

#[tokio::test]
async fn a_slash_written_escaped_in_module_input_still_counts() {
    let t = Limited::start().await;
    let input = json!({ "input": r#"{"url":"https:\/\/a.io"}"# });
    refused(
        t.member("POST", "/modules/board/commands/run", Some(input))
            .await,
    );
}

#[tokio::test]
async fn a_link_inside_code_is_only_text() {
    let t = Limited::start().await;
    let token = &t.app.member.token;
    passed(t.say(token, "`http://a.io`").await);
    passed(t.say(token, "```\nhttp://a.io\n```").await);
    refused(t.say(token, "`code` http://a.io").await);
    passed(t.say(token, "@[Crew] `http://a.io`").await);
}

/// The app reads each of these as a link beside or inside struck or slanted text.
#[tokio::test]
async fn a_link_beside_a_styled_role_or_message_link_still_counts() {
    let t = Limited::start().await;
    let token = &t.app.member.token;
    refused(t.say(token, "@[a ` b] http://a.io `").await);
    refused(t.say(token, "~~slimm://message?x` `http://a.io~~ `").await);
    refused(t.say(token, "~~@[a`] `http://a.io~~ `").await);
    refused(t.say(token, "_x slimm://message?a_` `http://a.io`").await);
}

#[tokio::test]
async fn more_than_eight_names_in_one_message_are_too_many() {
    let t = Limited::start().await;
    let token = &t.app.member.token;
    let names = |count: usize| {
        (0..count)
            .map(|n| format!("@person{n} "))
            .collect::<String>()
    };
    passed(
        t.say(token, &format!("{} @person0 @person1", names(8)))
            .await,
    );
    refused(t.say(token, &names(9)).await);
    passed(t.say(&t.app.admin.token, &names(9)).await);
}

async fn left(t: &Limited, user: &str) -> Value {
    let uri = format!("/members/{user}/new-account");
    let (_, state) = t.admin("GET", &uri, None).await;
    state["seconds_left"].clone()
}

#[tokio::test]
async fn never_more_than_the_limit_is_left() {
    let t = Limited::start().await;
    t.age(t.app.member.id, -100_000).await;
    let member = t.app.member.id.to_string();
    assert_eq!(left(&t, &member).await, json!(86_400));
}

#[tokio::test]
async fn people_already_here_are_not_limited_when_the_limit_goes_up() {
    let t = Limited::start().await;
    t.set_limit(0).await;
    t.set_limit(3_600).await;
    passed(t.say(&t.app.member.token, LINK).await);

    let late = register_account(&t.app.store, "late").await;
    let old_hand = register_account(&t.app.store, "old-hand").await;
    t.age(old_hand.id, 3_601).await;
    t.set_limit(604_800).await;
    assert_eq!(left(&t, &old_hand.id.to_string()).await, Value::Null);
    assert!(left(&t, &late.id.to_string()).await.is_i64());
}

#[tokio::test]
async fn opening_the_space_limits_nobody_who_is_in_it() {
    let t = Limited::start().await;
    let automatic = json!({ "new_account_limit_seconds": null });
    passed(t.admin("PATCH", "/space/settings", Some(automatic)).await);
    let (_, settings) = t.admin("GET", "/space/settings", None).await;
    assert_eq!(settings["new_account_limit_automatic"], true);
    assert_eq!(settings["new_account_limit_seconds"], 0);
    let open = json!({ "join_policy": "open" });
    passed(t.admin("PATCH", "/space/settings", Some(open)).await);
    let (_, settings) = t.admin("GET", "/space/settings", None).await;
    assert_eq!(settings["new_account_limit_seconds"], 86_400);
    passed(t.say(&t.app.member.token, LINK).await);
}

#[tokio::test]
async fn the_first_hours_start_when_somebody_is_let_in() {
    let t = Limited::start().await;
    let open = json!({ "join_policy": "open" });
    passed(t.admin("PATCH", "/space/settings", Some(open)).await);
    let approval = json!({ "approval": true });
    passed(t.admin("PATCH", "/space/join-checks", Some(approval)).await);
    let body = json!({ "username": "waiter", "password": "hunter2hunter2", "device_name": "cli" });
    let (_, session) = call(&t.app.router, "POST", "/auth/register", None, Some(body)).await;
    let user = session["user_id"].as_str().unwrap().to_owned();
    sqlx::query("UPDATE users SET created_at = created_at - 172800000 WHERE username = 'waiter'")
        .execute(&t.app.pool)
        .await
        .unwrap();
    let accept = format!("/join/requests/{user}/accept");
    passed(t.admin("POST", &accept, None).await);
    assert!(left(&t, &user).await.as_i64().unwrap() > 86_000);
}

#[tokio::test]
async fn a_module_that_repeats_its_input_does_not_carry_more_names() {
    let t = Limited::start().await;
    install_board_that(&t, echo_request_wasm()).await;
    let mut names = String::new();
    for n in 0..9 {
        register_account(&t.app.store, &format!("person{n}")).await;
        names.push_str(&format!("@person{n} "));
    }
    refused(t.say(&t.app.member.token, &names).await);
    let run = json!({"input": names, "channel_id": t.general, "post_output": true});
    let uri = "/modules/board/commands/run";
    let (status, body) = t.member("POST", uri, Some(run)).await;
    let pinged: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM message_mentions")
        .fetch_one(&t.app.pool)
        .await
        .unwrap();
    assert_eq!(pinged, 0, "{status} {body}");
}

/// An app sends its module JSON, which may write a character escaped.
#[tokio::test]
async fn what_is_typed_inside_an_app_is_held_like_a_message() {
    let t = Limited::start().await;
    install_board_that(&t, echo_request_wasm()).await;
    let id = Uuid::now_v7();
    let uri = format!("{}/apps", t.messages());
    let launch = json!({ "id": id, "module_id": "board", "command": "run" });
    passed(t.member("POST", &uri, Some(launch)).await);
    let press = format!("/messages/{id}/blocks/0/run");
    let typed = |input: &str| json!({ "module_id": "board", "command": "run", "input": input });
    let named = |count: usize| {
        let names: Vec<String> = (0..count).map(|n| format!("\\u0040person{n}")).collect();
        format!(r#"{{"action":"say","text":"{}"}}"#, names.join(" "))
    };
    refused(t.member("POST", &press, Some(typed(&named(9)))).await);
    let link = r#"{"action":"say","text":"https\u003a//a.io"}"#;
    refused(t.member("POST", &press, Some(typed(link))).await);
    passed(t.member("POST", &press, Some(typed(&named(8)))).await);
    // The board's own state is not what they typed.
    let state = r#"{"action":"say","text":"hi","state":"https://a.io"}"#;
    passed(t.member("POST", &press, Some(typed(state))).await);
}

/// A module may read more kinds of text than plain JSON.
#[tokio::test]
async fn input_that_is_not_json_is_read_with_its_escapes_too() {
    let t = Limited::start().await;
    install_board_that(&t, echo_request_wasm()).await;
    let id = Uuid::now_v7();
    let uri = format!("{}/apps", t.messages());
    let launch = json!({ "id": id, "module_id": "board", "command": "run" });
    passed(t.member("POST", &uri, Some(launch)).await);
    let press = format!("/messages/{id}/blocks/0/run");
    let typed = |input: &str| json!({ "module_id": "board", "command": "run", "input": input });
    let named = |count: usize| {
        let names: Vec<String> = (0..count).map(|n| format!("\\u0040person{n}")).collect();
        format!("say {}", names.join(" "))
    };
    let trailing_comma = r#"{"action":"say","text":"\u0068ttps:\/\/a.io",}"#;
    for input in ["say https\\u003a//a.io", trailing_comma, named(9).as_str()] {
        refused(t.member("POST", &press, Some(typed(input))).await);
    }
    for input in ["say C:\\users\\u00", "\\ud83d\\u", named(8).as_str()] {
        passed(t.member("POST", &press, Some(typed(input))).await);
    }
}
