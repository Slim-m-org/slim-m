// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of its own a call tile may stand on, apart from the banner:
//! who sees it, what choosing and removing it leaves, and what goes with the
//! account (decision 0074). Limits and rights are tested beside the banner's.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use slimm_server::media::Media;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
use support::app::{builder, call_as, json_body_or_null, register_token_id};
use support::exports::{account, world_with_media};
use support::images::{animated_gif, png, small_png};

const OWN: &str = "/me/call-tile-picture";

struct World {
    app: Router,
    hub: Hub,
    media: Media,
    pool: sqlx::SqlitePool,
    alice: (String, String),
    bob: String,
    _guard: support::TestDbGuard,
}

async fn world(prefix: &str) -> World {
    let (store, pool, guard) = support::new_store_with_pool(prefix).await;
    let (hub, media) = (Hub::new(), Media::for_tests());
    let app = builder(store.clone()).hub(hub.clone()).media(media.clone());
    let alice = register_token_id(&store, "alice").await;
    let bob = register_token_id(&store, "bob").await.0;
    World {
        app: app.router(),
        hub,
        media,
        pool,
        alice,
        bob,
        _guard: guard,
    }
}

async fn send(app: &Router, method: &str, uri: &str, token: &str, body: Vec<u8>) -> StatusCode {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(body))
        .unwrap();
    app.clone().oneshot(request).await.unwrap().status()
}

impl World {
    async fn alice(&self, method: &str, uri: &str, bytes: Vec<u8>) -> StatusCode {
        send(&self.app, method, uri, &self.alice.0, bytes).await
    }

    async fn choose(&self, word: &str) -> (StatusCode, Value) {
        let body = json!({ "call_tile": word });
        call_as(&self.app, "PATCH", "/me", &self.alice.0, Some(body)).await
    }

    /// What alice reads about herself, once bob is seen to be told of a picture only while it is used.
    async fn look(&self) -> Value {
        let mine = call_as(&self.app, "GET", "/me", &self.alice.0, None)
            .await
            .1;
        let uri = format!("/users/{}", self.alice.1);
        let seen = call_as(&self.app, "GET", &uri, &self.bob, None).await.1;
        for field in ["call_tile", "banner_updated_at"] {
            assert_eq!(mine[field], seen[field], "{field}");
        }
        let used = mine["call_tile"] == "picture";
        let field = "call_tile_picture_updated_at";
        let told = if used {
            mine[field].clone()
        } else {
            Value::Null
        };
        assert_eq!(seen[field], told, "{}", mine["call_tile"]);
        mine
    }

    /// The picture as bob is given it.
    async fn seen_by_bob(&self) -> (StatusCode, Option<String>) {
        let uri = format!("/users/{}/call-tile-picture", self.alice.1);
        let request = Request::builder()
            .uri(uri)
            .header("authorization", format!("Bearer {}", self.bob));
        let request = request.body(Body::empty()).unwrap();
        let response = self.app.clone().oneshot(request).await.unwrap();
        let kind = response.headers().get("content-type");
        let kind = kind.map(|kind| kind.to_str().unwrap().to_owned());
        let status = response.status();
        json_body_or_null(response).await;
        (status, kind)
    }
}

#[tokio::test]
async fn an_upload_is_on_the_tile_at_once_and_leaves_the_banner_alone() {
    let w = world("slimm-tile-picture-upload").await;
    assert_eq!(
        w.alice("POST", "/me/banner", small_png()).await,
        StatusCode::OK
    );
    let before = w.look().await;
    assert_eq!(before["call_tile"], "banner");
    assert!(
        before
            .as_object()
            .unwrap()
            .contains_key("call_tile_picture_updated_at"),
        "an app tells by the field that this server keeps one"
    );

    let mut events = w.hub.subscribe();
    let sent = png(1600, 1000, b"tile");
    assert_eq!(w.alice("POST", OWN, sent).await, StatusCode::OK);
    let mut told = 0;
    while let Ok(event) = events.try_recv() {
        told += usize::from(matches!(event, Event::ProfileChanged(_)));
    }
    assert_eq!(told, 1, "a running call reads the profile again");

    let after = w.look().await;
    assert_eq!(after["call_tile"], "picture");
    assert!(after["call_tile_picture_updated_at"].is_i64());
    assert_eq!(after["banner_updated_at"], before["banner_updated_at"]);
    let shown = w.seen_by_bob().await;
    assert_eq!(shown, (StatusCode::OK, Some("image/png".to_owned())));

    assert_eq!(w.alice("POST", OWN, animated_gif()).await, StatusCode::OK);
    let shown = w.seen_by_bob().await;
    assert_eq!(shown, (StatusCode::OK, Some("image/gif".to_owned())));
}

#[tokio::test]
async fn the_picture_is_kept_under_another_choice_and_removing_it_gives_the_banner() {
    let w = world("slimm-tile-picture-choose").await;
    let (status, refused) = w.choose("picture").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{refused}");
    assert_eq!(w.look().await["call_tile"], "banner");

    w.alice("POST", OWN, small_png()).await;
    let version = w.look().await["call_tile_picture_updated_at"].clone();
    for word in ["color", "plain", "banner", "picture"] {
        assert_eq!(w.choose(word).await.0, StatusCode::OK, "{word}");
        let look = w.look().await;
        assert_eq!(look["call_tile"], word);
        assert_eq!(look["call_tile_picture_updated_at"], version, "{word}");
        let fetched = match word {
            "picture" => StatusCode::OK,
            _ => StatusCode::NOT_FOUND,
        };
        assert_eq!(w.seen_by_bob().await.0, fetched, "{word}");
        let own = format!("/users/{}/call-tile-picture", w.alice.1);
        assert_eq!(w.alice("GET", &own, Vec::new()).await, StatusCode::OK);
    }

    assert_eq!(
        w.alice("DELETE", OWN, Vec::new()).await,
        StatusCode::NO_CONTENT
    );
    let look = w.look().await;
    assert_eq!(look["call_tile"], "banner");
    assert!(look["call_tile_picture_updated_at"].is_null());
    assert_eq!(w.seen_by_bob().await.0, StatusCode::NOT_FOUND);
    assert!(w.media.profile_files().await.unwrap().is_empty());

    // Removed from under another choice, it takes only itself away.
    w.alice("POST", OWN, small_png()).await;
    w.choose("plain").await;
    w.alice("DELETE", OWN, Vec::new()).await;
    assert_eq!(w.look().await["call_tile"], "plain");

    // A new one is what the tile shows, whatever it showed before.
    w.alice("POST", OWN, small_png()).await;
    assert_eq!(w.look().await["call_tile"], "picture");
}

/// Migration 0446 allows three words in `call_tile`, so a picture is a mark beside `banner`.
#[tokio::test]
async fn the_word_column_keeps_to_the_words_the_database_allows() {
    let w = world("slimm-tile-picture-word").await;
    w.alice("POST", OWN, small_png()).await;
    let word: String = sqlx::query_scalar("SELECT call_tile FROM users WHERE username = 'alice'")
        .fetch_one(&w.pool)
        .await
        .unwrap();
    assert_eq!(word, "banner");
    assert_eq!(w.look().await["call_tile"], "picture");
}

async fn with_a_picture(prefix: &str) -> (Store, Media, support::TestDbGuard) {
    let (store, guard) = support::new_store(prefix).await;
    (store, Media::for_tests(), guard)
}

#[tokio::test]
async fn it_is_in_the_members_own_export() {
    let (store, media, _guard) = with_a_picture("slimm-tile-picture-export").await;
    let w = world_with_media(store.clone(), media.clone());
    let (alice, _) = account(&store, "alice").await;
    let app = builder(store).media(media).router();
    let sent = send(&app, "POST", OWN, &alice, small_png()).await;
    assert_eq!(sent, StatusCode::OK);

    let archive = w.archive(&alice, "member").await;

    let profile = archive.json("profile.json");
    assert_eq!(profile["call_tile"], "picture");
    assert!(profile["call_tile_picture_updated_at"].is_i64());
    assert_eq!(archive.entries["profile/call-tile"], small_png());
}

#[tokio::test]
async fn whoever_manages_a_bot_still_learns_of_a_picture_it_put_away() {
    let (store, media, _guard) = with_a_picture("slimm-tile-picture-bot").await;
    let (root, _) = register_token_id(&store, "root").await;
    let app = builder(store).media(media).router();
    let name = Some(json!({ "username": "jelly", "permissions": 0 }));
    let (_, made) = call_as(&app, "POST", "/bots", &root, name).await;
    let bot = made["bot"]["user_id"].as_str().unwrap();
    let token = made["token"].as_str().unwrap();
    assert_eq!(
        send(&app, "POST", OWN, token, small_png()).await,
        StatusCode::OK
    );
    let plain = Some(json!({ "call_tile": "plain" }));
    call_as(&app, "PATCH", "/me", token, plain).await;

    let (_, seen) = call_as(&app, "GET", &format!("/users/{bot}"), &root, None).await;
    assert!(seen["call_tile_picture_updated_at"].is_null(), "{seen}");
    let (_, listed) = call_as(&app, "GET", "/bots", &root, None).await;
    assert!(
        listed[0]["call_tile_picture_updated_at"].is_i64(),
        "{listed}"
    );
}

#[tokio::test]
async fn it_goes_with_the_account() {
    let (store, media, _guard) = with_a_picture("slimm-tile-picture-gone").await;
    let app = builder(store.clone()).media(media.clone()).router();
    let (root, _) = register_token_id(&store, "root").await;
    let (alice, id) = register_token_id(&store, "alice").await;
    assert_eq!(
        send(&app, "POST", OWN, &alice, small_png()).await,
        StatusCode::OK
    );
    assert_eq!(media.profile_files().await.unwrap().len(), 1);

    let uri = format!("/members/{id}/account");
    let (status, body) = call_as(&app, "DELETE", &uri, &root, None).await;

    assert!(status.is_success(), "{body}");
    assert!(media.profile_files().await.unwrap().is_empty());
}
