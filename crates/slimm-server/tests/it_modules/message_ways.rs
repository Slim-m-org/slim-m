// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The table "What a message sets off" in docs/internals.md, one test for each way a message
//! comes in or goes out: what live clients are told in which order, whom a push is owed, who is
//! blamed. The welcome is in `it_spaces::space_welcome`, the web app sweep in `web_app_messages`.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::hub::{Event, MessageEvent};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::push::PushSender;
use slimm_server::store::NewMessage;
use slimm_server::voice::{RING_TIMEOUT, VoiceService};
use sqlx::{Connection, SqliteConnection};
use tokio::sync::broadcast::Receiver;

use crate::support;
use support::module_hooks_world::install_surface_app;
use support::module_world::{Install, World, post_request, world_with};
use support::wasm_fixtures::host_call_loop_wasm;

mod going;

/// A push that is done leaves no row behind; the trigger keeps a copy of each that was owed.
const KEEP_A_COPY: &str = "CREATE TABLE copies AS SELECT * FROM push_outbox;
    CREATE TRIGGER copies AFTER INSERT ON push_outbox BEGIN
        INSERT INTO copies SELECT * FROM push_outbox WHERE message_id = NEW.message_id;
    END;";

struct Ways {
    w: World,
    /// A thread in `general`, so that a reply count has to move too.
    thread: ChannelId,
    general: ChannelId,
    voice: VoiceService,
    db: SqliteConnection,
    events: Receiver<Event>,
}

async fn ways(name: &str) -> Ways {
    let config = Config {
        push_relay_url: Some("http://127.0.0.1:9".to_owned()),
        push_relay_key: Some("nobody-listens".to_owned()),
        ..Config::default()
    };
    let push = PushSender::new(&config).unwrap();
    let secret = "a-test-secret-of-at-least-32-characters";
    let voice = VoiceService::for_test("wss://livekit.example.com", "key", secret);
    let in_call = voice.clone();
    let w = world_with(name, |state| state.push(push).voice(in_call)).await;
    let general = w.store.create_channel("general", "text").await.unwrap().id;
    let thread = thread_in(&w, general).await;
    let url = format!("sqlite://{}", w.db_path);
    let mut db = SqliteConnection::connect(&url).await.unwrap();
    sqlx::raw_sql(KEEP_A_COPY).execute(&mut db).await.unwrap();
    let events = w.hub.subscribe();
    Ways {
        w,
        thread,
        general,
        voice,
        db,
        events,
    }
}

async fn thread_in(w: &World, channel: ChannelId) -> ChannelId {
    let root = MessageId::generate();
    let plain = NewMessage::plain(channel, w.user.id, root, "root");
    w.store.send_message(plain).await.unwrap();
    let opened = w.store.open_thread(channel, root).await.unwrap();
    opened.channel.id
}

fn message(content: &str) -> Value {
    json!({ "id": MessageId::generate().to_string(), "content": content })
}

fn id_of(message: &Value) -> MessageId {
    MessageId(message["id"].as_str().unwrap().parse().unwrap())
}

/// What a client would notice of `event`, in a word or two.
fn told(event: Event) -> String {
    let message = match event {
        Event::Message(message) => message,
        Event::ReadStateChanged { .. } => return "read".to_owned(),
        other => {
            let shown = format!("{other:?}");
            let end = shown.find([' ', '(', '{']).unwrap_or(shown.len());
            return shown[..end].to_owned();
        }
    };
    match message {
        MessageEvent::Created {
            poll,
            app_surface,
            call,
            embeds,
            attachments,
            lookups,
            ..
        } => {
            let carried = [
                (poll.is_some(), " poll"),
                (app_surface.is_some(), " app"),
                (call.is_some(), " call"),
                (!embeds.is_empty(), " embeds"),
                (!attachments.is_empty(), " files"),
                (lookups.is_silent(), " silent"),
            ];
            let carried = carried.into_iter().filter(|(is_there, _)| *is_there);
            carried.fold("created".to_owned(), |said, (_, what)| said + what)
        }
        MessageEvent::ThreadUpdated { reply_count, .. } => format!("count {reply_count}"),
        MessageEvent::Deleted { op_seq, batch, .. } => {
            assert!(op_seq.is_some(), "a delete without its place in the stream");
            match batch {
                Some(batch) => format!("deleted, one of {}", batch.len()),
                None => "deleted".to_owned(),
            }
        }
        MessageEvent::Unpinned { .. } => "unpinned".to_owned(),
        MessageEvent::Edited { .. } => "edited".to_owned(),
        _ => "other".to_owned(),
    }
}

impl Ways {
    fn told(&mut self) -> Vec<String> {
        std::iter::from_fn(|| self.events.try_recv().ok())
            .map(told)
            .collect()
    }

    async fn post(&self, path: &str, body: Value) -> Value {
        let (status, answer) = self.w.call_json("POST", path, body).await;
        assert_eq!(status, 200, "{answer}");
        answer
    }

    async fn number(&mut self, sql: &'static str) -> i64 {
        let count = sqlx::query_scalar(sql).fetch_one(&mut self.db);
        count.await.unwrap()
    }

    /// How many pushes were owed so far, once each of them was seen to.
    async fn pushes(&mut self) -> i64 {
        let start = Instant::now();
        while self.number("SELECT COUNT(*) FROM push_outbox").await > 0 {
            assert!(start.elapsed() < Duration::from_secs(20), "never sent");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        self.number("SELECT COUNT(*) FROM copies").await
    }

    /// Nobody is told twice, and nobody is woken twice, when the answer was lost.
    async fn once(&mut self, path: &str, body: Value, first: &[&str]) {
        let path = format!("/channels/{}/messages{path}", self.thread);
        self.post(&path, body.clone()).await;
        assert_eq!(self.told(), first);
        assert_eq!(self.pushes().await, 1);
        self.post(&path, body).await;
        assert!(self.told().is_empty(), "a retry tells nobody");
        assert_eq!(self.pushes().await, 1);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_somebody_sends() {
    let mut all = ways("slimm-ways-send").await;
    let expected = ["read", "created", "count 1"];
    all.once("", message("hello"), &expected).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_poll() {
    let mut all = ways("slimm-ways-poll").await;
    let mut poll = message("");
    poll["question"] = json!("Tea?");
    poll["options"] = json!(["yes", "no"]);
    let expected = ["read", "created poll", "count 1"];
    all.once("/polls", poll, &expected).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn an_app_somebody_starts() {
    let mut all = ways("slimm-ways-app").await;
    install_surface_app(&all.w).await;
    let mut launch = message("come play");
    launch["module_id"] = json!("widget");
    launch["command"] = json!("surf");
    all.told();
    let expected = ["read", "created app", "count 1"];
    all.once("/apps", launch, &expected).await;
}

/// The account behind a webhook reads nothing, so no marker of its moves.
#[tokio::test(flavor = "multi_thread")]
async fn a_webhooks_post() {
    let mut all = ways("slimm-ways-webhook").await;
    let nia = all.w.user.id;
    let made = all.w.store.create_webhook(all.thread, "alerts", nia).await;
    let made = made.unwrap();
    let path = format!("/webhooks/{}/{}?wait=true", made.webhook.id, made.token);
    let body = json!({ "content": "done", "embeds": [{ "title": "build" }] });
    all.post(&path, body).await;
    assert_eq!(all.told(), ["created embeds", "count 1"]);
    assert_eq!(all.pushes().await, 1);
    let nobody = json!({ "content": "done", "allowed_mentions": { "parse": [] } });
    all.post(&path, nobody).await;
    assert_eq!(all.told(), ["created silent", "count 2"]);
    assert_eq!(all.pushes().await, 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_modules_post() {
    let mut all = ways("slimm-ways-module").await;
    let post = post_request(&all.thread.to_string(), "done");
    let install = Install {
        id: "poster",
        wasm: host_call_loop_wasm(&post, 1),
        declared: &["message.post"],
        approved_host: &["message.post"],
    };
    all.w.install(install).await;
    all.told();
    all.w.run_in("poster", Some(all.thread)).await;
    assert_eq!(all.told(), ["read", "created", "count 1"]);
    assert_eq!(all.pushes().await, 1);
}

/// Only a missed call wakes the person who missed it; an answered one leaves its record alone.
#[tokio::test(flavor = "multi_thread")]
async fn the_record_of_a_missed_call() {
    let mut all = ways("slimm-ways-call").await;
    let bob = all.w.store.create_user("bob", "Bob").await.unwrap().id;
    let dm = all.post(&format!("/dms/{bob}"), Value::Null).await;
    let voice = format!("/channels/{}/voice", dm["channel_id"].as_str().unwrap());
    let beat = format!("{voice}/heartbeat");
    let (status, _) = all.w.call_json("POST", &beat, Value::Null).await;
    assert_eq!(status, 204);
    all.post(&format!("{voice}/ring"), Value::Null).await;
    all.told();
    let (state, later) = (&all.w.state, Instant::now() + RING_TIMEOUT);
    slimm_server::sweep_stale_call_rings_at(
        &all.voice,
        &all.w.hub,
        &state.store,
        &state.push,
        later,
    )
    .await;
    let mut told = all.told();
    told.retain(|one| one == "read" || one.starts_with("created") || one.starts_with("count"));
    assert_eq!(told, ["read", "created call"]);
    assert_eq!(all.pushes().await, 1);
}

/// A second member who may remove what others wrote.
async fn moderator(w: &World) -> (UserId, String) {
    let store = &w.store;
    let person = store.create_user("mo", "Mo").await.unwrap().id;
    let may = Permissions::MANAGE_MESSAGES;
    let role = store.create_role("mods", may, false).await.unwrap();
    store.assign_role(person, role).await.unwrap();
    let session = store.open_session(person, "phone").await.unwrap();
    (person, session.access_token)
}
