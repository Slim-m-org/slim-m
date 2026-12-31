// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sync with the bot of whoever hosts the Space: it hears through the host's gate and follows
//! the host's word.

use std::sync::{Arc, Mutex};

use axum::Router;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::discord::import::Imports;
use slimm_server::discord::link::Links;
use tower::ServiceExt;

use super::world::{Linked, Member, small, until};
use crate::support::app::{json_body_or_null, request};

const FIXTURE: &str = include_str!("../../fixtures/host_line.json");
/// Both sides test against this one, made from the data key of the fixture.
const KEY: &str = "sy1.chess.aH0fi8rFHExN-tfTk7iVyS9SPFfGzJqL9ra-AIUmrK4";
const TOLD: &str = "/hosted/sync";
const LINK: &str = "/discord-link";
const PAGE: &str = "https://start.example/agree#word=made-up-word";

fn word(name: &str) -> String {
    let examples: Value = serde_json::from_str(FIXTURE).unwrap();
    examples["key"][name].as_str().unwrap().to_owned()
}

fn data_key() -> DataKey {
    DataKey::from_bytes(std::array::from_fn(|at| at as u8))
}

#[derive(Default)]
struct Told {
    asked: Vec<(String, Value)>,
    /// What it refuses everything with.
    refuses: Option<(StatusCode, &'static str)>,
}

/// Whoever hosts this Space, on the other end of the line.
#[derive(Clone, Default)]
struct MadeUpHost(Arc<Mutex<Told>>);

impl MadeUpHost {
    async fn serve(&self) -> String {
        let app = Router::new()
            .route("/line/{what}", post(answer))
            .with_state(self.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let at = format!("http://{}/line", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await });
        at
    }

    fn refuses(&self, with: Option<(StatusCode, &'static str)>) {
        self.0.lock().unwrap().refuses = with;
    }

    /// What was asked about the sync itself, one word each.
    fn acts(&self) -> Vec<String> {
        let told = self.0.lock().unwrap();
        let about = told.asked.iter().filter(|(what, _)| what == "sync");
        let acts = about.map(|(_, body)| body["act"].as_str().unwrap().to_owned());
        acts.collect()
    }
}

async fn answer(
    State(host): State<MadeUpHost>,
    Path(what): Path<String>,
    headers: HeaderMap,
    body: axum::Json<Value>,
) -> (StatusCode, String) {
    let shown = headers["authorization"].to_str().unwrap();
    if shown != format!("Bearer {}", word("from_space")) {
        return (StatusCode::UNAUTHORIZED, String::new());
    }
    let mut told = host.0.lock().unwrap();
    told.asked.push((what.clone(), body.0));
    if let Some((status, code)) = told.refuses {
        return (status, json!({ "code": code }).to_string());
    }
    let mut state: Value = serde_json::from_str(FIXTURE).unwrap();
    let mut state = state["states"]["nothing"].take();
    let page = json!({ "url": PAGE, "until": 4_102_444_800_000_i64 });
    state["sync"] = json!({ "is_offered": true, "state": "asked", "ask": page });
    match what.as_str() {
        "trip" => (
            StatusCode::OK,
            json!({ "url": PAGE, "seconds": 600 }).to_string(),
        ),
        _ => (StatusCode::OK, state.to_string()),
    }
}

async fn tell(link: &Linked, shown: &str, body: Value) -> (StatusCode, Value) {
    let app = slimm_server::http::router(link.side.state.clone());
    let mut asked = request("POST", TOLD, None, Some(body));
    let shown = shown.parse().unwrap();
    asked.headers_mut().insert("slimm-host", shown);
    let answer = app.oneshot(asked).await.unwrap();
    (answer.status(), json_body_or_null(answer).await)
}

/// A Space with a copy, whose host offers to keep it in step.
struct Hosted {
    link: Linked,
    host: MadeUpHost,
    keeper: Member,
    config: Config,
}

impl Hosted {
    async fn new(prefix: &str) -> Self {
        let mut link = Linked::copied(prefix, small()).await;
        link.side.config.carries_all = false;
        let host = MadeUpHost::default();
        let config = Config {
            host_line_url: Some(host.serve().await),
            move_gate_url: Some(link.side.config.api.clone()),
            move_gate_key: Some("mv1.chess.anything".into()),
            ..Config::default()
        };
        // From here on whoever shows the bot's own token is nobody.
        link.fake().be_the_gate(KEY);
        let keeper = link.keeper().await;
        let mut hosted = Self {
            link,
            host,
            keeper,
            config,
        };
        hosted.reach_the_gate();
        hosted
    }

    fn reach_the_gate(&mut self) {
        let imports = Imports::with(self.link.side.config.clone());
        let links = Links::of(&imports, &self.config, &data_key()).unwrap();
        self.link.side.state.discord_links = links;
    }

    /// One that runs.
    async fn running(prefix: &str) -> Self {
        let hosted = Self::new(prefix).await;
        hosted.is_on().await;
        hosted.link.until_live().await;
        hosted
    }

    /// The process ends and another one starts.
    async fn restart(&mut self) {
        self.link.links().halt().await;
        self.link.side.restarted().await;
        self.reach_the_gate();
        slimm_server::discord::link::spawn_resume(self.link.side.state.clone());
    }

    fn stands(&self, state: &str, why: Option<&str>) -> Value {
        let world = self.link.fake().world();
        json!({ "state": state, "guild_id": world.guild.to_string(), "guild_name": "Chess club",
            "owner_id": self.link.fake().owner().to_string(), "agreed_at": 1_798_639_320_000_i64,
            "may_write": true, "why": why, "ends_at": null })
    }

    /// The host says it to this Space, and the gate says the same.
    async fn says(&self, stands: Value) -> (StatusCode, Value) {
        self.link.fake().sync_stands(stands.clone());
        self.post(&word("from_host"), stands).await
    }

    async fn post(&self, shown: &str, body: Value) -> (StatusCode, Value) {
        tell(&self.link, shown, body).await
    }

    async fn is_on(&self) {
        let (status, said) = self.says(self.stands("on", None)).await;
        assert_eq!(status, StatusCode::OK, "{said}");
    }

    async fn ask(&self, method: &str, path: &str, body: Value) -> (StatusCode, Value) {
        self.link.ask(&self.keeper, (method, path), body).await
    }

    async fn until_heard(&self, channel: u64, text: &str) {
        let there = self.link.fake().say(channel, 5, text);
        let here = self.link.copy_of(there).await;
        self.link.until_words(here, Some(text)).await;
    }

    async fn ann(&self) -> (Member, u64) {
        let there = self.link.fake().world().people.id(6);
        (self.link.member("ann", Some(there)).await, there)
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_asks_its_host_and_begins_when_the_host_says_so() {
    let hosted = Hosted::new("hosted-begins").await;
    let (link, fake) = (&hosted.link, hosted.link.fake());
    let (ann, there) = hosted.ann().await;
    let (_, before) = hosted.ask("GET", LINK, Value::Null).await;
    assert_eq!(
        (&before["is_hosted"], &before["link"]),
        (&json!(true), &Value::Null)
    );
    let (status, made) = hosted.ask("POST", LINK, json!({})).await;
    assert_eq!(status, StatusCode::CREATED, "{made}");
    assert_eq!(made["state"], "waiting");
    assert_eq!(made["ask"]["url"], PAGE);
    assert!(made["code"].is_null() && made["invite_url"].is_null());
    let asked = hosted.host.0.lock().unwrap().asked[0].clone();
    let guild = fake.world().guild.to_string();
    assert_eq!(
        (&asked.1["act"], &asked.1["guild"]),
        (&json!("ask"), &json!(guild))
    );
    assert_eq!(asked.1["name"], "Admin");

    // Its owner agreed on the page of the host.
    let (status, said) = hosted.says(hosted.stands("on", None)).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    link.until_live().await;
    let (_, now) = hosted.ask("GET", LINK, Value::Null).await;
    assert_eq!(now["link"]["state"], "running", "{now}");
    assert_eq!(now["link"]["guild_name"], "Chess club");
    let (_, said) = hosted.says(hosted.stands("on", None)).await;
    assert_eq!(said["is_live"], true, "said twice it is said once");

    let general = link.channel("general");
    let question = fake.say(general, 5, "who comes?");
    let question = link.copy_of(question).await;
    link.until_words(question, Some("who comes?")).await;
    let path = format!("/channels/{}/messages", link.here(general).await);
    let answer = json!({ "id": uuid::Uuid::now_v7(), "content": "I do", "reply_to_id": question,
        "to_discord": true });
    let (status, sent) = link.ask(&ann, ("POST", &path), answer).await;
    assert_eq!(status, StatusCode::OK, "{sent}");
    until("the answer to be there", async || {
        let words = link.words_there(general);
        words.iter().any(|said| said.contains("I do")).then_some(())
    })
    .await;
    assert!(
        fake.webhooks()
            .iter()
            .all(|hook| hook.name.starts_with("slim-m"))
    );
    let told = until("the host to know whom to wake for", async || {
        fake.people_told().filter(|people| !people.is_empty())
    })
    .await;
    assert_eq!(told, [there.to_string()]);
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_host_says_how_it_stands() {
    let hosted = Hosted::new("hosted-word").await;
    let on = hosted.stands("on", None);
    for shown in [
        String::new(),
        "made-up".into(),
        word("from_space"),
        KEY.into(),
    ] {
        let (status, _) = hosted.post(&shown, on.clone()).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{shown}");
    }
    let mut other = on.clone();
    other["guild_id"] = json!("12345678901234567");
    let (status, _) = hosted.says(other).await;
    assert_eq!(status, StatusCode::CONFLICT, "another server was copied");
    for stands in ["held", "ended", "none", "a_new_word"] {
        let (status, said) = hosted.says(hosted.stands(stands, None)).await;
        assert_eq!(
            (status, &said["is_live"]),
            (StatusCode::OK, &json!(false)),
            "{stands}"
        );
    }
    let (_, none) = hosted.ask("GET", LINK, Value::Null).await;
    assert_eq!(none["link"], Value::Null);

    let alone = Linked::copied("hosted-nobody", small()).await;
    let (status, _) = tell(&alone, &word("from_host"), on).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rest_and_an_end_of_the_host_are_followed() {
    let hosted = Hosted::running("hosted-rests").await;
    let (link, fake) = (&hosted.link, hosted.link.fake());
    let general = link.channel("general");
    fake.say_sync(hosted.stands("held", Some("payment")));
    let rests = link.until_state("paused").await;
    assert!(
        rests.problem.unwrap().contains("paid for"),
        "it says what it waits for"
    );
    let missed = fake.say(general, 5, "said meanwhile");
    hosted.is_on().await;
    link.until_state("running").await;
    let here = link.copy_of(missed).await;
    link.until_words(here, Some("said meanwhile")).await;

    fake.say_sync(hosted.stands("ended", Some("owner_there")));
    let ended = link.until_state("ended").await;
    assert!(ended.problem.unwrap().contains("owner of the Discord"));
    assert!(
        hosted.host.acts().is_empty(),
        "the host knows it, it said so"
    );
    let (_, after) = hosted.ask("GET", LINK, Value::Null).await;
    assert_eq!(
        (&after["can_reply"], &after["is_hosted"]),
        (&json!(false), &json!(true))
    );
}

/// The host answers before its gate has heard of it, and says that it runs only after that.
#[tokio::test(flavor = "multi_thread")]
async fn it_goes_on_although_the_gate_hears_of_that_later() {
    let hosted = Hosted::running("hosted-goes-on").await;
    let (status, _) = hosted.ask("POST", "/discord-link/pause", Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    hosted
        .link
        .fake()
        .sync_stands(hosted.stands("held", Some("paused")));
    let (status, went_on) = hosted.ask("POST", "/discord-link/start", Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{went_on}");
    assert_eq!(went_on["state"], "running");
    assert_eq!(went_on["live"], false);
    hosted.is_on().await;
    hosted.link.until_live().await;
    assert_eq!(hosted.host.acts(), ["pause", "go_on"]);

    // Without a word of the host it is found out as well.
    hosted.ask("POST", "/discord-link/pause", Value::Null).await;
    let rests = hosted.stands("held", Some("paused"));
    hosted.link.fake().sync_stands(rests);
    hosted.ask("POST", "/discord-link/start", Value::Null).await;
    hosted.link.fake().sync_stands(hosted.stands("on", None));
    hosted.link.until_live().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rest_and_an_end_from_here_reach_the_host_also_later() {
    let mut hosted = Hosted::running("hosted-ends").await;
    let (status, paused) = hosted.ask("POST", "/discord-link/pause", Value::Null).await;
    assert_eq!(
        (status, &paused["state"]),
        (StatusCode::OK, &json!("paused"))
    );
    assert!(paused["problem"].is_null(), "somebody here wanted that");
    assert_eq!(hosted.host.acts(), ["pause"]);
    // It hears of the rest late, and still says that it runs.
    hosted.is_on().await;
    hosted.link.until_state("paused").await;
    let (status, went_on) = hosted.ask("POST", "/discord-link/start", Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{went_on}");
    hosted.link.until_live().await;
    assert_eq!(hosted.host.acts(), ["pause", "pause", "go_on"]);

    hosted
        .host
        .refuses(Some((StatusCode::BAD_GATEWAY, "nobody")));
    let (status, ended) = hosted.ask("DELETE", LINK, Value::Null).await;
    assert_eq!((status, &ended["state"]), (StatusCode::OK, &json!("ended")));
    until("the host to be told of the end", async || {
        (hosted.host.acts().last()? == "end").then_some(())
    })
    .await;
    hosted.restart().await;
    hosted.host.refuses(None);
    let before = hosted.host.acts().len();
    until("the host to hear of the end after all", async || {
        (hosted.host.acts().len() > before).then_some(())
    })
    .await;
    // A word of the host from before that begins nothing again.
    hosted.is_on().await;
    assert_eq!(hosted.link.status().await.state, "ended");
}

#[tokio::test(flavor = "multi_thread")]
async fn only_what_was_missed_is_read_after_a_gap() {
    let hosted = Hosted::running("hosted-missed").await;
    let (link, fake) = (&hosted.link, hosted.link.fake());
    let (general, other) = (link.channel("general"), link.channel("rules"));
    hosted.until_heard(general, "before the gap").await;
    let lists = || {
        fake.asked()
            .get("guilds/channels")
            .copied()
            .unwrap_or_default()
    };
    let reads = |channel: u64| {
        fake.asked()
            .get(&format!("channels/{channel}/messages"))
            .copied()
    };
    let _ = reads(other);
    let before = lists();
    // The gate lost its place on the same line, and says where something was said.
    fake.log().cut(true);
    let missed = fake.say(general, 5, "said in the gap");
    fake.say_missed(Some((&[(general, Some(missed))], false)));
    let here = link.copy_of(missed).await;
    link.until_words(here, Some("said in the gap")).await;
    link.until_live().await;
    assert_eq!(lists(), before, "the server itself was not read again");
    hosted.until_heard(general, "and it goes on").await;

    fake.say_missed(None);
    fake.log().turn_out();
    until("the whole server to be read", async || {
        (lists() > before).then_some(())
    })
    .await;
    hosted.until_heard(general, "after the second one").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_goes_to_sleep_says_what_it_has() {
    let mut hosted = Hosted::running("hosted-sleeps").await;
    let general = hosted.link.channel("general");
    hosted.until_heard(general, "the last word").await;
    let links = hosted.link.links().clone();
    let state = hosted.link.side.state.clone();
    until("nothing to do", async || {
        (!links.keeps_awake(&state).await.unwrap()).then_some(())
    })
    .await;
    let stored = "SELECT session_seq FROM discord_links WHERE state = 'running'";
    let stored = hosted.link.side.count(stored).await as u64;
    links.fall_asleep().await;
    let beats = hosted.link.fake().beats();
    assert_eq!(beats.last(), Some(&Some(stored)), "{beats:?}");

    let missed = hosted.link.fake().say(general, 5, "while it slept");
    hosted.restart().await;
    let here = hosted.link.copy_of(missed).await;
    hosted.link.until_words(here, Some("while it slept")).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_bot_that_may_not_write_brings_and_sends_nothing() {
    let hosted = Hosted::new("hosted-reads").await;
    let (ann, _) = hosted.ann().await;
    let link = &hosted.link;
    let general = link.here(link.channel("general")).await;
    let sync_of = async || {
        let (_, all) = link.ask(&ann, ("GET", "/channels"), Value::Null).await;
        let all = all.as_array().unwrap().iter();
        let mut found = all.filter(|one| one["id"] == json!(general));
        found.next().unwrap()["discord_sync"].clone()
    };
    link.fake().may_write(false);
    let mut stands = hosted.stands("on", None);
    stands["may_write"] = json!(false);
    let (status, said) = hosted.says(stands.clone()).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    link.until_live().await;
    hosted
        .until_heard(link.channel("general"), "it arrives")
        .await;
    until("no answers", async || {
        (sync_of().await == "in").then_some(())
    })
    .await;
    stands["may_write"] = json!(true);
    link.fake().say_sync(stands);
    until("answers", async || {
        (sync_of().await == "replies").then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gate_that_refuses_the_key_ends_nothing() {
    let mut hosted = Hosted::running("hosted-refused").await;
    hosted.link.fake().be_the_gate("sy1.chess.another");
    hosted.restart().await;
    until("it to be tried", async || {
        hosted.link.status().await.problem
    })
    .await;
    assert_eq!(hosted.link.status().await.state, "running");
    hosted.link.fake().be_the_gate(KEY);
    hosted.restart().await;
    hosted.link.until_live().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn what_the_host_refuses_has_a_word_for_the_app() {
    let hosted = Hosted::new("hosted-refuses").await;
    for (status, code, wanted) in [
        (StatusCode::CONFLICT, "taken", StatusCode::CONFLICT),
        (StatusCode::CONFLICT, "discord_away", StatusCode::CONFLICT),
        (
            StatusCode::BAD_GATEWAY,
            "host_away",
            StatusCode::SERVICE_UNAVAILABLE,
        ),
        (
            StatusCode::TOO_MANY_REQUESTS,
            "too_often",
            StatusCode::TOO_MANY_REQUESTS,
        ),
    ] {
        hosted.host.refuses(Some((status, code)));
        let (status, said) = hosted.ask("POST", LINK, json!({})).await;
        assert_eq!((status, &said["code"]), (wanted, &json!(code)), "{said}");
    }
    let (_, none) = hosted.ask("GET", LINK, Value::Null).await;
    assert_eq!(none["link"], Value::Null, "nothing was begun");
}
