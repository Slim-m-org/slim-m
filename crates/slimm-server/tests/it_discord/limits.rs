// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Signing in, versions, error bodies and rate limits.

use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_discord::time;
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::{Class, RateLimiter};

use super::files::form;
use super::interactions::stage_in;
use super::member_edit::MODERATOR;
use super::socket::{EVERYTHING, Live};
use super::support::app::{TestApp, register_account, register_id};
use super::world::{PLAIN, Reply, World, now_ms, number};

#[tokio::test]
async fn only_a_bots_own_token_opens_the_door() {
    let world = World::start("tokens").await;
    for token in ["nonsense", &world.app.admin.token, &world.app.member.token] {
        let reply = world.call_as(token, "GET", "/users/@me", Value::Null).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["code"]),
            (401, &json!(0))
        );
    }
}

#[tokio::test]
async fn the_versions_libraries_ask_for_answer_alike() {
    let world = World::start("versions").await;
    for at in ["/api", "/api/v6", "/api/v8", "/api/v9", "/api/v10"] {
        let request = Request::get(format!("{at}/users/@me"))
            .header("authorization", format!("Bot {}", world.bot));
        let reply = world.raw(request.body(Body::empty()).unwrap()).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["id"]),
            (200, &json!(world.bot_id))
        );
    }
    let reply = world.call("GET", "/no/such/thing", Value::Null).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["message"]),
        (404, &json!("404: Not Found"))
    );
}

#[tokio::test]
async fn wrong_fields_are_named_the_way_discord_names_them() {
    let world = World::start("fields").await;
    let path = format!("/channels/{}/messages", world.general);
    let long = json!({"content": "x".repeat(2001)});
    let said = world.refused(("POST", &path), long, 400, 50035).await;
    assert_eq!(
        said["errors"]["content"]["_errors"][0]["code"],
        "BASE_TYPE_MAX_LENGTH"
    );
    world.refused(("POST", &path), json!({}), 400, 50006).await;
    let embeds = json!({"embeds": [{"title": "x".repeat(300)}]});
    let said = world.refused(("POST", &path), embeds, 400, 50035).await;
    assert!(
        said["errors"]["embeds"]["0"]["title"]["_errors"].is_array(),
        "{said}"
    );
}

/// A world whose rate limits the test can move, and the bot's key in them.
async fn limited(name: &str) -> (World, RateLimiter, String) {
    limited_with(name, PLAIN).await
}

pub(super) async fn limited_with(name: &str, rights: i64) -> (World, RateLimiter, String) {
    let limiter = RateLimiter::new();
    let shared = limiter.clone();
    let prefix = format!("discord-{name}");
    let app = TestApp::start_with(&prefix, |state| state.limiter(shared)).await;
    let world = World::in_app(app, rights).await;
    let key = format!("u:{}", world.bot_uuid);
    (world, limiter, key)
}

/// Leaves `left` calls, as of an hour from now: until the next call nothing is added to them.
pub(super) fn leave(limiter: &RateLimiter, class: Class, key: &str, left: f64) {
    let later = Instant::now() + Duration::from_secs(3600);
    let probe = uuid::Uuid::now_v7();
    // A cost above the burst is always refused, which is how the burst is found.
    let fits = |cost: &f64| {
        limiter.check_weighted_at(class, &format!("probe {cost} {probe}"), *cost, later)
    };
    let burst = (1..).map(f64::from).take_while(fits).last();
    assert!(limiter.check_weighted_at(class, key, burst.unwrap() - left, later));
}

/// How many calls an empty budget gets back in `time`.
fn added_within(limiter: &RateLimiter, class: Class, time: Duration) -> usize {
    let is_back = |calls: &f64| {
        let probe = format!("added {calls} {}", uuid::Uuid::now_v7());
        leave(limiter, class, &probe, 0.0);
        let then = Instant::now() + Duration::from_secs(3600) + time;
        limiter.check_weighted_at(class, &probe, *calls, then)
    };
    (1..).map(f64::from).take_while(is_back).count()
}

fn admitted(limiter: &RateLimiter, class: Class) -> u64 {
    let counts = limiter.counts();
    let found = counts.iter().find(|(one, _)| *one == class);
    found.map_or(0, |(_, counts)| counts.admitted)
}

#[tokio::test]
async fn limits_are_announced_before_they_are_reached() {
    let (world, limiter, key) = limited("limits").await;
    let path = format!("/channels/{}/messages", world.general);
    let began = Instant::now();
    leave(&limiter, Class::Write, &key, 1.0);
    let reply = world.call("POST", &path, json!({"content": "last"})).await;
    let read = |reply: &Reply, name: &str| reply.headers[name].to_str().unwrap().to_owned();
    assert_eq!(reply.status, 200);
    // However long the call took: nothing is left but what was added in the meantime.
    let left = read(&reply, "x-ratelimit-remaining").parse::<usize>();
    assert!(left.unwrap() <= added_within(&limiter, Class::Write, began.elapsed()));
    assert!(!read(&reply, "x-ratelimit-bucket").is_empty());
    let until = read(&reply, "x-ratelimit-reset-after").parse::<f64>();
    assert!(until.unwrap() > 0.0);

    leave(&limiter, Class::Write, &key, 0.0);
    let reply = world.call("POST", &path, json!({"content": "over"})).await;
    assert_eq!(reply.status, 429);
    assert!(reply.body["retry_after"].as_f64().unwrap() > 0.0);
    assert_eq!(reply.body["global"], false);
    assert!(read(&reply, "retry-after").parse::<u64>().unwrap() >= 1);
}

#[tokio::test]
async fn a_call_costs_the_same_whether_it_is_refused_or_not() {
    let (world, limiter, key) = limited("door").await;
    let nowhere = "/channels/175928847299117063/messages";
    for (path, status) in [(nowhere, 403), ("/users/@me", 200), ("/no/such", 404)] {
        let before = admitted(&limiter, Class::BotCall);
        let reply = world.call("GET", path, Value::Null).await;
        assert_eq!(reply.status, status);
        let paid = admitted(&limiter, Class::BotCall) - before;
        assert_eq!(paid, u64::from(status != 404), "{path}");
    }
    leave(&limiter, Class::BotCall, &key, 0.0);
    let reply = world.call("GET", nowhere, Value::Null).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["global"]),
        (429, &json!(true))
    );
    assert_eq!(reply.headers["x-ratelimit-global"], "true");
}

#[tokio::test]
async fn guessing_tokens_is_limited_by_address() {
    let (world, limiter, _) = limited("guesses").await;
    let hook = format!("/webhooks/{}/bm90IGEgdG9rZW4", world.bot_id);
    let bad = world.call("POST", &hook, json!({"content": "x"})).await;
    assert_eq!(bad.status, 404);
    leave(&limiter, Class::BotRefusal, "ip:unknown", 0.0);
    let more = world.call("POST", &hook, json!({"content": "x"})).await;
    assert_eq!(more.status, 429);
    let more = world
        .call_as("nonsense", "GET", "/users/@me", Value::Null)
        .await;
    assert_eq!(more.status, 429);
    assert_eq!(
        world.call("GET", "/users/@me", Value::Null).await.status,
        200
    );
}

/// What the server looks up for itself to make one answer is not on the bot's account.
#[tokio::test]
async fn a_send_is_charged_as_one_write_and_no_read() {
    let (world, limiter, _) = limited("lookups").await;
    let said = world.person_says(&world.app.member.token, "hello").await;
    let to = super::world::number(said["id"].as_str().unwrap());
    let before = [Class::Write, Class::AuthedRead].map(|class| admitted(&limiter, class));
    world
        .say(json!({"content": "hi <@1>", "message_reference": {"message_id": to}}))
        .await;
    let after = [Class::Write, Class::AuthedRead].map(|class| admitted(&limiter, class));
    assert_eq!([after[0] - before[0], after[1] - before[1]], [1, 0]);
}

/// Hiding the links is part of the message: as a call after it, it could be refused when the
/// message was out already, and a library would then send that again.
#[tokio::test]
async fn a_send_without_previews_is_one_write() {
    let (world, limiter, key) = limited("quiet").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/channels/{}/messages", world.general);
    let poll = json!({"question": {"text": "Q"}, "answers": [
        {"poll_media": {"text": "a"}}, {"poll_media": {"text": "b"}}]});
    for body in [json!({"flags": 4}), json!({"flags": 4, "poll": poll})] {
        let mut body = body;
        body["content"] = json!("see https://example.org");
        leave(&limiter, Class::Write, &key, 1.0);
        let before = admitted(&limiter, Class::Write);
        let sent = world.ok("POST", &path, body).await;
        assert_eq!(sent["flags"], 4, "{sent}");
        assert_eq!(admitted(&limiter, Class::Write) - before, 1);
        let told = live.next("MESSAGE_CREATE").await;
        assert_eq!((&told["id"], &told["flags"]), (&sent["id"], &json!(4)));
    }
    let native = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&native).await;
    let shown = shown.as_array().unwrap();
    assert_eq!(shown.len(), 2);
    assert!(shown.iter().all(|one| one["link_previews_removed"] == true));
}

/// As on Discord: the person who pressed is waiting, whatever else the bot is busy with.
#[tokio::test]
async fn an_answer_to_an_interaction_is_not_one_of_the_bots_calls() {
    let (world, limiter, key) = limited("answers").await;
    let mut stage = stage_in(world, json!({"name": "x", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    leave(&limiter, Class::BotCall, &key, 0.0);
    let calls = admitted(&limiter, Class::BotCall);
    assert_eq!(stage.answer(&sent, json!({"type": 5})).await.status, 200);
    let hook = stage.webhook(&sent);
    let said = stage
        .world
        .call("POST", &hook, json!({"content": "done"}))
        .await;
    assert_eq!(said.status, 200, "{}", said.body);
    assert_eq!(admitted(&limiter, Class::BotCall), calls);
    let other = stage.world.call("GET", "/users/@me", Value::Null).await;
    assert_eq!(other.status, 429);
}

/// One interaction that is answered without end runs dry by itself, and only itself.
#[tokio::test]
async fn one_interaction_takes_only_so_many_answers() {
    let (world, limiter, _) = limited("one-answer").await;
    let mut stage = stage_in(world, json!({"name": "x", "description": "x"})).await;
    let (first, second) = (
        stage.run(json!([]), None).await,
        stage.run(json!([]), None).await,
    );
    let id = first["id"].as_str().unwrap().to_owned();
    let rows =
        sqlx::query_scalar::<_, uuid::Uuid>("SELECT COALESCE(wire_id, id) FROM interactions")
            .fetch_all(&stage.world.app.pool)
            .await
            .unwrap();
    let wire = rows
        .into_iter()
        .find(|row| super::world::number(&row.to_string()) == id);
    let key = format!("interaction:{}", wire.unwrap());
    leave(&limiter, Class::BotAnswer, &key, 0.0);
    let over = stage.answer(&first, json!({"type": 5})).await;
    assert_eq!(
        (over.status.as_u16(), &over.body["global"]),
        (429, &json!(false))
    );
    assert_eq!(stage.answer(&second, json!({"type": 5})).await.status, 200);
}

/// A library repeats a refused call once a single one is allowed again, so a call that needs two
/// would never get through, and what its first part does would be done every time.
#[tokio::test]
async fn a_call_of_several_native_steps_takes_the_last_one_left() {
    let rights = MODERATOR | Permissions::MANAGE_SERVER.bits();
    let (world, limiter, key) = limited_with("one-left", rights).await;
    let guild = format!("/guilds/{}", world.guild);
    leave(&limiter, Class::Write, &key, 1.0);
    let change = json!({"name": "Renamed", "icon": null, "banner": null, "afk_channel_id": null});
    let reply = world.call("PATCH", &guild, change).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["name"]),
        (200, &json!("Renamed"))
    );
    leave(&limiter, Class::Write, &key, 1.0);
    let change = json!({"username": "Helper", "avatar": null, "banner": null});
    world.ok("PATCH", "/users/@me", change).await;
    leave(&limiter, Class::Write, &key, 1.0);
    let until = time::iso(now_ms() + 600_000);
    let change = json!({"nick": "Mia", "communication_disabled_until": until});
    let member = world.ok("PATCH", &world.member_path(), change).await;
    assert!(member["communication_disabled_until"].is_string());
    let messages = format!("/channels/{}/messages", world.general);
    let before = world.get(&messages).await.as_array().unwrap().len();
    leave(&limiter, Class::Write, &key, 1.0);
    let path = format!("/channels/{}/threads", world.general);
    let reply = world
        .call("POST", &path, json!({"name": "Talk", "type": 11}))
        .await;
    assert_eq!(reply.status, 201);
    let after = world.get(&messages).await.as_array().unwrap().len();
    assert_eq!(after, before + 1);
}

#[tokio::test]
async fn files_are_limited_by_address() {
    let (world, limiter, _) = limited("file-flood").await;
    let fetch = async |path: &str| {
        let request = Request::get(path).body(Body::empty()).unwrap();
        world.raw(request).await.status.as_u16()
    };
    let paths = [
        "/cdn/emojis/1.png",
        "/cdn/avatars/1/x.png",
        "/cdn/embed/avatars/6.png",
        "/cdn/attachments/1/2/a.txt?ex=0&is=00000000000000000000000000000000&a=a&hm=a",
    ];
    for path in paths {
        assert_eq!(fetch(path).await, 404, "{path}");
    }
    leave(&limiter, Class::BotFile, "ip:unknown", 0.0);
    for path in paths {
        assert_eq!(fetch(path).await, 429, "{path}");
    }
}

/// An answer from no native route still costs a read.
#[tokio::test]
async fn an_answer_for_what_slim_m_lacks_is_paid_for() {
    let (world, limiter, key) = limited("never-charged").await;
    leave(&limiter, Class::AuthedRead, &key, 0.0);
    let path = format!("/guilds/{}/auto-moderation/rules", world.guild);
    let reply = world.call("GET", &path, Value::Null).await;
    assert_eq!(reply.status.as_u16(), 429, "{}", reply.body);
}

/// The same for what is done to messages, with either budget.
#[tokio::test]
async fn a_message_of_several_native_steps_takes_the_last_one_left() {
    let reads = Permissions::MANAGE_SERVER.bits() | Permissions::VIEW_MODERATION_HISTORY.bits();
    let rights = PLAIN | reads;
    let (world, limiter, key) = limited_with("one-left-message", rights).await;
    let messages = format!("/channels/{}/messages", world.general);
    let link = "see https://example.org";
    leave(&limiter, Class::Write, &key, 1.0);
    let sent = world
        .ok("POST", &messages, json!({"content": link, "flags": 4}))
        .await;
    let button = json!({"type": 1, "components": [
        {"type": 2, "style": 1, "label": "Go", "custom_id": "go"}]});
    let one = format!("{messages}/{}", sent["id"].as_str().unwrap());
    for change in [
        json!({"content": "new", "components": [button], "flags": 4}),
        json!({"content": "newer", "components": []}),
    ] {
        leave(&limiter, Class::Write, &key, 1.0);
        let after = world.ok("PATCH", &one, change.clone()).await;
        assert_eq!(after["content"], change["content"]);
    }

    let mut many = Vec::new();
    for _ in 0..66 {
        leave(&limiter, Class::Write, &key, 1.0);
        many.push(world.say(json!({"content": "x"})).await["id"].clone());
    }
    leave(&limiter, Class::Write, &key, 1.0);
    let path = format!("{messages}/bulk-delete");
    world.ok("POST", &path, json!({"messages": many})).await;
    assert_eq!(world.get(&messages).await.as_array().unwrap().len(), 1);

    leave(&limiter, Class::AuthedRead, &key, 1.0);
    let log = format!("/guilds/{}/audit-logs", world.guild);
    assert!(world.get(&log).await["webhooks"].is_array());
}

/// Three files are three uploads, also in a form that says nothing of them.
#[tokio::test]
async fn the_files_of_one_message_take_an_upload_each() {
    let (world, limiter, key) = limited("one-upload").await;
    leave(&limiter, Class::Upload, &key, 3.0);
    let files = [
        ("files[0]", "a.txt", "a"),
        ("files[1]", "b.txt", "b"),
        ("files[2]", "c.txt", "c"),
    ];
    let send = async || {
        let request = Request::post(format!("/api/v10/channels/{}/messages", world.general))
            .header("authorization", format!("Bot {}", world.bot))
            .header("content-type", "multipart/form-data; boundary=b")
            .body(Body::from(form("{}", &files)));
        world.raw(request.unwrap()).await
    };
    let sent = send().await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["attachments"].as_array().unwrap().len(), 3);
    assert_eq!(send().await.status, 429);
}

/// Who reacted is read a hundred at a time natively, and that is what it costs here.
#[tokio::test]
async fn a_long_list_of_who_reacted_takes_a_read_for_each_hundred() {
    let (world, limiter, key) = limited_with("one-left-people", PLAIN).await;
    let sent = world.say(json!({"content": "x"})).await;
    let path = format!(
        "/channels/{}/messages/{}/reactions/%F0%9F%91%8D",
        world.general,
        sent["id"].as_str().unwrap()
    );
    world
        .ok("PUT", &format!("{path}/@me"), serde_json::Value::Null)
        .await;
    for n in 0..120 {
        let one = register_account(&world.app.store, &format!("reader{n}")).await;
        let more = "INSERT INTO reactions (message_id, user_id, emoji, created_at)
                    SELECT message_id, ?, emoji, created_at FROM reactions WHERE user_id = ?";
        let bot = uuid::Uuid::parse_str(&world.bot_uuid).unwrap();
        let more = sqlx::query(more).bind(one.id).bind(bot);
        more.execute(&world.app.pool).await.unwrap();
    }
    leave(&limiter, Class::AuthedRead, &key, 2.0);
    let people = world.get(&format!("{path}?limit=100")).await;
    assert_eq!(people.as_array().unwrap().len(), 100);
}

/// It shows up with that person at once, and a bot may know everybody.
#[tokio::test]
async fn new_private_conversations_have_a_limit_and_old_ones_none() {
    let (world, limiter, key) = limited("new-dm").await;
    let other = register_id(&world.app.store, "other").await;
    let open = async |to: &str| {
        let body = json!({"recipient_id": to});
        world.call("POST", "/users/@me/channels", body).await
    };
    leave(&limiter, Class::BotNewDm, &key, 1.0);
    assert_eq!(open(&world.member_number()).await.status, 200);
    let late = open(&number(&other.to_string())).await;
    assert_eq!(late.status, 429);
    assert!(late.body["retry_after"].as_f64().unwrap() > 0.0);
    assert_eq!(open(&world.member_number()).await.status, 200);
    let path = format!("/dms/{other}");
    let member = &world.app.member.token;
    let (status, _) = world.app.call("POST", &path, member, None).await;
    assert_eq!(status, 200, "people are not counted");
}
