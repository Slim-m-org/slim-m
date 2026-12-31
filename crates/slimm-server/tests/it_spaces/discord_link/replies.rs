// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the app offers: everything of Discord comes here, and of what is said here only an
//! answer that its author sends there.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::{Event, MessageEvent};
use uuid::Uuid;

use super::world::{Linked, Member, number, until};

const OUTBOX: &str = "SELECT COUNT(*) FROM discord_link_outbox";
const MESSAGES: &str = "SELECT COUNT(*) FROM messages";

/// Somebody here who is the sixth person there.
async fn with_ann(name: &str) -> (Linked, Member) {
    let link = Linked::for_answers(name).await;
    let ann = link
        .member("ann", Some(link.fake().world().people.id(6)))
        .await;
    link.begin().await;
    (link, ann)
}

/// Something that the fifth person says there, as it is here.
async fn said(link: &Linked, channel: u64, text: &str) -> (u64, Uuid) {
    let there = link.fake().say(channel, 5, text);
    let here = link.copy_of(there).await;
    until("it to be here", async || link.words(here).await).await;
    (there, here)
}

impl Linked {
    async fn messages(&self, who: &Member, channel: u64) -> Vec<Value> {
        let path = format!("/channels/{}/messages", self.here(channel).await);
        let (status, page) = self.ask(who, ("GET", &path), Value::Null).await;
        assert!(status.is_success(), "{page}");
        let all = page.as_array().or(page["messages"].as_array());
        all.unwrap().clone()
    }

    async fn shown(&self, who: &Member, channel: u64, id: Uuid) -> Value {
        let mut all = self.messages(who, channel).await.into_iter();
        all.find(|one| one["id"] == json!(id)).unwrap()
    }

    async fn sync_of(&self, who: &Member, channel: u64) -> Value {
        let id = json!(self.here(channel).await);
        let (_, all) = self.ask(who, ("GET", "/channels"), Value::Null).await;
        let all = all.as_array().unwrap().iter();
        let found = all.clone().find(|one| one["id"] == id);
        found.unwrap()["discord_sync"].clone()
    }

    /// Sends an answer to Discord as a client does, and returns what the server says.
    async fn try_answer(
        &self,
        who: &Member,
        (channel, id): (u64, Uuid),
        (to, text): (Option<Uuid>, &str),
    ) -> (StatusCode, Value) {
        let path = format!("/channels/{}/messages", self.here(channel).await);
        let body = json!({ "id": id, "content": text, "reply_to_id": to, "to_discord": true,
            "mention_reply": true });
        self.ask(who, ("POST", &path), body).await
    }

    pub(super) async fn answer(
        &self,
        who: &Member,
        channel: u64,
        (to, text): (Uuid, &str),
    ) -> Uuid {
        let id = Uuid::now_v7();
        let (status, answer) = self.try_answer(who, (channel, id), (Some(to), text)).await;
        assert_eq!(status, StatusCode::OK, "{answer}");
        assert_eq!(answer["sent_to_discord"], "waiting", "{answer}");
        id
    }

    async fn until_sent(&self, who: &Member, (channel, id): (u64, Uuid), state: &str) {
        until(&format!("an answer to be {state}"), async || {
            let shown = self.shown(who, channel, id).await;
            (shown["sent_to_discord"] == state).then_some(())
        })
        .await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_that_is_said_here_goes_there_by_itself() {
    let (link, ann) = with_ann("sync-stays-here").await;
    let general = link.channel("general");
    let here = link.here(general).await;
    let (there, copy) = said(&link, general, "a question").await;
    let mine = link.say(&ann, general, "only for us").await;
    let answer = json!({ "content": "an answer for us", "reply_to_id": copy });
    link.say_in(&ann, here, answer).await;
    link.rewrite(&ann, (general, mine), "still only for us")
        .await;
    link.react(&ann, copy, "\u{1F44D}", true).await;
    let keeper = link.keeper().await;
    link.pin(&keeper, (general, copy), true).await;
    link.delete(&ann, (general, mine)).await;
    let path = format!("/channels/{here}");
    let renamed = link
        .ask(&keeper, ("PATCH", &path), json!({ "name": "renamed-here" }))
        .await;
    assert_eq!(renamed.0, StatusCode::OK, "{}", renamed.1);
    let made = json!({ "id": Uuid::now_v7(), "name": "only-here", "kind": "text" });
    let made = link.ask(&keeper, ("POST", "/channels"), made).await;
    assert_eq!(made.0, StatusCode::OK, "{}", made.1);
    assert_eq!(link.side.count(OUTBOX).await, 0, "nothing even waits");
    link.heard(general).await;
    link.settled().await;
    assert_eq!(link.words_there(general), ["a question", "and on it goes"]);
    assert!(link.fake().webhooks().is_empty());
    let first = link.fake().message(general, there).unwrap();
    assert!(first["reactions"].as_array().is_none_or(Vec::is_empty));
    assert_ne!(first["pinned"], true);
    assert!(link.fake().made().is_empty(), "no channel was made there");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_goes_there_with_its_edits_and_its_delete() {
    let (link, ann) = with_ann("sync-answer").await;
    let general = link.channel("general");
    let (there, copy) = said(&link, general, "who has the key?").await;
    let mut events = link.side.state.hub.subscribe();
    let mine = link.answer(&ann, general, (copy, "I do")).await;
    link.until_sent(&ann, (general, mine), "sent").await;
    let is_told = async {
        loop {
            let event = events.recv().await.unwrap();
            if let Event::Message(MessageEvent::Edited { message, .. }) = event
                && message.id.0 == mine
            {
                break;
            }
        }
    };
    tokio::time::timeout(super::world::PATIENCE, is_told)
        .await
        .expect("open clients hear that it was sent");

    let sent = link.new_there(general).pop().unwrap();
    let words = sent["content"].as_str().unwrap();
    let (guild, asked) = (link.fake().world().guild, link.fake().world().people.id(5));
    let line = format!(
        "-# [Reply to](https://discord.com/channels/{guild}/{general}/{there}) <@{asked}>: who has the key?\nI do"
    );
    assert_eq!(words, line);
    let name = sent["author"]["username"].as_str().unwrap();
    assert!(!name.contains("slim-m") && name != "ann", "{name}");
    let pings = json!({ "parse": [], "users": [asked.to_string()] });
    assert_eq!(sent["made_up_allowed_mentions"], pings);

    link.rewrite(&ann, (general, mine), "I had it").await;
    until("the edit there", async || {
        let now = link.fake().message(general, number(&sent)).unwrap();
        now["content"]
            .as_str()
            .unwrap()
            .ends_with("\nI had it")
            .then_some(())
    })
    .await;
    link.delete(&ann, (general, mine)).await;
    until("the delete there", async || {
        link.fake().is_deleted(number(&sent)).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_calls_nobody_but_the_one_it_answers() {
    let (link, ann) = with_ann("sync-one-ping").await;
    let general = link.channel("general");
    link.fake().set_everyone(u64::MAX >> 14);
    let other = link.fake().world().people.id(7);
    let (_, copy) = said(&link, general, &format!("ask <@{other}> @everyone")).await;
    let text = format!(
        "@everyone @here <@{other}> <@&{}>",
        link.fake().world().guild
    );
    let mine = link.answer(&ann, general, (copy, &text)).await;
    link.until_sent(&ann, (general, mine), "sent").await;
    let sent = link.new_there(general).pop().unwrap();
    let asked = link.fake().world().people.id(5).to_string();
    assert_eq!(sent["mention_everyone"], false, "{sent}");
    assert_eq!(sent["mention_roles"], json!([]), "{sent}");
    let called: Vec<_> = sent["mentions"].as_array().unwrap().iter().collect();
    assert_eq!(called.len(), 1, "{sent}");
    assert_eq!(called[0]["id"], asked);
}

/// The switch that every reply has counts there as well, also for a later edit.
#[tokio::test(flavor = "multi_thread")]
async fn an_answer_with_its_ping_switched_off_calls_nobody() {
    let (link, ann) = with_ann("sync-no-ping").await;
    let general = link.channel("general");
    let asked = link.fake().world().people.id(5);
    let (_, copy) = said(&link, general, "a question").await;
    let path = format!("/channels/{}/messages", link.here(general).await);
    let text = format!("for later <@{asked}>");
    for switch in [json!({ "mention_reply": false }), json!({})] {
        let mine = Uuid::now_v7();
        let mut body = json!({ "id": mine, "content": text, "reply_to_id": copy,
            "to_discord": true });
        let more = switch.as_object().unwrap().clone();
        body.as_object_mut().unwrap().extend(more);
        let (status, answer) = link.ask(&ann, ("POST", &path), body).await;
        assert_eq!(status, StatusCode::OK, "{answer}");
        link.until_sent(&ann, (general, mine), "sent").await;
        let calls_nobody = |sent: &Value| {
            assert_eq!(sent["mentions"], json!([]), "{sent}");
            assert_eq!(sent["mention_everyone"], false, "{sent}");
        };
        let sent = link.new_there(general).pop().unwrap();
        calls_nobody(&sent);
        // It still says whom it answers.
        assert!(sent["content"].as_str().unwrap().contains("Reply to"));
        link.rewrite(&ann, (general, mine), &format!("{text}, or now"))
            .await;
        until("the edit there", async || {
            let sent = link.new_there(general).pop().unwrap();
            let is_new = sent["content"].as_str().unwrap().ends_with(", or now");
            is_new.then(|| calls_nobody(&sent))
        })
        .await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn what_cannot_go_there_is_refused_and_not_stored() {
    let (link, ann) = with_ann("sync-refused").await;
    let general = link.channel("general");
    let (_, copy) = said(&link, general, "a question").await;
    let bob = link.member("bob", None).await;
    let mine = link.say(&ann, general, "something of my own").await;
    let old: Uuid = sqlx::query_scalar(
        "SELECT m.id FROM messages m JOIN channels c ON c.id = m.channel_id
          WHERE c.id = ? AND m.deleted_at IS NULL ORDER BY m.seq LIMIT 1",
    )
    .bind(link.here(general).await)
    .fetch_one(&link.side.pool)
    .await
    .unwrap();
    let before = link.side.count(MESSAGES).await;
    let refused = async |who: &Member, to: Option<Uuid>, code: &str| {
        let sent = link.try_answer(who, (general, Uuid::now_v7()), (to, "hello"));
        let (status, answer) = sent.await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{answer}");
        assert_eq!(answer["code"], code, "{answer}");
    };
    refused(&ann, None, "not_on_discord").await;
    refused(&ann, Some(mine), "not_on_discord").await;
    refused(&ann, Some(old), "not_on_discord").await;
    refused(&bob, Some(copy), "discord_account_needed").await;
    link.set_mode(general, "in").await;
    refused(&ann, Some(copy), "not_on_discord").await;
    link.set_mode(general, "replies").await;
    link.links().pause(&link.side.state).await.unwrap();
    refused(&ann, Some(copy), "not_on_discord").await;
    assert_eq!(link.side.count(MESSAGES).await, before);
    assert_eq!(link.side.count(OUTBOX).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_that_does_not_get_there_says_so_and_can_be_sent_again() {
    let (link, ann) = with_ann("sync-again").await;
    let general = link.channel("general");
    let (_, copy) = said(&link, general, "a question").await;
    link.fake().faults().change(|plan| plan.no_webhooks = true);
    let mine = link.answer(&ann, general, (copy, "an answer")).await;
    link.until_sent(&ann, (general, mine), "refused").await;
    // The bot may not write there, so nobody is offered it any more.
    until("the channel to only read", async || {
        (link.sync_of(&ann, general).await == "in").then_some(())
    })
    .await;
    let (status, again) = link
        .try_answer(&ann, (general, mine), (Some(copy), "an answer"))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(again["sent_to_discord"], "refused", "{again}");

    link.fake().faults().change(|plan| plan.no_webhooks = false);
    link.set_mode(general, "off").await;
    link.set_mode(general, "replies").await;
    until("answers to be possible", async || {
        (link.sync_of(&ann, general).await == "replies").then_some(())
    })
    .await;
    let (_, again) = link
        .try_answer(&ann, (general, mine), (Some(copy), "an answer"))
        .await;
    assert_eq!(again["sent_to_discord"], "waiting", "{again}");
    link.until_sent(&ann, (general, mine), "sent").await;
    assert_eq!(link.new_there(general).len(), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_may_not_write_there_sends_no_answer_there() {
    let (link, ann) = with_ann("sync-may-not").await;
    let general = link.channel("general");
    let (_, copy) = said(&link, general, "a question").await;
    const VIEW_AND_HISTORY: u64 = 1 << 10 | 1 << 16;
    // An administrator here is nobody special there.
    let keeper: Uuid = sqlx::query_scalar("SELECT id FROM roles WHERE name = 'keeper'")
        .fetch_one(&link.side.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO member_roles (user_id, role_id) VALUES (?, ?)")
        .bind(ann.id)
        .bind(keeper)
        .execute(&link.side.pool)
        .await
        .unwrap();
    link.fake().set_everyone(VIEW_AND_HISTORY);
    link.fake().announce_role(link.fake().world().guild);
    link.heard(general).await;
    let mine = link.answer(&ann, general, (copy, "let me in")).await;
    link.until_sent(&ann, (general, mine), "refused").await;
    assert!(
        link.words_there(general)
            .iter()
            .all(|said| !said.contains("let me in"))
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn every_way_to_read_a_message_says_whether_it_is_there() {
    let (link, ann) = with_ann("sync-every-way").await;
    let general = link.channel("general");
    let here = link.here(general).await;
    let (_, copy) = said(&link, general, "a peculiar question").await;
    let mine = link
        .answer(&ann, general, (copy, "a peculiar answer"))
        .await;
    link.until_sent(&ann, (general, mine), "sent").await;
    let keeper = link.keeper().await;
    for id in [copy, mine] {
        link.pin(&keeper, (general, id), true).await;
    }
    let find = |all: &Value, id: Uuid| {
        fn walk(at: &Value, id: &Value) -> Option<Value> {
            match at {
                Value::Object(all) if all.get("id") == Some(id) && all.contains_key("content") => {
                    Some(at.clone())
                }
                Value::Object(all) => all.values().find_map(|one| walk(one, id)),
                Value::Array(all) => all.iter().find_map(|one| walk(one, id)),
                _ => None,
            }
        }
        walk(all, &json!(id)).unwrap_or_else(|| panic!("{id} is not in {all}"))
    };
    let ways = [
        format!("/channels/{here}/messages"),
        format!("/channels/{here}/pins"),
        "/search/messages?q=peculiar".to_owned(),
    ];
    for path in ways {
        let (status, all) = link.ask(&ann, ("GET", &path), Value::Null).await;
        assert!(status.is_success(), "{path}: {all}");
        assert_eq!(find(&all, copy)["on_discord"], true, "{path}");
        assert_eq!(find(&all, copy)["sent_to_discord"], Value::Null, "{path}");
        assert_eq!(find(&all, mine)["sent_to_discord"], "sent", "{path}");
        assert_eq!(find(&all, mine)["on_discord"], Value::Null, "{path}");
    }
    let path = format!("/channels/{here}/messages/{mine}");
    let (_, one) = link.ask(&ann, ("GET", &path), Value::Null).await;
    assert_eq!(one["sent_to_discord"], "sent", "{one}");
    let (_, edited) = link
        .ask(&ann, ("PATCH", &path), json!({ "content": "better" }))
        .await;
    assert_eq!(edited["sent_to_discord"], "sent", "{edited}");
    link.links().pause(&link.side.state).await.unwrap();
    assert_eq!(
        link.shown(&ann, general, copy).await["on_discord"],
        Value::Null
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pin_of_a_member_here_is_not_taken_down_by_discord() {
    let (link, ann) = with_ann("sync-pins").await;
    let general = link.channel("general");
    let (there, copy) = said(&link, general, "worth keeping").await;
    let keeper = link.keeper().await;
    link.pin(&keeper, (general, copy), true).await;
    // Every update of a message says that it is not pinned there.
    link.fake()
        .say_anew(general, there, "worth keeping, really");
    link.until_words(copy, Some("worth keeping, really")).await;
    let path = format!("/channels/{}/pins", link.here(general).await);
    let count = async || {
        let (_, pins) = link.ask(&ann, ("GET", &path), Value::Null).await;
        pins.to_string().matches("worth keeping, really").count()
    };
    assert_eq!(count().await, 1);
    // One that came from there goes as it came.
    let (other, _) = said(&link, general, "pinned there").await;
    let pinned = "SELECT COUNT(*) FROM pinned_messages WHERE pinned_by IS NULL";
    let before = link.side.count(pinned).await;
    link.fake().set_pin(general, other, true);
    until("the pin", async || {
        (link.side.count(pinned).await == before + 1).then_some(())
    })
    .await;
    link.fake().set_pin(general, other, false);
    until("no pin", async || {
        (link.side.count(pinned).await == before).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn everybody_learns_whether_they_can_answer_and_only_administrators_more() {
    let (link, ann) = with_ann("sync-status").await;
    let general = link.channel("general");
    let bob = link.member("bob", None).await;
    let keeper = link.keeper().await;
    let show = async |who: &Member| link.ask(who, ("GET", "/discord-link"), Value::Null).await.1;
    let seen = show(&ann).await;
    assert_eq!(
        (&seen["can_reply"], &seen["link"]),
        (&json!(true), &Value::Null)
    );
    let seen = show(&bob).await;
    assert_eq!(
        (&seen["can_reply"], &seen["link"]),
        (&json!(false), &Value::Null)
    );
    said(&link, general, "something new").await;
    let seen = show(&keeper).await;
    assert_eq!(seen["can_reply"], false);
    assert_eq!(seen["link"]["mode"], "replies");
    assert_eq!(seen["link"]["catching_up"], 0);
    assert_eq!(seen["link"]["reachable"], true);
    assert!(
        seen["link"]["last_message_at"]
            .as_i64()
            .is_some_and(|at| at > 0)
    );

    let path = format!("/discord-link/channels/{}", link.here(general).await);
    for mode in ["both", "out", "sideways"] {
        let (status, _) = link
            .ask(&keeper, ("PUT", &path), json!({ "mode": mode }))
            .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{mode}");
        let all = ("PUT", "/discord-link/options");
        let (status, _) = link.ask(&keeper, all, json!({ "mode": mode })).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{mode}");
    }
    let random = link.channel("off-topic");
    link.set_mode(random, "off").await;
    let all = ("PUT", "/discord-link/options");
    let (status, seen) = link.ask(&keeper, all, json!({ "mode": "in" })).await;
    assert_eq!((status, &seen["mode"]), (StatusCode::OK, &json!("in")));
    assert_eq!(link.sync_of(&ann, general).await, "in");
    assert_eq!(
        link.sync_of(&ann, random).await,
        Value::Null,
        "left out stays out"
    );
    let (status, _) = link.ask(&keeper, all, json!({ "mode": "replies" })).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(link.sync_of(&ann, general).await, "replies");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_in_a_thread_goes_into_the_thread() {
    let (link, ann) = with_ann("sync-thread").await;
    let general = link.channel("general");
    let thread = link.fake().open_thread(general, None, "details");
    link.fake().announce_channel(thread);
    let (_, copy) = said(&link, thread, "in the thread").await;
    // Until it hangs off a message nobody sees it.
    let path = format!("/channels/{}/messages", link.here(thread).await);
    until("the thread to be seen", async || {
        let page = link.ask(&ann, ("GET", &path), Value::Null).await;
        page.0.is_success().then_some(())
    })
    .await;
    let mine = link.answer(&ann, thread, (copy, "here too")).await;
    link.until_sent(&ann, (thread, mine), "sent").await;
    let words = link.words_there(thread);
    assert!(words.last().unwrap().ends_with("\nhere too"), "{words:?}");
}

/// One member alone cannot fill the line of a channel, or the answers of the others would wait
/// behind theirs until they are refused.
#[tokio::test(flavor = "multi_thread")]
async fn one_member_does_not_take_the_pace_of_all() {
    let link = Linked::for_answers("sync-share").await;
    let person = |n| Some(link.fake().world().people.id(n));
    let ann = link.member("ann", person(6)).await;
    let bob = link.member("bob", person(8)).await;
    link.begin().await;
    let general = link.channel("general");
    let (_, copy) = said(&link, general, "a question").await;
    let long = "so many words in one line\n".repeat(150);
    let mut sent = 0;
    let (status, answer) = loop {
        let id = Uuid::now_v7();
        let (status, answer) = link
            .try_answer(&ann, (general, id), (Some(copy), &long))
            .await;
        if status != StatusCode::OK {
            break (status, answer);
        }
        sent += 1;
    };
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{answer}");
    assert!((4..=6).contains(&sent), "{sent} answers of two parts");
    link.answer(&bob, general, (copy, "a short one")).await;
    // What stays here is not counted.
    link.say(&ann, general, "only here").await;
}

/// Which account somebody linked is nobody's business on a server they are not on.
#[tokio::test(flavor = "multi_thread")]
async fn an_answer_names_only_people_of_that_server() {
    let link = Linked::for_answers("sync-names").await;
    let id = |n| link.fake().world().people.id(n);
    let ann = link.member("ann", Some(id(6))).await;
    link.member("bob", Some(id(8))).await;
    link.member("cat", Some(id(9))).await;
    link.begin().await;
    let general = link.channel("general");
    link.fake().leave(9);
    // Dealt with after that.
    let (_, copy) = said(&link, general, "a question").await;
    let mine = link.answer(&ann, general, (copy, "ask @bob or @cat")).await;
    link.until_sent(&ann, (general, mine), "sent").await;
    let sent = link.new_there(general).pop().unwrap();
    let words = sent["content"].as_str().unwrap();
    let wanted = format!("ask <@{}> or @cat", id(8));
    assert!(words.ends_with(&wanted), "{words}");
}
