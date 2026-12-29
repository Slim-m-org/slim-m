// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's polls: asking, counting, ending early, and what stays between a voter and the server.

use serde_json::{Value, json};
use slimm_discord::gateway::intent;

use slimm_server::hub::Hub;
use slimm_server::run_poll_end_sweep_pass;
use uuid::Uuid;

use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, now_ms};
use crate::support::app::TestApp;

const POLLS: u64 = EVERYTHING | intent::GUILD_MESSAGE_POLLS;

/// `2.0` is how discord.py writes a whole number of hours.
fn lunch() -> Value {
    json!({"question": {"text": "Lunch?"}, "duration": 2.0, "answers": [
        {"poll_media": {"text": "Pizza", "emoji": {"id": null, "name": "\u{1F355}"}}},
        {"poll_media": {"text": "Soup"}}]})
}

fn place(world: &World) -> String {
    format!("/channels/{}/messages", world.general)
}

fn at(world: &World, message: &Value, rest: &str) -> String {
    let id = message["id"].as_str().unwrap();
    format!("/channels/{}/polls/{id}/{rest}", world.general)
}

/// The poll as a member's app reads it, and its message's native id.
async fn native(world: &World) -> (Value, String) {
    let path = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&path).await;
    let id = shown[0]["id"].as_str().unwrap().to_owned();
    (shown[0].clone(), id)
}

async fn votes(world: &World, id: &str, option: i64) -> u16 {
    let (path, body) = (
        format!("/messages/{id}/polls/vote"),
        json!({"option": option}),
    );
    let token = &world.app.member.token;
    let (status, _) = world.app.call("PUT", &path, token, Some(body)).await;
    status.as_u16()
}

#[tokio::test]
async fn a_bot_asks_people_vote_and_the_bot_ends_it() {
    let world = World::start("poll").await;
    let mut live = Live::start(&world, POLLS).await;
    let sent = world
        .say(json!({"content": "hungry", "poll": lunch()}))
        .await;
    let (poll, asked) = (&sent["poll"], lunch());
    assert_eq!(poll["question"], asked["question"]);
    assert_eq!(poll["answers"][0]["answer_id"], 1);
    let media = &poll["answers"][0]["poll_media"];
    assert_eq!(
        (&media["text"], &media["emoji"]["name"]),
        (&json!("Pizza"), &json!("\u{1F355}"))
    );
    assert_eq!(poll["answers"][1]["poll_media"], json!({"text": "Soup"}));
    assert_eq!(live.next("MESSAGE_CREATE").await["poll"], *poll);

    let (shown, id) = native(&world).await;
    assert_eq!(shown["content"], "hungry");
    assert_eq!(shown["poll"]["options"][0]["label"], "\u{1F355} Pizza");
    assert_eq!(votes(&world, &id, 0).await, 204);

    let ended = world
        .ok("POST", &at(&world, &sent, "expire"), Value::Null)
        .await;
    let results = &ended["poll"]["results"];
    assert_eq!(results["is_finalized"], true);
    assert_eq!(
        results["answer_counts"][0],
        json!({"id": 1, "count": 1, "me_voted": false})
    );
    let told = live.next("MESSAGE_UPDATE").await;
    assert_eq!(told["poll"], ended["poll"]);
    assert_eq!(votes(&world, &id, 1).await, 409);
    let again = world
        .ok("POST", &at(&world, &sent, "expire"), Value::Null)
        .await;
    assert_eq!(again["poll"], ended["poll"]);
}

/// The server was off when all of these ran out; only one is recent and in sight of the bot.
#[tokio::test]
async fn a_poll_that_ran_out_is_told_once_with_its_final_counts() {
    let hub = Hub::new();
    let app = TestApp::start_with("discord-poll-over", |state| state.hub(hub.clone())).await;
    let world = World::in_app(app, PLAIN).await;
    let closed = super::hidden::closed_channel(&world).await;
    let mut live = Live::start(&world, POLLS).await;
    let hour = 3_600_000;
    for (channel, over_for) in [
        (&world.general_uuid, 48 * hour),
        (&closed, hour),
        (&world.general_uuid, hour),
    ] {
        let body = json!({"id": Uuid::now_v7(), "question": "Tea?", "options": ["yes", "no"],
            "close_at": now_ms() + hour});
        let path = format!("/channels/{channel}/messages/polls");
        let asked = world
            .native(&world.app.admin.token, "POST", &path, body)
            .await;
        let id = asked["id"].as_str().unwrap();
        if *channel == world.general_uuid {
            assert_eq!(votes(&world, id, 1).await, 204);
            live.next("MESSAGE_CREATE").await;
        }
        sqlx::query("UPDATE polls SET close_at = ? WHERE message_id = ?")
            .bind(now_ms() - over_for)
            .bind(Uuid::parse_str(id).unwrap())
            .execute(&world.app.pool)
            .await
            .unwrap();
    }
    let (_, recent) = native(&world).await;

    run_poll_end_sweep_pass(&world.app.store, &hub).await;
    let told = live.next("MESSAGE_UPDATE").await;
    assert_eq!(told["id"], super::world::number(&recent));
    let results = &told["poll"]["results"];
    assert_eq!(results["is_finalized"], true);
    assert_eq!(results["answer_counts"][1]["count"], 1);
    run_poll_end_sweep_pass(&world.app.store, &hub).await;
    assert_eq!(live.until_quiet().await, [""; 0]);
}

#[tokio::test]
async fn a_poll_keeps_the_message_it_answers_and_pings_its_author() {
    let world = World::start("poll-reply").await;
    let asked = world
        .person_says(&world.app.member.token, "what is for lunch")
        .await;
    let to = super::world::number(asked["id"].as_str().unwrap());
    let sent = world
        .say(json!({"poll": lunch(), "message_reference": {"message_id": to}}))
        .await;
    assert_eq!(sent["message_reference"]["message_id"], to, "{sent}");
    assert_eq!(sent["referenced_message"]["content"], "what is for lunch");
    let (shown, _) = native(&world).await;
    assert_eq!(shown["reply_to_id"], asked["id"]);
    assert_eq!(shown["mentions_me"], true);
}

/// Ten answers and several votes each, in Discord's form; the bot gets totals and its own votes only.
#[tokio::test]
async fn a_bot_asks_with_ten_answers_and_several_votes_each() {
    let world = World::start("poll-several").await;
    let mut asked = lunch();
    let answers = (0..10).map(|n| json!({"poll_media": {"text": format!("a{n}")}}));
    asked["answers"] = json!(answers.collect::<Vec<_>>());
    asked["allow_multiselect"] = json!(true);
    let sent = world.say(json!({"poll": asked})).await;
    assert_eq!(sent["poll"]["allow_multiselect"], true);
    assert_eq!(sent["poll"]["answers"].as_array().unwrap().len(), 10);
    assert_eq!(sent["poll"]["answers"][9]["answer_id"], 10);

    let (shown, id) = native(&world).await;
    assert_eq!(shown["poll"]["multiple"], true);
    let path = format!("/messages/{id}/polls/vote");
    let mut cast = Vec::new();
    for (token, picks) in [(&world.app.member.token, [2, 9]), (&world.bot, [0, 9])] {
        let body = json!({"options": picks});
        cast.push(world.app.call("PUT", &path, token, Some(body)).await.0);
    }
    assert_eq!(cast, [204, 204]);
    let path = format!("{}/{}", place(&world), sent["id"].as_str().unwrap());
    let read = world.ok("GET", &path, Value::Null).await;
    let counts = &read["poll"]["results"]["answer_counts"];
    for (at, count, mine) in [(0, 1, true), (2, 1, false), (9, 2, true), (5, 0, false)] {
        let expected = json!({"id": at + 1, "count": count, "me_voted": mine});
        assert_eq!(counts[at], expected, "{counts}");
    }
    let voters = at(&world, &sent, "answers/10");
    let said = world
        .refused(("GET", &voters), Value::Null, 403, 50001)
        .await;
    assert!(!said.to_string().contains(&world.member_number()));
}

#[tokio::test]
async fn a_bot_hears_of_no_vote_and_is_not_told_who_voted() {
    let world = World::start("poll-secret").await;
    let sent = world.say(json!({"poll": lunch()})).await;
    let mut live = Live::start(&world, POLLS).await;
    live.until_quiet().await;
    let (_, id) = native(&world).await;
    assert_eq!(votes(&world, &id, 0).await, 204);
    assert_eq!(live.until_quiet().await, [""; 0]);
    let path = at(&world, &sent, "answers/1");
    let said = world.refused(("GET", &path), Value::Null, 403, 50001).await;
    let text = said["message"].as_str().unwrap();
    assert!(text.contains("who voted for what is secret"), "{said}");
    assert!(!said.to_string().contains(&world.member_number()));
}

#[tokio::test]
async fn only_its_own_bot_expires_a_poll_and_a_hidden_one_is_unknown() {
    let world = World::start("poll-author").await;
    let sent = world.say(json!({"poll": lunch()})).await;
    // Discord ends nobody else's, however much the bot may manage.
    let (other, _) = make_bot(&world.app, "other", PLAIN | (1 << 3)).await;
    let path = at(&world, &sent, "expire");
    let refused = world.call_as(&other, "POST", &path, Value::Null).await;
    assert_eq!(
        (refused.status.as_u16(), &refused.body["code"]),
        (403, &json!(50005))
    );
    let plain = world.say(json!({"content": "no poll"})).await;
    for (method, rest) in [("POST", "expire"), ("GET", "answers/1")] {
        let path = at(&world, &plain, rest);
        world
            .refused((method, &path), Value::Null, 400, 520_006)
            .await;
    }
    hide(&world, &world.general_uuid).await;
    for (method, rest) in [("POST", "expire"), ("GET", "answers/1")] {
        let path = at(&world, &sent, rest);
        world
            .refused((method, &path), Value::Null, 403, 50001)
            .await;
    }
}

#[tokio::test]
async fn what_a_poll_here_cannot_be_is_refused_at_its_field() {
    let world = World::start("poll-refused").await;
    let with = |key: &str, value: Value| {
        let mut poll = lunch();
        poll[key] = value;
        json!({"poll": poll})
    };
    let answers = |count: usize| json!(vec![json!({"poll_media": {"text": "a"}}); count]);
    let mut decorated = json!({"poll": lunch()});
    decorated["embeds"] = json!([{"title": "x"}]);
    for (field, body) in [
        ("/poll/answers", with("answers", answers(11))),
        ("/poll/answers", with("answers", answers(1))),
        ("/poll/question/text", with("question", json!({"text": ""}))),
        ("/poll/duration", with("duration", json!(769))),
        ("/poll/duration", with("duration", json!(0))),
        ("/poll", json!({"poll": "Lunch?"})),
        ("/poll", decorated),
    ] {
        let said = world
            .refused(("POST", &place(&world)), body, 400, 50035)
            .await;
        let at = said["errors"].pointer(field).unwrap_or(&Value::Null);
        assert!(at["_errors"][0].is_object(), "{field}: {said}");
    }
    let unknown = json!({"poll_media": {"text": "a", "emoji": {"id": "12345", "name": "x"}}});
    let unknown = with("answers", json!([unknown, unknown]));
    world
        .refused(("POST", &place(&world)), unknown, 400, 520_005)
        .await;

    let longest = world.say(with("duration", json!(768))).await;
    assert_eq!(longest["poll"]["results"]["is_finalized"], false);
    let path = format!("{}/{}", place(&world), longest["id"].as_str().unwrap());
    for change in [json!({"poll": lunch()}), json!({"content": "changed"})] {
        world.refused(("PATCH", &path), change, 400, 520_004).await;
    }
}

/// discord.js names a custom emoji by its number alone.
#[tokio::test]
async fn a_custom_emoji_sent_by_its_number_comes_back_with_its_name() {
    let world = World::with("poll-emoji", super::emoji::MANAGES).await;
    let shelf = super::emoji::shelf(&world);
    let made = world
        .call("POST", &shelf, super::emoji::still("blob"))
        .await;
    let id = &made.body["id"];
    let mut poll = lunch();
    poll["answers"][1]["poll_media"]["emoji"] = json!({"id": id});
    let sent = world.say(json!({"poll": poll})).await;
    let shown = &sent["poll"]["answers"][1]["poll_media"];
    assert_eq!(shown["emoji"], json!({"id": id, "name": "blob"}), "{shown}");
}

#[tokio::test]
async fn a_webhook_asks_under_its_own_name() {
    let rights = super::webhooks::MANAGES;
    let world = World::with("poll-hook", rights).await;
    let made = super::webhooks::make(&world, "Kitchen").await;
    let path = format!("{}?wait=true", super::webhooks::address(&made));
    let posted = world.bare("POST", &path, json!({"poll": lunch()})).await;
    assert_eq!(
        posted.body["author"]["username"], "Kitchen",
        "{}",
        posted.body
    );
    let (shown, _) = native(&world).await;
    assert_eq!(shown["webhook_username"], "Kitchen");
    assert_eq!(shown["poll"]["question"], "Lunch?");
}

/// The person's control waits until it is told, and people read above an answer who ran what.
#[tokio::test]
async fn a_poll_that_answers_a_command_counts_as_the_answer() {
    let command = json!({"name": "vote", "description": "x"});
    let mut stage = super::interactions::stage("poll-answer", command).await;
    for (answer, is_poll) in [
        (json!({"content": "words"}), false),
        (json!({"poll": lunch()}), true),
    ] {
        let run = stage.run(json!([]), None).await;
        let told = stage.answer(&run, json!({"type": 4, "data": answer})).await;
        assert_eq!(told.status, 200, "{}", told.body);
        let shown = native(&stage.world).await.0;
        assert_eq!(shown["poll"].is_object(), is_poll, "{shown}");
        let open: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM interactions WHERE answered_at IS NULL")
                .fetch_one(&stage.world.app.pool)
                .await
                .unwrap();
        assert_eq!(open, 0, "the person is told that the bot did not answer");
        assert_eq!(shown["via_command"]["name"], "vote", "{shown}");
    }
}

/// A bot that needs time says so first, and asks afterwards.
#[tokio::test]
async fn a_poll_that_follows_a_deferred_answer_says_who_ran_the_command() {
    let command = json!({"name": "vote", "description": "x"});
    let mut stage = super::interactions::stage("poll-later", command).await;
    let run = stage.run(json!([]), None).await;
    let told = stage.answer(&run, json!({"type": 5})).await;
    assert_eq!(told.status, 200, "{}", told.body);
    let later = stage.webhook(&run);
    let sent = stage
        .world
        .call("POST", &later, json!({"poll": lunch()}))
        .await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    let shown = native(&stage.world).await.0;
    assert!(shown["poll"].is_object(), "{shown}");
    assert_eq!(shown["via_command"]["name"], "vote", "{shown}");
}
