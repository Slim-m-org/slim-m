// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The link against Discord itself, in a server that is there for tests and nothing else.
//!
//! Two files say with what: `LINK_REAL_BOT`, a JSON file with the bot's `token`, and
//! `LINK_REAL_GUILD`, the server's id. It makes two channels, works in nothing else, and deletes
//! them afterwards. Nobody types `/move` here, so the owner's agreement is written into the
//! Space's own database; that needs a person and is not what this looks at.
//!
//! `cargo test --test it_spaces -- link_real --ignored --nocapture`

use std::sync::Arc;
use std::time::{Duration, Instant};

use reqwest::Method;
use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_fake_discord::{Limits, World, serve};
use slimm_server::discord::import::{Options, SourceConfig};
use uuid::Uuid;

use super::media::{files, upload};
use super::speed::report;
use super::world::{Linked, Member, number, small, until};
use crate::discord_import::world::{SPACE, Side};

const API: &str = "https://discord.com/api/v10";
const NAMED: &str = "link-test-";

/// The bot's own hands, beside the link.
struct Hands {
    http: reqwest::Client,
    token: String,
    guild: u64,
}

fn read(name: &str) -> String {
    let path = std::env::var(name).unwrap_or_else(|_| panic!("{name} names no file"));
    std::fs::read_to_string(path).unwrap().trim().to_owned()
}

impl Hands {
    fn new() -> Self {
        let bot: Value = serde_json::from_str(&read("LINK_REAL_BOT")).unwrap();
        Self {
            http: reqwest::Client::new(),
            token: bot["token"].as_str().unwrap().to_owned(),
            guild: read("LINK_REAL_GUILD").parse().unwrap(),
        }
    }

    async fn ask(&self, method: Method, path: &str, body: Value) -> Value {
        self.try_ask(method, path, body)
            .await
            .expect("Discord takes it")
    }

    /// The status when Discord refused.
    /// People are in that server, so nothing that is written there may wake one of them.
    async fn try_ask(&self, method: Method, path: &str, mut body: Value) -> Result<Value, u16> {
        if body.get("content").is_some() {
            body["allowed_mentions"] = json!({ "parse": [] });
        }
        loop {
            let request = self.http.request(method.clone(), format!("{API}{path}"));
            let request = request
                .header("authorization", format!("Bot {}", self.token))
                .header("user-agent", "DiscordBot (https://example.com, 1)");
            let request = if body.is_null() {
                request
            } else {
                request.json(&body)
            };
            let answer = request.send().await.map_err(|_| 0_u16)?;
            let status = answer.status().as_u16();
            let value: Value = answer.json().await.unwrap_or_default();
            match status {
                429 => {
                    let wait = value["retry_after"].as_f64().unwrap_or(1.0);
                    tokio::time::sleep(Duration::from_secs_f64(wait)).await;
                }
                200..300 => return Ok(value),
                _ => return Err(status),
            }
        }
    }

    async fn get(&self, path: &str) -> Vec<Value> {
        let all = self.ask(Method::GET, path, Value::Null).await;
        all.as_array().cloned().unwrap_or_default()
    }

    async fn make_channel(&self, name: &str) -> u64 {
        let path = format!("/guilds/{}/channels", self.guild);
        let body = json!({ "name": format!("{NAMED}{name}"), "type": 0 });
        number(&self.ask(Method::POST, &path, body).await)
    }

    /// Everything that this test ever made here, also in a run that died.
    async fn clean_up(&self) {
        for channel in self.get(&format!("/guilds/{}/channels", self.guild)).await {
            if channel["name"]
                .as_str()
                .is_some_and(|name| name.starts_with(NAMED))
            {
                let path = format!("/channels/{}", number(&channel));
                self.ask(Method::DELETE, &path, Value::Null).await;
            }
        }
    }

    /// Newest last, without the lines Discord writes itself.
    async fn said(&self, channel: u64) -> Vec<Value> {
        let mut all = self
            .get(&format!("/channels/{channel}/messages?limit=100"))
            .await;
        all.retain(|message| matches!(message["type"].as_u64(), Some(0 | 19)));
        all.reverse();
        all
    }

    /// Somebody who writes there and is not the link: a webhook of the test.
    async fn stranger(&self, channel: u64) -> String {
        let path = format!("/channels/{channel}/webhooks");
        let made = self
            .ask(Method::POST, &path, json!({ "name": "stranger" }))
            .await;
        let part = |name: &str| made[name].as_str().unwrap().to_owned();
        format!("/webhooks/{}/{}", part("id"), part("token"))
    }

    /// Where the bot's commands of this server are.
    async fn commands(&self) -> String {
        let me = self
            .ask(Method::GET, "/applications/@me", Value::Null)
            .await;
        format!(
            "/applications/{}/guilds/{}/commands",
            number(&me),
            self.guild
        )
    }

    async fn command(&self) -> Option<u64> {
        let all = self.get(&self.commands().await).await;
        all.iter()
            .find(|command| command["name"] == "move")
            .map(number)
    }

    /// Uploads a file as that stranger.
    async fn sends(&self, stranger: &str, name: &str, bytes: &[u8]) -> u64 {
        let mut body = format!(
            "--part\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{}\r\n\
             --part\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"{name}\"\r\n\r\n",
            json!({ "allowed_mentions": { "parse": [] } })
        )
        .into_bytes();
        body.extend_from_slice(bytes);
        body.extend_from_slice(b"\r\n--part--\r\n");
        let request = self.http.post(format!("{API}{stranger}?wait=true"));
        let request = request.header("content-type", "multipart/form-data; boundary=part");
        let answer = request.body(body).send().await;
        let answer = answer.map_err(reqwest::Error::without_url).unwrap();
        number(
            &answer
                .json()
                .await
                .map_err(reqwest::Error::without_url)
                .unwrap(),
        )
    }

    async fn says(&self, stranger: &str, text: &str) -> u64 {
        let path = format!("{stranger}?wait=true");
        number(
            &self
                .ask(Method::POST, &path, json!({ "content": text }))
                .await,
        )
    }
}

/// Copies both channels and links them.
async fn link(hands: &Hands, channels: [u64; 2]) -> Linked {
    let spare = serve(World::new(small()), Limits::default(), 3600).await;
    let config = SourceConfig {
        only_guild: Some(hands.guild),
        may_ping: false,
        ..SourceConfig::default()
    };
    let mut side = Side::reaching("link-real", spare.unwrap(), config).await;
    side.with_keeper().await;
    let guild = format!("/guilds/{}", hands.guild);
    let owner = hands.ask(Method::GET, &guild, Value::Null).await["owner_id"].clone();
    let owner: i64 = owner.as_str().unwrap().parse().unwrap();

    let imports = side.imports().clone();
    let begun = imports.begin(&side.state, side.admin, &hands.token, (SPACE, None));
    begun.await.unwrap();
    agreed(&side, "discord_imports", (hands.guild, owner)).await;
    side.restarted().await;
    side.start(Options {
        channels: Some(channels.map(Snowflake).to_vec()),
        identity: false,
        avatars: false,
        ..Options::default()
    })
    .await;
    side.done().await;

    let links = side.state.discord_links.clone();
    let begun = links.begin(&side.state, side.admin, &hands.token, SPACE);
    begun.await.unwrap();
    agreed(&side, "discord_links", (hands.guild, owner)).await;
    links.halt().await;
    side.restarted().await;
    let linked = Linked { side };
    linked.links().start(&linked.side.state).await.unwrap();
    linked.until_live().await;
    linked
}

async fn agreed(side: &Side, table: &str, (guild, owner): (u64, i64)) {
    let sql = format!(
        "UPDATE {table} SET state = 'ready', guild_id = ?, owner_id = ?, guild_name = 'tests',
             agreed_at = CAST(unixepoch('subsec') * 1000 AS INTEGER) WHERE state = 'waiting'"
    );
    let done = sqlx::query(sqlx::AssertSqlSafe(sql))
        .bind(guild as i64)
        .bind(owner)
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(done.rows_affected(), 1);
}

/// Waits until Discord took a message, and says under which number.
async fn sent(link: &Linked, id: Uuid) -> u64 {
    until("Discord to take it", async || {
        sqlx::query_scalar::<_, i64>(
            "SELECT snowflake FROM discord_link_messages WHERE message_id = ? AND part = 0 AND state = 'sent'",
        )
        .bind(id)
        .fetch_optional(&link.side.pool)
        .await
        .unwrap()
    })
    .await as u64
}

async fn times(link: &Linked, hands: &Hands, ann: &Member, channels: [u64; 2]) {
    let strangers = [
        hands.stranger(channels[0]).await,
        hands.stranger(channels[1]).await,
    ];
    // The first message of a channel makes its webhook.
    for channel in channels {
        let first = link.say(ann, channel, "warm").await;
        sent(link, first).await;
    }
    for (per_second, count) in [(1, 50), (4, 48)] {
        // Discord takes thirty webhook messages a minute in a channel, and the stranger is one too.
        tokio::time::sleep(Duration::from_secs(60)).await;
        let mut clock = tokio::time::interval(Duration::from_millis(1000 / per_second));
        let (mut asked, mut heard) = (Vec::new(), Vec::new());
        for n in 0..count {
            clock.tick().await;
            let at = Instant::now();
            let text = format!("in {per_second} {n}");
            let there = hands.says(&strangers[n % 2], &text).await;
            let answered = Instant::now();
            link.until_words(link.copy_of(there).await, Some(&text))
                .await;
            asked.push(at.elapsed());
            heard.push(answered.elapsed());
        }
        report(
            &format!("from Discord at {per_second} a second, since it was sent"),
            asked,
        );
        report(
            &format!("from Discord at {per_second} a second, since Discord's answer"),
            heard,
        );
        tokio::time::sleep(Duration::from_secs(60)).await;
        let mut clock = tokio::time::interval(Duration::from_millis(1000 / per_second));
        let mut took = Vec::new();
        for n in 0..count {
            clock.tick().await;
            let at = Instant::now();
            let id = link
                .say(ann, channels[n % 2], &format!("out {per_second} {n}"))
                .await;
            sent(link, id).await;
            took.push(at.elapsed());
        }
        report(&format!("to Discord at {per_second} a second"), took);
    }
}

/// Asks Discord for a message, not faster than it likes, until it looks right.
async fn shows(hands: &Hands, path: &str, right: impl Fn(&Value) -> bool) -> Value {
    until(path, async || {
        tokio::time::sleep(Duration::from_millis(400)).await;
        let value = hands.try_ask(Method::GET, path, Value::Null).await;
        value.ok().filter(|value| right(value))
    })
    .await
}

async fn gone(hands: &Hands, path: &str) {
    until(path, async || {
        tokio::time::sleep(Duration::from_millis(400)).await;
        let value = hands.try_ask(Method::GET, path, Value::Null).await;
        (value == Err(404)).then_some(())
    })
    .await;
}

fn words(message: &Value) -> &str {
    message["content"].as_str().unwrap_or_default()
}

async fn contents(link: &Linked, hands: &Hands, ann: &Member, channel: u64) {
    let keeper = link.keeper().await;
    let stranger = hands.stranger(channel).await;
    let of = |id: u64| format!("/channels/{channel}/messages/{id}");

    let theirs = hands.says(&stranger, "a first word").await;
    let copy = link.copy_of(theirs).await;
    link.until_words(copy, Some("a first word")).await;
    let here = link.here(channel).await;
    let parts = json!({ "content": "an answer", "reply_to_id": copy });
    let mine = link.say_in(ann, here, parts).await;
    let there = sent(link, mine).await;
    let shown = shows(hands, &of(there), |_| true).await;
    println!(
        "a reply reads {:?}",
        words(&shown).replace(&theirs.to_string(), "ID")
    );
    assert_eq!(shown["author"]["username"], "ann (slim-m)");
    assert_eq!(shown["mention_everyone"], false);
    assert!(words(&shown).contains(&theirs.to_string()));

    link.rewrite(ann, (channel, mine), "changed here").await;
    shows(hands, &of(there), |m| words(m).ends_with("changed here")).await;
    let path = format!("{stranger}/messages/{theirs}");
    let new = json!({ "content": "changed there" });
    hands.ask(Method::PATCH, &path, new).await;
    link.until_words(copy, Some("changed there")).await;

    link.react(ann, copy, "\u{1f44d}", true).await;
    link.pin(&keeper, (channel, copy), true).await;
    shows(hands, &of(theirs), |m| {
        m["pinned"] == true && m["reactions"][0]["me"] == true
    })
    .await;

    let long = "many words in a row. ".repeat(185);
    let first = sent(link, link.say(ann, channel, long.trim()).await).await;
    let after = format!("/channels/{channel}/messages?after={}&limit=100", first - 1);
    shows(hands, &after, |all| {
        let parts = all.as_array().unwrap();
        let count = |m: &Value| words(m).matches("many words").count();
        parts.len() >= 2 && parts.iter().map(count).sum::<usize>() >= 183
    })
    .await;

    let bytes = b"words in a file".repeat(1000);
    let file = upload(link, ann, "notes.txt", bytes.clone()).await;
    let parts = json!({ "content": "a file", "attachment_ids": [file["id"]] });
    let there = sent(link, link.say_in(ann, here, parts).await).await;
    let shown = shows(hands, &of(there), |_| true).await;
    assert_eq!(shown["attachments"][0]["size"], bytes.len());
    let copy = link
        .copy_of(hands.sends(&stranger, "back.txt", &bytes).await)
        .await;
    until("the file here", async || {
        (files(link, copy).await == [("back.txt".to_owned(), bytes.len() as i64)]).then_some(())
    })
    .await;

    link.delete(ann, (channel, mine)).await;
    let mine = link.say(ann, channel, "short-lived").await;
    let there = sent(link, mine).await;
    link.delete(ann, (channel, mine)).await;
    gone(hands, &of(there)).await;
    hands.ask(Method::DELETE, &of(theirs), Value::Null).await;
    let copy = link.copy_of(theirs).await;
    link.until_words(copy, None).await;
    println!("reply, edits, reaction, pin, long text, files and deletes: right");
}

/// What happens on both sides while the server here is down.
async fn after_a_pause(link: &mut Linked, hands: &Hands, ann: &Member, channel: u64) {
    let stranger = hands.stranger(channel).await;
    let kept = hands.says(&stranger, "to be changed").await;
    let lost = hands.says(&stranger, "to be deleted").await;
    for (id, text) in [(kept, "to be changed"), (lost, "to be deleted")] {
        link.until_words(link.copy_of(id).await, Some(text)).await;
    }
    link.links().halt().await;
    let missed = hands.says(&stranger, "said meanwhile").await;
    let path = format!("{stranger}/messages/{kept}");
    hands
        .ask(Method::PATCH, &path, json!({ "content": "changed" }))
        .await;
    let path = format!("/channels/{channel}/messages/{lost}");
    hands.ask(Method::DELETE, &path, Value::Null).await;
    let mine = link.say(ann, channel, "waited here").await;
    link.restart().await;
    link.until_words(link.copy_of(missed).await, Some("said meanwhile"))
        .await;
    link.until_words(link.copy_of(kept).await, Some("changed"))
        .await;
    link.until_words(link.copy_of(lost).await, None).await;
    sent(link, mine).await;
    link.settled().await;
    let all = hands.said(channel).await;
    let count = |text: &str| all.iter().filter(|m| words(m) == text).count();
    assert_eq!((count("waited here"), count("said meanwhile")), (1, 1));
    println!("what happened while it was down: there once, on both sides");
}

async fn everything(hands: Arc<Hands>) {
    let channels = [
        hands.make_channel("one").await,
        hands.make_channel("two").await,
    ];
    let mut linked = link(&hands, channels).await;
    let ann = linked.member("ann", None).await;
    contents(&linked, &hands, &ann, channels[0]).await;
    after_a_pause(&mut linked, &hands, &ann, channels[1]).await;
    times(&linked, &hands, &ann, channels).await;

    linked.settled().await;
    let before = hands.said(channels[0]).await.len();
    linked.links().stop(&linked.side.state, None).await.unwrap();
    until("only the test's own webhooks", async || {
        tokio::time::sleep(Duration::from_millis(400)).await;
        let all = hands
            .get(&format!("/channels/{}/webhooks", channels[0]))
            .await;
        all.iter()
            .all(|hook| hook["name"] == "stranger")
            .then_some(())
    })
    .await;
    assert_eq!(hands.said(channels[0]).await.len(), before);
    println!("ended: the link's webhooks are gone, the messages stay");
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "talks to Discord with a bot of its own"]
async fn link_real() {
    let hands = Arc::new(Hands::new());
    let had_command = hands.command().await.is_some();
    let here = tokio::task::LocalSet::new();
    let work = here.spawn_local(everything(hands.clone()));
    let result = here.run_until(work).await;
    hands.clean_up().await;
    if !had_command && let Some(id) = hands.command().await {
        let path = format!("{}/{id}", hands.commands().await);
        hands.ask(Method::DELETE, &path, Value::Null).await;
    }
    result.unwrap();
}
