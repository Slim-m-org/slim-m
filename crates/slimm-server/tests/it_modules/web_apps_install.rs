// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web app (decision 0149): the manifest, the install and its approvals, and export and import.

use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};

use crate::support;
use support::module_world::world;
use support::wasm_fixtures::{canned_ok_wasm, sha256_hex};
use support::web_app_package::{
    OTHER_PAGE, admin, call, good, install, manifest, package, preview,
};
use support::web_app_world::PAGE;

#[tokio::test]
async fn a_manifest_with_a_web_app_is_accepted_and_shown() {
    let w = world("slimm-wa-manifest-ok").await;
    let token = admin(&w).await;
    let (status, shown) = preview(&w, &token, good(PAGE)).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    assert_eq!(shown["web_app"]["title"], "Low Poly Arena");
    assert_eq!(shown["web_app"]["max_players"], 12);
    assert_eq!(shown["web_app"]["sha256"], sha256_hex(PAGE));
    assert_eq!(shown["addon_api"], 8);
}

#[tokio::test]
async fn the_default_player_count_is_sixteen() {
    let w = world("slimm-wa-manifest-default").await;
    let token = admin(&w).await;
    let wasm = canned_ok_wasm("hello");
    let mut m = manifest(&wasm, PAGE);
    m["web_app"].as_object_mut().unwrap().remove("max_players");
    m["web_app"].as_object_mut().unwrap().remove("permission");
    let (status, shown) = preview(&w, &token, package(m, &wasm, Some(PAGE))).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    assert_eq!(shown["web_app"]["max_players"], 16);
}

#[tokio::test]
async fn asking_to_share_data_is_shown_and_changes_what_is_reviewed() {
    let w = world("slimm-wa-manifest-shared").await;
    let token = admin(&w).await;
    let (_, plain) = preview(&w, &token, good(PAGE)).await;
    assert!(plain["web_app"].get("shared_data").is_none());
    let wasm = canned_ok_wasm("hello");
    let mut m = manifest(&wasm, PAGE);
    m["web_app"]["shared_data"] = json!(true);
    let (status, asks) = preview(&w, &token, package(m, &wasm, Some(PAGE))).await;
    assert_eq!(status, StatusCode::OK, "{asks}");
    assert_eq!(asks["web_app"]["shared_data"], true);
    assert_ne!(asks["review_digest"], plain["review_digest"]);
}

type Break = Box<dyn Fn(&mut Value)>;

#[tokio::test]
async fn every_malformed_web_app_is_refused() {
    let w = world("slimm-wa-manifest-bad").await;
    let token = admin(&w).await;
    let wasm = canned_ok_wasm("hello");
    let cases: Vec<(&str, Break)> = vec![
        ("no capability", Box::new(|m| m["capabilities"] = json!([]))),
        (
            "no block",
            Box::new(|m| {
                m.as_object_mut().unwrap().remove("web_app");
            }),
        ),
        ("old level", Box::new(|m| m["addon_api"] = json!(7))),
        (
            "no level",
            Box::new(|m| {
                m.as_object_mut().unwrap().remove("addon_api");
            }),
        ),
        (
            "long title",
            Box::new(|m| m["web_app"]["title"] = json!("t".repeat(41))),
        ),
        (
            "blank title",
            Box::new(|m| m["web_app"]["title"] = json!("  ")),
        ),
        (
            "unknown permission",
            Box::new(|m| m["web_app"]["permission"] = json!("nope")),
        ),
        (
            "no players",
            Box::new(|m| m["web_app"]["max_players"] = json!(0)),
        ),
        (
            "too many players",
            Box::new(|m| m["web_app"]["max_players"] = json!(33)),
        ),
        (
            "wrong name",
            Box::new(|m| m["web_app"]["artifact"]["path"] = json!("modules/arena/index.html")),
        ),
        (
            "dot dot",
            Box::new(|m| m["web_app"]["artifact"]["path"] = json!("../app.html")),
        ),
        (
            "empty segment",
            Box::new(|m| m["web_app"]["artifact"]["path"] = json!("modules//app.html")),
        ),
        (
            "backslash",
            Box::new(|m| m["web_app"]["artifact"]["path"] = json!("modules\\app.html")),
        ),
        (
            "short sha",
            Box::new(|m| m["web_app"]["artifact"]["sha256"] = json!("abc")),
        ),
        (
            "upper sha",
            Box::new(|m| m["web_app"]["artifact"]["sha256"] = json!("A".repeat(64))),
        ),
        (
            "no artifact",
            Box::new(|m| {
                m["web_app"].as_object_mut().unwrap().remove("artifact");
            }),
        ),
    ];
    for (name, break_it) in cases {
        let mut m = manifest(&wasm, PAGE);
        break_it(&mut m);
        let (status, body) = preview(&w, &token, package(m, &wasm, Some(PAGE))).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{name}: {body}");
    }
}

#[tokio::test]
async fn a_package_carries_its_page_exactly_when_the_manifest_has_one() {
    let w = world("slimm-wa-package-page").await;
    let token = admin(&w).await;
    let wasm = canned_ok_wasm("hello");
    let (status, body) = preview(&w, &token, package(manifest(&wasm, PAGE), &wasm, None)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(body.to_string().contains("no page"), "{body}");

    let (status, _) = preview(
        &w,
        &token,
        package(manifest(&wasm, PAGE), &wasm, Some(OTHER_PAGE)),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::BAD_REQUEST,
        "a page that is not the pinned one"
    );

    let mut plain = manifest(&wasm, PAGE);
    plain.as_object_mut().unwrap().remove("web_app");
    plain["capabilities"] = json!([]);
    let (status, body) = preview(&w, &token, package(plain, &wasm, Some(PAGE))).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");

    let big = vec![b'x'; 8 * 1024 * 1024 + 1];
    let (status, body) = preview(
        &w,
        &token,
        package(manifest(&wasm, &big), &wasm, Some(&big)),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(body.to_string().contains("too large"), "{body}");
}

#[tokio::test]
async fn an_install_stores_the_page_with_the_module() {
    let w = world("slimm-wa-install").await;
    let token = admin(&w).await;
    let (status, installed) = install(&w, &token, good(PAGE), Some(&["web.app"])).await;
    assert_eq!(status, StatusCode::OK, "{installed}");
    assert!(
        installed["approved_host_capabilities"]
            .as_array()
            .unwrap()
            .contains(&json!("web.app"))
    );
    let app = w.store.module_web_app("arena").await.unwrap().unwrap();
    assert_eq!(
        (app.title.as_str(), app.max_players),
        ("Low Poly Arena", 12)
    );
    assert_eq!(app.permission.as_deref(), Some("play"));
    assert_eq!(app.sha256, sha256_hex(PAGE));
    let stored = w.store.module_web_page("arena", &app.sha256).await.unwrap();
    assert_eq!(stored.as_deref(), Some(PAGE));
    assert_eq!(
        w.store
            .module_web_page("arena", &"0".repeat(64))
            .await
            .unwrap(),
        None
    );
}

#[tokio::test]
async fn a_page_that_is_not_the_pinned_one_installs_nothing() {
    let w = world("slimm-wa-mismatch").await;
    let token = admin(&w).await;
    let wasm = canned_ok_wasm("hello");
    let (status, body) = install(
        &w,
        &token,
        package(manifest(&wasm, PAGE), &wasm, Some(OTHER_PAGE)),
        Some(&["web.app"]),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(w.store.installed_module("arena").await.unwrap().is_none());
    assert!(w.store.module_web_app("arena").await.unwrap().is_none());
}

#[tokio::test]
async fn a_changed_page_alone_asks_for_approval_again() {
    let w = world("slimm-wa-reapprove").await;
    let token = admin(&w).await;
    install(&w, &token, good(PAGE), Some(&["web.app"])).await;
    let (_, same) = install(&w, &token, good(PAGE), None).await;
    assert!(
        same["approved_host_capabilities"]
            .as_array()
            .unwrap()
            .contains(&json!("web.app")),
        "the same page keeps its approval: {same}"
    );

    let wasm = canned_ok_wasm("hello");
    let changed = package(manifest(&wasm, OTHER_PAGE), &wasm, Some(OTHER_PAGE));
    let (_, before) = preview(&w, &token, good(PAGE)).await;
    let (_, after) = preview(&w, &token, changed.clone()).await;
    assert_ne!(
        before["review_digest"], after["review_digest"],
        "the page is part of what was reviewed"
    );

    let (status, updated) = install(&w, &token, changed, None).await;
    assert_eq!(status, StatusCode::OK, "{updated}");
    assert!(
        !updated["approved_host_capabilities"]
            .as_array()
            .unwrap()
            .contains(&json!("web.app")),
        "{updated}"
    );
    let app = w.store.module_web_app("arena").await.unwrap().unwrap();
    assert_eq!(app.sha256, sha256_hex(OTHER_PAGE));
    let channel = w.store.create_channel("lounge", "text").await.unwrap().id;
    let (status, _) = call(
        &w,
        "POST",
        &format!("/channels/{channel}/web-apps/arena/sessions"),
        &w.token,
        None,
    )
    .await;
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "an unapproved page cannot be opened"
    );
}

#[tokio::test]
async fn an_export_carries_the_page_and_installs_the_same_module_elsewhere() {
    let (a, b) = (
        world("slimm-wa-export-a").await,
        world("slimm-wa-export-b").await,
    );
    let (ta, tb) = (admin(&a).await, admin(&b).await);
    install(&a, &ta, good(PAGE), Some(&["web.app"])).await;
    let (status, exported) = call(&a, "GET", "/space/dock/modules/arena/export", &ta, None).await;
    assert_eq!(status, StatusCode::OK, "{exported}");
    assert_eq!(exported["web_artifact"], STANDARD.encode(PAGE));

    let (status, installed) = install(&b, &tb, exported.clone(), Some(&["web.app"])).await;
    assert_eq!(status, StatusCode::OK, "{installed}");
    let app = b.store.module_web_app("arena").await.unwrap().unwrap();
    assert_eq!(
        b.store
            .module_web_page("arena", &app.sha256)
            .await
            .unwrap()
            .as_deref(),
        Some(PAGE)
    );
    let (_, again) = call(&b, "GET", "/space/dock/modules/arena/export", &tb, None).await;
    assert_eq!(again, exported);
}
