// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a message of Discord means here, and what was said there before the sync began.

use serde_json::{Value, json};
use uuid::Uuid;

use super::world::{Linked, Member, number, until};

/// Two people there: the one who speaks, and the one who has an account here.
const SPEAKER: u64 = 5;
const ANN: u64 = 6;

async fn copied(name: &str) -> (Linked, Member) {
    let link = Linked::for_answers(name).await;
    let ann = link
        .member("ann", Some(link.fake().world().people.id(ANN)))
        .await;
    (link, ann)
}

impl Linked {
    async fn is_meant(&self, who: &Member, there: u64) -> bool {
        let here = self.copy_of(there).await;
        until("the message here", async || self.words(here).await).await;
        self.is_meant_here(who, here).await
    }

    /// It is written down a moment after the message itself.
    async fn until_meant(&self, who: &Member, there: u64) {
        until("somebody to be meant", async || {
            self.is_meant(who, there).await.then_some(())
        })
        .await;
    }

    async fn is_meant_here(&self, who: &Member, id: Uuid) -> bool {
        sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM message_mentions WHERE user_id = ? AND message_id = ?)",
        )
        .bind(who.id)
        .bind(id)
        .fetch_one(&self.side.pool)
        .await
        .unwrap()
    }

    async fn unread(&self, who: &Member, channel: Uuid) -> i64 {
        let path = format!("/channels/{channel}/read");
        let (_, state) = self.ask(who, ("GET", &path), Value::Null).await;
        state["unread"].as_i64().unwrap()
    }
}

/// A message there as Discord tells of it, with the people it woke.
fn waking(link: &Linked, text: &str, woken: &[u64]) -> Value {
    let woken = woken.iter().map(|who| {
        let id = link.fake().world().people.id(*who).to_string();
        json!({ "id": id, "username": "somebody" })
    });
    json!({ "content": text, "mentions": woken.collect::<Vec<_>>() })
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ping_there_of_somebody_here_is_a_mention_here() {
    let (link, ann) = copied("ping-in").await;
    let bob = link.member("bob", None).await;
    link.begin().await;
    let general = link.channel("general");
    let there = link.fake().world().people.id(ANN);
    let ping = waking(&link, &format!("<@{there}> are you there?"), &[ANN]);
    let ping = link.fake().post(general, SPEAKER, ping);
    link.until_meant(&ann, ping).await;
    // A name that somebody has here is no ping of theirs, whatever it looks like.
    let name = link.fake().say(general, SPEAKER, "that was @bob and @ann");
    assert!(!link.is_meant(&bob, name).await);
    assert!(!link.is_meant(&ann, name).await);
    let everyone = link.fake().say(general, SPEAKER, "@everyone look");
    assert!(!link.is_meant(&bob, everyone).await, "it woke nobody there");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_there_to_what_was_sent_from_here_is_a_mention_here() {
    let (link, ann) = copied("ping-answer").await;
    link.begin().await;
    let general = link.channel("general");
    let asked = link.fake().say(general, SPEAKER, "who has the key?");
    let copy = link.copy_of(asked).await;
    link.until_words(copy, Some("who has the key?")).await;
    let here = link.here(general).await;
    let body = json!({ "content": "I do", "reply_to_id": copy, "to_discord": true });
    link.say_in(&ann, here, body).await;
    let sent = until("the answer there", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|one| one["webhook_id"].is_string())
    })
    .await;
    let reply = |to: u64, woken: Value| {
        json!({ "content": "bring it", "type": 19, "mentions": woken,
            "message_reference": { "type": 0, "message_id": to.to_string(), "channel_id": general.to_string() } })
    };
    // Discord wakes nobody for an answer to a webhook.
    let back = link
        .fake()
        .post(general, SPEAKER, reply(number(&sent), json!([])));
    link.until_meant(&ann, back).await;

    // What she wrote there herself, answered there.
    let own = link.fake().say(general, ANN, "written on Discord");
    link.until_words(link.copy_of(own).await, Some("written on Discord"))
        .await;
    let there = link.fake().world().people.id(ANN).to_string();
    let mut value = reply(own, json!([{ "id": there, "username": "somebody" }]));
    value["referenced_message"] = json!({ "author": { "id": there } });
    let back = link.fake().post(general, SPEAKER, value);
    link.until_meant(&ann, back).await;
}

/// What was said between the copy and the sync comes, and nobody finds a wall of news.
#[tokio::test(flavor = "multi_thread")]
async fn what_was_said_before_the_sync_began_is_no_news() {
    let (link, ann) = copied("ping-gap").await;
    let bob = link.member("bob", None).await;
    let (general, other) = (link.channel("general"), link.channel("off-topic"));
    let (here, there) = (link.here(general).await, link.here(other).await);
    // One of them opened the channel before, the other one never did.
    let newest = json!({ "seq": i64::MAX });
    let path = format!("/channels/{here}/read");
    link.ask(&bob, ("PUT", &path), newest).await;
    let number_there = link.fake().world().people.id(ANN);
    for n in 0..150 {
        link.fake().say(general, SPEAKER, &format!("missed {n}"));
        link.fake().say(other, SPEAKER, &format!("missed too {n}"));
    }
    let ping = waking(&link, &format!("<@{number_there}> call me"), &[ANN]);
    let ping = link.fake().post(other, SPEAKER, ping);
    let last = link.fake().say(other, SPEAKER, "never mind");
    // The made-up Discord counts a millisecond for each of them, and was quicker than that.
    until("all of it to be past", async || {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
        (now.unwrap().as_millis() as u64 > (last >> 22) + 1_420_070_400_000).then_some(())
    })
    .await;
    let mut events = link.side.state.hub.subscribe();
    link.begin().await;
    assert_eq!(
        link.words(link.copy_of(last).await).await.as_deref(),
        Some("never mind")
    );
    assert_eq!(link.unread(&ann, here).await, 0);
    assert_eq!(link.unread(&bob, here).await, 0);
    assert_eq!(link.unread(&bob, there).await, 0);
    // Whom it calls finds that one message, and what came after it.
    assert_eq!(link.unread(&ann, there).await, 2);
    link.until_meant(&ann, ping).await;
    let mut frames = 0;
    while let Ok(event) = events.try_recv() {
        let is_new = matches!(
            event,
            slimm_server::hub::Event::Message(slimm_server::hub::MessageEvent::Created { .. })
        );
        frames += usize::from(is_new);
    }
    assert_eq!(frames, 0, "open clients read it at the end, at once");

    // What is said from now on is news again.
    let now = link.fake().say(general, SPEAKER, "hello again");
    let copy = link.copy_of(now).await;
    link.until_words(copy, Some("hello again")).await;
    assert_eq!(link.unread(&bob, here).await, 1);
    link.settled().await;
}
