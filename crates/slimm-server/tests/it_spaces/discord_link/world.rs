// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space and a made-up Discord server that are linked, and hands on both sides.

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::{Fake, Limits, Overwrite, Spec, World, serve};
use slimm_server::discord::import::{Imports, Options, SourceConfig};
use slimm_server::discord::link::{Links, Status};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::RateLimiter;
use uuid::Uuid;

use crate::discord_import::world::{SPACE, Side};
use crate::support::app::call_as;

pub const PATIENCE: Duration = Duration::from_secs(20);
/// The second look only goes on while nothing else is to do.
const LONG_PATIENCE: Duration = Duration::from_secs(90);

/// Everything that is on its way. What waits for somebody to look is not.
const WAITING: &str = "SELECT
    (SELECT COUNT(*) FROM discord_link_outbox WHERE why IS NULL AND not_before < 9000000000000000000)
  + (SELECT COUNT(*) FROM discord_link_notes WHERE is_gone = 0 OR is_free = 1
        OR NOT EXISTS (SELECT 1 FROM discord_links WHERE held_in = 1))
  + (SELECT COUNT(*) FROM discord_link_channels WHERE behind_to IS NOT NULL)";
const NOT_SWEPT: &str =
    "SELECT COUNT(*) FROM discord_link_channels WHERE is_swept = 0 AND snowflake IS NOT NULL";

pub struct Linked {
    pub side: Side,
}

pub struct Member {
    pub id: UserId,
    pub token: String,
}

pub fn small() -> Spec {
    Spec {
        messages: 400,
        people: 40,
        files: false,
        ..Spec::default()
    }
}

/// Asks until the answer is something, and says what for when it never is.
pub async fn until<T>(what: &str, ask: impl AsyncFnMut() -> Option<T>) -> T {
    until_within(PATIENCE, what, ask).await
}

async fn until_within<T>(most: Duration, what: &str, mut ask: impl AsyncFnMut() -> Option<T>) -> T {
    let began = Instant::now();
    loop {
        if let Some(found) = ask().await {
            return found;
        }
        assert!(began.elapsed() < most, "still waiting for: {what}");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

impl Linked {
    pub async fn copied(prefix: &str, spec: Spec) -> Self {
        let limits = Limits {
            off: true,
            ..Limits::default()
        };
        Self::copied_with(prefix, spec, limits).await
    }

    pub async fn copied_with(prefix: &str, spec: Spec, limits: Limits) -> Self {
        let options = Options {
            identity: false,
            avatars: false,
            ..Options::default()
        };
        Self::copied_as(prefix, (spec, limits), options).await
    }

    pub async fn copied_as(prefix: &str, (spec, limits): (Spec, Limits), options: Options) -> Self {
        if std::env::var_os("LINK_LOG").is_some() {
            let log = tracing_subscriber::fmt()
                .with_test_writer()
                .with_ansi(false);
            log.with_env_filter("slimm_server::discord=debug,slimm_discord_reader=debug,warn")
                .try_init()
                .ok();
        }
        let discord = serve(World::new(spec), limits, 3600).await.unwrap();
        let side = Side::beside(prefix, discord).await;
        side.with_keeper().await;
        side.copy(options).await;
        Self { side }
    }

    pub async fn new(prefix: &str) -> Self {
        let linked = Self::copied(prefix, small()).await;
        linked.begin().await;
        linked
    }

    /// A copied Space whose sync, once it begins, carries what the app offers.
    pub async fn for_answers(prefix: &str) -> Self {
        let mut linked = Self::copied(prefix, small()).await;
        linked.reach(SourceConfig {
            carries_all: false,
            ..linked.side.config.clone()
        });
        linked
    }

    /// Another way to reach Discord, for a link that did not begin yet, and after a restart too.
    pub fn reach(&mut self, config: SourceConfig) {
        self.side.state.discord_links = Links::beside(&Imports::with(config.clone()));
        self.side.config = config;
    }

    /// Discord forgets the session, so every channel is compared again down to its first message.
    pub async fn compared_again(&self) {
        let asked = || self.fake().asked().get("guilds/channels").copied();
        let before = asked();
        self.fake().log().cut(true);
        until("what was missed to be read", async || {
            (asked() != before).then_some(())
        })
        .await;
        self.settled().await;
        self.swept().await;
        self.settled().await;
    }

    /// Every channel was looked at a second time since the last gap.
    pub async fn swept(&self) {
        until_within(LONG_PATIENCE, "the second look", async || {
            (self.side.count(NOT_SWEPT).await == 0).then_some(())
        })
        .await;
    }

    /// Everything Discord said so far is applied once this is here.
    pub async fn heard(&self, channel: u64) {
        let last = self.fake().say(channel, 5, "and on it goes");
        self.until_words(self.copy_of(last).await, Some("and on it goes"))
            .await;
    }

    /// Which way a channel is carried: both, in, out or off.
    pub async fn set_mode(&self, channel: u64, mode: &str) {
        let id = ChannelId(self.here(channel).await);
        let state = &self.side.state;
        assert!(self.links().set_mode(state, id, mode).await.unwrap());
    }

    /// Whether everybody may see a channel here.
    pub async fn show_here(&self, keeper: &Member, (channel, is_shown): (Uuid, bool)) {
        let everyone: Uuid = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
            .fetch_one(&self.side.pool)
            .await
            .unwrap();
        let view = Permissions::VIEW_CHANNEL.bits();
        let (allow, deny) = if is_shown { (view, 0) } else { (0, view) };
        let path = format!("/channels/{channel}/overwrites/role/{everyone}");
        let body = json!({ "allow": allow, "deny": deny });
        let (status, answer) = self.ask(keeper, ("PUT", &path), body).await;
        assert!(status.is_success(), "{path}: {status} {answer}");
    }

    /// Whether everybody may see a channel there.
    pub fn show_there(&self, channel: u64, is_shown: bool) {
        let hidden = Overwrite {
            target: self.fake().world().guild,
            is_person: false,
            allow: 0,
            deny: 1 << 10,
        };
        let rules: &[Overwrite] = if is_shown { &[] } else { &[hidden] };
        self.fake().set_rules(channel, rules);
        self.fake().announce_channel(channel);
    }

    /// Why nothing comes from Discord in a channel, and why nothing goes there.
    pub async fn closed(&self, channel: Uuid) -> (Option<String>, Option<String>) {
        let found = until("a linked channel", async || {
            let mut all = self.status().await.channels.into_iter();
            all.find(|one| one.id.0 == channel)
        })
        .await;
        (found.closed_in, found.closed_out)
    }

    /// Waits until the way there is closed, or open again.
    pub async fn until_way_out(&self, channel: Uuid, is_open: bool) {
        until("the way there to change", async || {
            (self.closed(channel).await.1.is_none() == is_open).then_some(())
        })
        .await;
    }

    /// Whether whoever runs the Space hears of this now.
    pub async fn is_alerted(&self, subject: &str) -> bool {
        sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM admin_alerts WHERE subject = ? AND resolved_at IS NULL)",
        )
        .bind(subject)
        .fetch_one(&self.side.pool)
        .await
        .unwrap()
    }

    /// The words of everything that was said in a channel there since the link began.
    pub fn words_there(&self, channel: u64) -> Vec<String> {
        let all = self.new_there(channel).into_iter();
        let words = all.map(|message| message["content"].as_str().unwrap_or("").to_owned());
        words.collect()
    }

    pub fn fake(&self) -> &Fake {
        &self.side.fake
    }

    pub fn links(&self) -> &Links {
        &self.side.state.discord_links
    }

    /// The number of a channel by its name there.
    pub fn channel(&self, name: &str) -> u64 {
        let all = &self.fake().world().channels;
        all.iter().find(|c| c.name == name).unwrap().id
    }

    pub async fn agree(&self) {
        let begun = self
            .links()
            .begin(&self.side.state, self.side.admin, TOKEN, SPACE)
            .await
            .unwrap();
        let (code, _) = begun.code.unwrap();
        let owner = self.fake().owner();
        let answer = self.side.command(owner, &code).await;
        let button = &answer["data"]["components"][0]["components"][0]["custom_id"];
        self.fake()
            .press(owner, button.as_str().unwrap())
            .await
            .unwrap();
        if self.side.config.carries_all {
            self.until_state("ready").await;
        }
    }

    pub async fn begin(&self) {
        self.agree().await;
        // What the app offers begins by itself once the owner agreed.
        if self.side.config.carries_all {
            self.links().start(&self.side.state).await.unwrap();
        }
        self.until_live().await;
    }

    pub async fn status(&self) -> Status {
        let status = self.links().status(&self.side.state).await.unwrap();
        status.unwrap()
    }

    pub async fn until_state(&self, state: &str) -> Status {
        until(state, async || {
            Some(self.status().await).filter(|status| status.state == state)
        })
        .await
    }

    pub async fn until_live(&self) {
        until("a live link", async || {
            self.status().await.is_live.then_some(())
        })
        .await;
    }

    /// The process dies and another one starts.
    pub async fn restart(&mut self) {
        self.links().halt().await;
        self.side.restarted().await;
        slimm_server::discord::link::spawn_resume(self.side.state.clone());
    }

    /// Somebody signed in; with a Discord number they linked that account.
    pub async fn member(&self, name: &str, discord: Option<u64>) -> Member {
        let store = &self.side.state.store;
        let id = match discord {
            Some(number) => {
                let id = crate::discord_import::world::linked(&self.side, name, number).await;
                let state = &self.side.state;
                let there = number.to_string();
                slimm_server::discord::import::claimed(state, id, &there)
                    .await
                    .unwrap();
                id
            }
            None => store.create_user(name, name).await.unwrap().id,
        };
        let token = store.open_session(id, "cli").await.unwrap().access_token;
        Member { id, token }
    }

    /// The administrator who owns the Space.
    pub async fn keeper(&self) -> Member {
        let store = &self.side.state.store;
        let id = self.side.admin;
        let token = store.open_session(id, "cli").await.unwrap().access_token;
        Member { id, token }
    }

    pub async fn ask(
        &self,
        who: &Member,
        (method, path): (&str, &str),
        body: Value,
    ) -> (StatusCode, Value) {
        // A test is faster than any member may be, so each request has a budget of its own.
        let mut state = self.side.state.clone();
        state.limiter = RateLimiter::new();
        let app = slimm_server::http::router(state);
        let body = (!body.is_null()).then_some(body);
        call_as(&app, method, path, &who.token, body).await
    }

    /// The channel here that belongs to one there.
    pub async fn here(&self, channel: u64) -> Uuid {
        self.side.id(Kind::Channel, channel).await
    }

    pub async fn say_in(&self, who: &Member, channel: Uuid, parts: Value) -> Uuid {
        let id = Uuid::now_v7();
        let mut body = json!({ "id": id, "content": "" });
        for (name, part) in parts.as_object().unwrap() {
            body[name] = part.clone();
        }
        let path = format!("/channels/{channel}/messages");
        let (status, answer) = self.ask(who, ("POST", &path), body).await;
        assert!(status.is_success(), "{path}: {status} {answer}");
        id
    }

    pub async fn say(&self, who: &Member, channel: u64, text: &str) -> Uuid {
        let here = self.here(channel).await;
        self.say_in(who, here, json!({ "content": text })).await
    }

    pub async fn rewrite(&self, who: &Member, (channel, id): (u64, Uuid), text: &str) {
        let path = format!("/channels/{}/messages/{id}", self.here(channel).await);
        let (status, answer) = self
            .ask(who, ("PATCH", &path), json!({ "content": text }))
            .await;
        assert!(status.is_success(), "{path}: {status} {answer}");
    }

    pub async fn delete(&self, who: &Member, (channel, id): (u64, Uuid)) {
        let path = format!("/channels/{}/messages/{id}", self.here(channel).await);
        let (status, answer) = self.ask(who, ("DELETE", &path), Value::Null).await;
        assert!(status.is_success(), "{path}: {status} {answer}");
    }

    pub async fn react(&self, who: &Member, id: Uuid, emoji: &str, is_on: bool) {
        let emoji: String = emoji.bytes().map(|b| format!("%{b:02X}")).collect();
        let path = format!("/messages/{id}/reactions/{emoji}");
        let method = if is_on { "PUT" } else { "DELETE" };
        let (status, answer) = self.ask(who, (method, &path), Value::Null).await;
        assert!(status.is_success(), "{path}: {status} {answer}");
    }

    pub async fn pin(&self, who: &Member, (channel, id): (u64, Uuid), is_on: bool) {
        let path = format!("/channels/{}/messages/{id}/pin", self.here(channel).await);
        let method = if is_on { "PUT" } else { "DELETE" };
        let (status, answer) = self.ask(who, (method, &path), Value::Null).await;
        assert!(status.is_success(), "{path}: {status} {answer}");
    }

    /// The words of a message here; `None` when it is deleted or was never there.
    pub async fn words(&self, id: Uuid) -> Option<String> {
        sqlx::query_scalar("SELECT content FROM messages WHERE id = ? AND deleted_at IS NULL")
            .bind(id)
            .fetch_optional(&self.side.pool)
            .await
            .unwrap()
    }

    /// The message here for one there.
    pub async fn copy_of(&self, there: u64) -> Uuid {
        self.side.id(Kind::Message, there).await
    }

    /// Messages a channel there got since the made-up world began.
    pub fn new_there(&self, channel: u64) -> Vec<Value> {
        let all = self.fake().added(channel).into_iter();
        all.filter_map(|added| self.fake().message(channel, added.id))
            .filter(|message| !self.fake().is_deleted(number(message)))
            .collect()
    }

    /// Waits for a message there with these words.
    pub async fn there(&self, channel: u64, text: &str) -> Value {
        until(&format!("{text:?} on Discord"), async || {
            let all = self.new_there(channel).into_iter();
            all.into_iter().find(|message| message["content"] == text)
        })
        .await
    }

    pub async fn until_words(&self, id: Uuid, text: Option<&str>) {
        until(&format!("{text:?} here"), async || {
            (self.words(id).await.as_deref() == text).then_some(())
        })
        .await;
    }

    /// Nothing is on its way any more, in either direction.
    pub async fn settled(&self) {
        let mut quiet = 0;
        until("quiet", async || {
            quiet = match self.side.count(WAITING).await {
                0 if self.status().await.is_live => quiet + 1,
                _ => 0,
            };
            (quiet > 30).then_some(())
        })
        .await;
    }
}

pub fn number(message: &Value) -> u64 {
    message["id"].as_str().unwrap().parse().unwrap()
}
