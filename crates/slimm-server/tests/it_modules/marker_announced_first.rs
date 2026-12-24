// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every way to write a message moves its author's read marker and says so right after the commit,
//! ahead of the message itself and of what is still stored beside it. Said later, it would undo a
//! "mark as unread" that another device of theirs made in between.

use std::time::Duration;

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::hub::{Event, MessageEvent};
use slimm_server::ids::ChannelId;
use sqlx::sqlite::SqliteConnection;
use sqlx::{Connection, Executor};
use tokio::sync::broadcast::Receiver;
use uuid::Uuid;

use crate::apps_post_send;
use crate::support::module_world::{Install, World, post_request, world};
use crate::support::wasm_fixtures::host_call_loop_wasm;

/// Storing a mention takes long enough to see what was said before it.
const SLOW_MENTIONS: &str = "CREATE TRIGGER slow BEFORE INSERT ON message_mentions BEGIN
     SELECT COUNT(*) FROM sqlite_schema a, sqlite_schema b, (SELECT 1 FROM sqlite_schema LIMIT 8);
 END";

struct Told {
    world: World,
    channel: ChannelId,
    events: Receiver<Event>,
    db: SqliteConnection,
}

impl Told {
    async fn new(name: &str) -> Self {
        let world = world(name).await;
        world.store.create_user("bob", "Bob").await.unwrap();
        let channel = world.store.create_channel("general", "text").await;
        let mut db = SqliteConnection::connect(&world.db_path).await.unwrap();
        db.execute(SLOW_MENTIONS).await.unwrap();
        Self {
            channel: channel.unwrap().id,
            events: world.hub.subscribe(),
            world,
            db,
        }
    }

    fn write(&self, kind: &str, mut body: Value) -> Request<Body> {
        body["id"] = json!(Uuid::now_v7().to_string());
        body["content"] = json!("@bob Tea?");
        Request::builder()
            .method("POST")
            .uri(format!("/channels/{}/messages{kind}", self.channel))
            .header("authorization", format!("Bearer {}", self.world.token))
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap()
    }

    /// The next frame about the marker or a new message, for at most ten seconds.
    async fn next(&mut self) -> Event {
        let wanted = async {
            loop {
                let event = self.events.recv().await.unwrap();
                let is_wanted = matches!(
                    event,
                    Event::ReadStateChanged { .. } | Event::Message(MessageEvent::Created { .. })
                );
                if is_wanted {
                    return event;
                }
            }
        };
        let within = tokio::time::timeout(Duration::from_secs(10), wanted);
        within.await.expect("a frame")
    }

    /// The marker comes first, while the mention is still being stored, then the message.
    async fn hears_the_marker_first(&mut self, what: &str) {
        let first = self.next().await;
        let Event::ReadStateChanged {
            user_id,
            channel_id,
            last_read_seq,
            manually_unread,
        } = first
        else {
            panic!("{what}: the message came before the marker");
        };
        let mentions: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM message_mentions")
            .fetch_one(&mut self.db)
            .await
            .unwrap();
        assert_eq!(mentions, 0, "{what}: the marker waited for the mention");
        assert_eq!((user_id, channel_id), (self.world.user.id, self.channel));
        let Event::Message(MessageEvent::Created { message, .. }) = self.next().await else {
            panic!("{what}: a second marker instead of the message");
        };
        assert_eq!((last_read_seq, manually_unread), (message.seq.0, false));
        let stored = self.world.store.last_read_seq(user_id, channel_id).await;
        assert_eq!(stored.unwrap(), message.seq.0, "{what}");
    }
}

#[tokio::test]
async fn a_message_tells_the_marker_first() {
    let mut told = Told::new("slimm-marker-first-send").await;
    let request = told.write("", json!({}));
    let router = told.world.router.clone();
    let sent = tokio::spawn(tower::ServiceExt::oneshot(router, request));
    told.hears_the_marker_first("a message").await;
    assert!(sent.await.unwrap().unwrap().status().is_success());
}

#[tokio::test]
async fn a_poll_tells_the_marker_first() {
    let mut told = Told::new("slimm-marker-first-poll").await;
    let poll = json!({"question": "Tea?", "options": ["yes", "no"]});
    let request = told.write("/polls", poll);
    let router = told.world.router.clone();
    let sent = tokio::spawn(tower::ServiceExt::oneshot(router, request));
    told.hears_the_marker_first("a poll").await;
    assert!(sent.await.unwrap().unwrap().status().is_success());
}

#[tokio::test]
async fn an_app_tells_the_marker_first() {
    let mut told = Told::new("slimm-marker-first-app").await;
    apps_post_send::install(&told.world.store, true).await;
    apps_post_send::grant_play(&told.world.store, &told.world.user).await;
    let app = json!({"module_id": "widget", "command": "surf"});
    let request = told.write("/apps", app);
    let router = told.world.router.clone();
    let sent = tokio::spawn(tower::ServiceExt::oneshot(router, request));
    told.hears_the_marker_first("an app").await;
    assert!(sent.await.unwrap().unwrap().status().is_success());
}

/// The module writes in the name of whoever ran it, so it is their marker that moves.
#[tokio::test(flavor = "multi_thread")]
async fn a_module_post_tells_its_authors_marker_first() {
    let mut told = Told::new("slimm-marker-first-module").await;
    let post = post_request(&told.channel.to_string(), "@bob Tea?");
    let announcer = Install {
        id: "announcer",
        wasm: host_call_loop_wasm(&post, 1),
        declared: &["message.post"],
        approved_host: &["message.post"],
    };
    told.world.install(announcer).await;
    let request = Request::builder()
        .method("POST")
        .uri("/modules/announcer/commands/run")
        .header("authorization", format!("Bearer {}", told.world.token))
        .header("content-type", "application/json")
        .body(Body::from(
            json!({"input": "go", "channel_id": told.channel.to_string()}).to_string(),
        ))
        .unwrap();
    let router = told.world.router.clone();
    let ran = tokio::spawn(tower::ServiceExt::oneshot(router, request));
    told.hears_the_marker_first("a module post").await;
    assert!(ran.await.unwrap().unwrap().status().is_success());
}
