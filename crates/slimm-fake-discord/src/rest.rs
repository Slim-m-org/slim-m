// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The HTTP side: who may ask, the limits, and the routes the importer uses.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::extract::{Request, State};
use axum::http::{StatusCode, header};
use axum::middleware::{Next, from_fn_with_state};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use serde_json::{Value, json};
use tokio::sync::broadcast;

use crate::faults::Faults;
use crate::limits::{Gate, Limits, Verdict};
use crate::seed::snowflake;
use crate::world::{Chan, World};

pub mod changes;
pub mod channel;
pub mod control;
pub mod guild;
pub mod interactions;
pub mod shapes;

/// The one token this made-up Discord accepts.
pub const TOKEN: &str = "made-up.token.for-tests";

/// A message written after the world was made.
#[derive(Clone)]
pub struct Added {
    pub id: u64,
    pub value: Value,
}

struct Inner {
    world: World,
    gate: Gate,
    faults: Faults,
    base: String,
    added: Mutex<HashMap<u64, Vec<Added>>>,
    deleted: Mutex<HashSet<u64>>,
    numbers: Mutex<HashSet<u64>>,
    /// The second it is, or 0 for the real one.
    second: AtomicU64,
    /// Requests answered, by route, and files served.
    asked: Mutex<HashMap<String, u64>>,
    files: AtomicU64,
    owner: AtomicU64,
    removed: AtomicBool,
    changes: Mutex<changes::Changes>,
    /// Commands the bot registered and answers it gave to them.
    commands: Mutex<Vec<Value>>,
    answers: Mutex<HashMap<u64, Value>>,
    pub events: broadcast::Sender<(&'static str, Value)>,
}

#[derive(Clone)]
pub struct Fake(Arc<Inner>);

impl Fake {
    /// `base` is the address it answers on; `link_seconds` how long file links live.
    pub fn new(world: World, limits: Limits, base: &str, link_seconds: u64) -> Self {
        Self(Arc::new(Inner {
            owner: AtomicU64::new(world.people.id(0)),
            removed: AtomicBool::new(false),
            changes: Mutex::default(),
            commands: Mutex::default(),
            answers: Mutex::default(),
            world,
            gate: Gate::new(limits),
            faults: Faults::default(),
            base: format!("{base}|{link_seconds}"),
            added: Mutex::default(),
            deleted: Mutex::default(),
            numbers: Mutex::default(),
            second: AtomicU64::new(0),
            asked: Mutex::default(),
            files: AtomicU64::new(0),
            events: broadcast::channel(1024).0,
        }))
    }

    pub fn world(&self) -> &World {
        &self.0.world
    }

    /// Stops the clock that new channels and messages get their numbers from.
    pub fn stop_clock(&self, second: u64) {
        self.0.second.store(second, Relaxed);
    }

    fn now_ms(&self) -> u64 {
        let second = match self.0.second.load(Relaxed) {
            0 => crate::cdn::now_secs(),
            second => second,
        };
        second * 1000
    }

    /// Discord gives a number once in all, whatever it is for.
    fn new_number(&self, ms: u64) -> u64 {
        let mut numbers = self.0.numbers.lock().expect("no panic holds this");
        let number = snowflake(ms, numbers.len() as u64);
        assert!(numbers.insert(number), "{number} was given before");
        number
    }

    /// The bot's token that works now.
    pub fn token(&self) -> String {
        let new = self.faults().read(|plan| plan.new_token.clone());
        new.unwrap_or_else(|| TOKEN.to_owned())
    }

    pub fn faults(&self) -> &Faults {
        &self.0.faults
    }

    pub fn base(&self) -> &str {
        &self.0.base
    }

    pub fn events(&self) -> broadcast::Receiver<(&'static str, Value)> {
        self.0.events.subscribe()
    }

    /// How many bots listen on the gateway right now.
    pub fn sessions(&self) -> usize {
        self.0.events.receiver_count()
    }

    pub fn count_file(&self) {
        self.0.files.fetch_add(1, Relaxed);
    }

    pub fn files_served(&self) -> u64 {
        self.0.files.load(Relaxed)
    }

    /// How often a route was asked, by its shape (`channels/messages`).
    pub fn asked(&self) -> HashMap<String, u64> {
        self.0.asked.lock().expect("no panic holds this").clone()
    }

    pub fn is_deleted(&self, id: u64) -> bool {
        self.0
            .deleted
            .lock()
            .expect("no panic holds this")
            .contains(&id)
    }

    /// Deletes a message while somebody is reading.
    pub fn delete(&self, channel: u64, id: u64) {
        self.0
            .deleted
            .lock()
            .expect("no panic holds this")
            .insert(id);
        let gone = json!({ "id": id.to_string(), "channel_id": channel.to_string(),
            "guild_id": self.world().guild.to_string() });
        let _ = self.0.events.send(("MESSAGE_DELETE", gone));
    }

    /// Changes a message that was written since the world was made.
    pub fn edit(&self, channel: u64, id: u64, content: &str) {
        let mut added = self.0.added.lock().expect("no panic holds this");
        let mut list = added.entry(channel).or_default().iter_mut();
        let message = list.find(|a| a.id == id).expect("only added ones");
        message.value["content"] = json!(content);
        message.value["edited_timestamp"] = json!(crate::seed::iso(crate::cdn::now_secs() * 1000));
    }

    /// Writes a message now, as person `who`.
    pub fn say(&self, channel: u64, who: u64, content: &str) -> u64 {
        self.say_as(None, (channel, who), content)
    }

    /// Forwards a message of any channel into `channel`, with what it says.
    pub fn forward(&self, (channel, who): (u64, u64), of: (u64, u64), content: &str) -> u64 {
        let id = self.say_as(None, (channel, who), "");
        let mut added = self.0.added.lock().expect("no panic holds this");
        let mut list = added.entry(channel).or_default().iter_mut();
        let message = list.find(|a| a.id == id).expect("just added");
        message.value["flags"] = json!(1 << 14);
        message.value["message_reference"] =
            json!({ "type": 1, "channel_id": of.0.to_string(), "message_id": of.1.to_string() });
        message.value["message_snapshots"] = json!([{ "message": {
            "type": 0, "content": content, "embeds": [], "attachments": [], "components": [],
            "timestamp": crate::seed::iso(crate::seed::ms_of(of.1)), "edited_timestamp": null,
            "flags": 0, "mentions": [], "mention_roles": [],
        } }]);
        id
    }

    /// The first message of a forum post has the number of its thread.
    pub fn say_as(&self, id: Option<u64>, (channel, who): (u64, u64), content: &str) -> u64 {
        let mut added = self.0.added.lock().expect("no panic holds this");
        let list = added.entry(channel).or_default();
        let ms = self.now_ms() + list.len() as u64;
        let id = id.unwrap_or_else(|| self.new_number(ms));
        let value = json!({
            "id": id.to_string(), "channel_id": channel.to_string(), "type": 0,
            "author": self.world().people.user(who), "content": content,
            "timestamp": crate::seed::iso(ms), "edited_timestamp": null, "tts": false,
            "mention_everyone": false, "mentions": [], "mention_roles": [], "attachments": [],
            "embeds": [], "components": [], "pinned": false, "flags": 0,
        });
        list.push(Added {
            id,
            value: value.clone(),
        });
        let _ = self.0.events.send(("MESSAGE_CREATE", value));
        id
    }

    pub fn added(&self, channel: u64) -> Vec<Added> {
        let added = self.0.added.lock().expect("no panic holds this");
        added.get(&channel).cloned().unwrap_or_default()
    }

    /// Every id a reader can see in a channel now, oldest first.
    pub fn visible(&self, chan: &Chan) -> Vec<u64> {
        let mut ids: Vec<u64> = self.world().ids(chan).collect();
        ids.extend(self.added(chan.id).iter().map(|a| a.id));
        ids.retain(|id| !self.is_deleted(*id));
        ids
    }
}

pub fn error(status: StatusCode, code: u32, message: &str) -> Response {
    (
        status,
        axum::Json(json!({ "message": message, "code": code })),
    )
        .into_response()
}

pub fn router(fake: Fake) -> Router {
    let api = Router::new()
        .route("/users/@me", get(guild::me))
        .route("/applications/@me", get(guild::application))
        .route("/gateway/bot", get(guild::gateway))
        .route("/applications/{app}/commands", post(interactions::register))
        .route(
            "/applications/{app}/guilds/{guild}/commands",
            post(interactions::register),
        )
        .route(
            "/interactions/{id}/{token}/callback",
            post(interactions::answer),
        )
        .route("/guilds/{guild}", get(guild::guild))
        .route("/guilds/{guild}/channels", get(guild::channels))
        .route("/guilds/{guild}/members", get(guild::members))
        .route("/guilds/{guild}/members/{user}", get(guild::member))
        .route("/guilds/{guild}/bans", get(guild::bans))
        .route("/guilds/{guild}/threads/active", get(guild::active_threads))
        .route("/guilds/{guild}/messages/search", get(channel::search))
        .route("/guilds/{guild}/{list}", get(guild::other_list))
        .route(
            "/channels/{channel}/threads/archived/{which}",
            get(guild::archived_threads),
        )
        .route(
            "/channels/{channel}/messages",
            get(channel::messages).post(channel::say),
        )
        .route("/channels/{channel}/messages/pins", get(channel::pins))
        .route(
            "/channels/{thread}/thread-members",
            get(guild::thread_members),
        )
        .route(
            "/channels/{channel}/messages/{message}",
            get(channel::message).delete(channel::delete),
        )
        .route(
            "/channels/{channel}/messages/{message}/reactions/{emoji}",
            get(channel::reactors),
        )
        .layer(from_fn_with_state(fake.clone(), guarded));
    Router::new()
        .nest("/api/v10", api)
        .route("/gateway/", get(crate::gateway::connect))
        .route("/_faults", post(control::faults))
        .route("/_asked", get(control::asked))
        .route("/_agree", post(control::agree))
        .route("/_go_on", post(control::go_on))
        .route("/_channel/{channel}", get(control::whose))
        .route("/_answer_nothing", post(control::answer_nothing))
        .route("/_now", get(control::everything))
        .route("/_now/{channel}/messages", get(channel::messages))
        .route("/_now/{channel}/pins", get(channel::pins))
        .route(
            "/cdn/attachments/{channel}/{id}/{filename}",
            get(crate::cdn::attachment),
        )
        .route("/cdn/{kind}/{name}", get(crate::cdn::picture))
        .route("/cdn/{kind}/{id}/{hash}", get(crate::cdn::picture_of))
        .with_state(fake)
}

/// Channel and server ids name a bucket; every other id only its place.
fn route_of(path: &str) -> String {
    let parts: Vec<&str> = path
        .trim_start_matches("/api/v10")
        .trim_matches('/')
        .split('/')
        .collect();
    let mut route = String::new();
    for (at, part) in parts.iter().enumerate() {
        if part.parse::<u64>().is_ok() && at != 1 {
            route.push_str("/x");
        } else {
            route.push('/');
            route.push_str(part);
        }
    }
    route
}

async fn guarded(State(fake): State<Fake>, request: Request, next: Next) -> Response {
    let route = route_of(request.uri().path());
    let shape: Vec<&str> = route
        .split('/')
        .filter(|p| p.parse::<u64>().is_err() && !p.is_empty())
        .collect();
    *fake
        .0
        .asked
        .lock()
        .expect("no panic holds this")
        .entry(shape.join("/"))
        .or_default() += 1;
    let (latency, revoked) = fake
        .faults()
        .read(|plan| (plan.latency_ms, plan.token_revoked));
    let token = fake.token();
    if latency > 0 {
        tokio::time::sleep(Duration::from_millis(latency)).await;
    }
    let sent = request
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok());
    if revoked || sent != Some(&format!("Bot {token}")) {
        return error(StatusCode::UNAUTHORIZED, 0, "401: Unauthorized");
    }
    let limits = match fake.0.gate.take(&route) {
        Verdict::Refuse(answer) => return *answer,
        Verdict::Pass(headers) => headers,
    };
    if let Some(failure) = fake.faults().next_failure() {
        return failure;
    }
    let mut answer = next.run(request).await;
    answer.headers_mut().extend(limits);
    answer
}

/// Serves on a free port of this machine and returns the address and the fake.
pub async fn serve(
    world: World,
    limits: Limits,
    link_seconds: u64,
) -> std::io::Result<(String, Fake)> {
    serve_on(world, limits, link_seconds, 0).await
}

pub async fn serve_on(
    world: World,
    limits: Limits,
    link_seconds: u64,
    port: u16,
) -> std::io::Result<(String, Fake)> {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await?;
    let base = format!("http://{}", listener.local_addr()?);
    let fake = Fake::new(world, limits, &base, link_seconds);
    let app = router(fake.clone());
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    Ok((base, fake))
}
