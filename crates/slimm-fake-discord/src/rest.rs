// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The HTTP side: who may ask, the limits, and the routes the importer uses.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Request, State};
use axum::http::{Method, StatusCode, header};
use axum::middleware::{Next, from_fn_with_state};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use serde_json::{Value, json};

use crate::faults::Faults;
use crate::host::{self, Host};
use crate::limits::{Gate, Limits, Verdict};
use crate::sessions::Log;
use crate::world::{Chan, World};

pub mod changes;
pub mod channel;
pub mod control;
pub mod guild;
pub mod interactions;
pub mod live;
mod people;
mod places;
pub mod shapes;
pub mod webhooks;
pub mod writes;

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
    /// Everything that happened, for the gateway.
    events: Log,
    live: Mutex<live::Live>,
    host: Host,
}

#[derive(Clone)]
pub struct Fake(Arc<Inner>);

/// Discord writes ids as text.
fn is_id(value: &Value, id: u64) -> bool {
    value.as_str().and_then(|text| text.parse().ok()) == Some(id)
}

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
            second: AtomicU64::new(0),
            asked: Mutex::default(),
            files: AtomicU64::new(0),
            events: Log::default(),
            live: Mutex::default(),
            host: Host::default(),
        }))
    }

    pub fn world(&self) -> &World {
        &self.0.world
    }

    /// Stops the clock that new channels and messages get their numbers from.
    pub fn stop_clock(&self, second: u64) {
        self.0.second.store(second, Relaxed);
    }

    /// The time a stopped clock shows, in milliseconds.
    fn stopped_ms(&self) -> Option<u64> {
        let second = self.0.second.load(Relaxed);
        (second > 0).then_some(second * 1000)
    }

    pub fn host(&self) -> &Host {
        &self.0.host
    }

    /// The bot's token that works now, or the key of the one Space at a gate.
    pub fn token(&self) -> String {
        if let Some(key) = self.gate_key() {
            return key;
        }
        let new = self.faults().read(|plan| plan.new_token.clone());
        new.unwrap_or_else(|| TOKEN.to_owned())
    }

    pub fn faults(&self) -> &Faults {
        &self.0.faults
    }

    pub fn base(&self) -> &str {
        &self.0.base
    }

    pub fn log(&self) -> &Log {
        &self.0.events
    }

    /// How many bots listen on the gateway right now.
    pub fn sessions(&self) -> usize {
        self.0.events.lines()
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
        self.0.events.send(("MESSAGE_DELETE", gone));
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
        let id = id.unwrap_or_else(|| self.new_id());
        let ms = crate::seed::ms_of(id);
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
        self.tell("MESSAGE_CREATE", value);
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
        .route(
            "/guilds/{guild}/channels",
            get(guild::channels).post(places::create),
        )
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
        .route(
            "/attachments/refresh-urls",
            post(crate::cdn::fresh_addresses),
        )
        .route("/hosted/sync", get(host::stands))
        .route("/hosted/sync/people", put(host::people))
        .merge(live_routes())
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
        .route(
            "/media/attachments/{channel}/{id}/{filename}",
            get(crate::cdn::attachment),
        )
        .route("/cdn/{kind}/{name}", get(crate::cdn::picture))
        .route("/cdn/{kind}/{id}/{hash}", get(crate::cdn::picture_of))
        .route(
            "/cdn/guilds/{guild}/users/{user}/avatars/{hash}",
            get(crate::cdn::member_picture),
        )
        .route("/media/stickers/{name}", get(crate::cdn::gif_sticker))
        .with_state(fake)
}

/// Everything that changes the server.
fn live_routes() -> Router<Fake> {
    Router::new()
        .route(
            "/channels/{channel}/messages/{message}/reactions/{emoji}/@me",
            put(writes::react).delete(writes::unreact),
        )
        .route(
            "/channels/{channel}/messages/pins/{message}",
            put(writes::pin).delete(writes::unpin),
        )
        .route(
            "/channels/{channel}/messages/{message}/threads",
            post(writes::thread_on),
        )
        .route("/channels/{channel}/threads", post(writes::thread))
        .route(
            "/channels/{channel}",
            axum::routing::patch(places::change).delete(places::remove),
        )
        .route(
            "/channels/{channel}/webhooks",
            get(webhooks::of_channel).post(webhooks::create),
        )
        .route("/guilds/{guild}/webhooks", get(webhooks::of_guild))
        .route(
            "/webhooks/{id}/{token}",
            get(webhooks::look)
                .post(webhooks::execute)
                .delete(webhooks::remove),
        )
        .route(
            "/webhooks/{id}/{token}/messages/{message}",
            get(webhooks::read)
                .patch(webhooks::edit)
                .delete(webhooks::delete),
        )
        .layer(DefaultBodyLimit::max(64 << 20))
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
        let is_secret = at == 2 && parts[0] == "webhooks" || at == 5 && parts[4] == "reactions";
        if is_secret || part.parse::<u64>().is_ok() && at != 1 {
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
    let (latency, travel, revoked) = fake
        .faults()
        .read(|plan| (plan.latency_ms, plan.answer_ms, plan.token_revoked));
    if latency > 0 {
        tokio::time::sleep(Duration::from_millis(latency)).await;
    }
    let sent = request
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok());
    // The address of a webhook is its key, but a gate wants its own with it.
    let is_open = route.starts_with("/webhooks/") && fake.gate_key().is_none();
    if (revoked || sent != Some(&format!("Bot {}", fake.token()))) && !is_open {
        return error(StatusCode::UNAUTHORIZED, 0, "401: Unauthorized");
    }
    if fake.is_refused_here(request.method(), &route) {
        return error(StatusCode::FORBIDDEN, 50013, "not through this gate");
    }
    let is_write = request.method() != Method::GET;
    let limited = match is_write {
        true => format!("{} {route}", request.method()),
        false => route,
    };
    let limits = match fake.0.gate.take(&limited) {
        Verdict::Refuse(answer) => return *answer,
        Verdict::Pass(headers) => headers,
    };
    if let Some(failure) = fake.faults().next_failure() {
        return failure;
    }
    let mut answer = next.run(request).await;
    if travel > 0 {
        tokio::time::sleep(Duration::from_millis(travel)).await;
    }
    if is_write && fake.faults().loses_answer() {
        return error(StatusCode::BAD_GATEWAY, 0, "502: Bad Gateway");
    }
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
