// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything about a message besides its words.

use serde_json::json;

use super::world::{Linked, number, until};

const THUMB: &str = "\u{1f44d}";

#[tokio::test(flavor = "multi_thread")]
async fn replies_find_what_they_answer() {
    let link = Linked::new("link-replies").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let question = link.fake().say(general, 5, "who is there?");
    let copy = link.copy_of(question).await;
    link.until_words(copy, Some("who is there?")).await;

    let here = link.here(general).await;
    let parts = json!({ "content": "me", "reply_to_id": copy });
    link.say_in(&ann, here, parts).await;
    let answer = until("the answer", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|m| m["content"].as_str().is_some_and(|c| c.ends_with("\nme")))
    })
    .await;
    let words = answer["content"].as_str().unwrap();
    assert!(
        words.starts_with("-# [Reply to]") && words.contains(&question.to_string()),
        "{words}"
    );

    let mine = link.say(&ann, general, "ask me").await;
    let there = link.there(general, "ask me").await;
    let reply = json!({ "content": "why?", "type": 19, "referenced_message": there,
        "message_reference": { "type": 0, "channel_id": general.to_string(), "message_id": there["id"] } });
    let reply = link.copy_of(link.fake().post(general, 5, reply)).await;
    link.until_words(reply, Some("why?")).await;
    let to: Option<uuid::Uuid> =
        sqlx::query_scalar("SELECT reply_to_id FROM messages WHERE id = ?")
            .bind(reply)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    assert_eq!(to, Some(mine));
}

async fn counts(link: &Linked, id: uuid::Uuid) -> i64 {
    sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM reactions WHERE message_id = ?1)
              + COALESCE((SELECT SUM(count) FROM imported_reactions WHERE message_id = ?1), 0)",
    )
    .bind(id)
    .fetch_one(&link.side.pool)
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn reactions_are_counted_there_and_shown_by_the_bot() {
    let link = Linked::new("link-reactions").await;
    let general = link.channel("general");
    let (ann, ben) = (
        link.member("ann", None).await,
        link.member("ben", None).await,
    );
    let bot = link.fake().world().people.id(1);
    let person = link.fake().world().people.id(5);
    let said = link.fake().say(general, 5, "react to me");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("react to me")).await;

    link.fake().react((general, said), person, THUMB, true);
    until("one there", async || {
        (counts(&link, copy).await == 1).then_some(())
    })
    .await;
    link.react(&ann, copy, THUMB, true).await;
    link.react(&ben, copy, THUMB, true).await;
    until("the bot's", async || {
        link.fake()
            .reactors(general, said, THUMB)
            .contains(&bot)
            .then_some(())
    })
    .await;
    link.settled().await;
    assert_eq!(
        counts(&link, copy).await,
        3,
        "the bot's own is not counted here"
    );
    link.react(&ann, copy, THUMB, false).await;
    link.settled().await;
    assert!(link.fake().reactors(general, said, THUMB).contains(&bot));
    link.react(&ben, copy, THUMB, false).await;
    until("the bot's to go", async || {
        (!link.fake().reactors(general, said, THUMB).contains(&bot)).then_some(())
    })
    .await;
    link.fake().react((general, said), person, THUMB, false);
    until("none here", async || {
        (counts(&link, copy).await == 0).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn pins_cross_both_ways() {
    let link = Linked::new("link-pins").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    let said = link.fake().say(general, 5, "keep this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("keep this")).await;
    let pinned = async |id: uuid::Uuid| -> bool {
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM pinned_messages WHERE message_id = ?)")
            .bind(id)
            .fetch_one(&link.side.pool)
            .await
            .unwrap()
    };
    link.fake().set_pin(general, said, true);
    until("a pin here", async || pinned(copy).await.then_some(())).await;
    link.fake().set_pin(general, said, false);
    until("no pin here", async || (!pinned(copy).await).then_some(())).await;

    let mine = link.say(&keeper, general, "and this").await;
    let there = number(&link.there(general, "and this").await);
    link.pin(&keeper, (general, mine), true).await;
    until("a pin there", async || {
        (link.fake().message(general, there)?["pinned"] == true).then_some(())
    })
    .await;
    link.settled().await;
    assert!(pinned(mine).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn only_somebody_with_the_right_there_wakes_everyone() {
    let link = Linked::new("link-everyone").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "@everyone look").await;
    let there = until("the message", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|m| m["content"].as_str().is_some_and(|c| c.contains("look")))
    })
    .await;
    assert_eq!(there["mention_everyone"], false, "{there}");

    // Who runs this Space does not run that server.
    let keeper = link.keeper().await;
    link.say(&keeper, general, "@everyone hear").await;
    let there = until("the second message", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|m| m["content"].as_str().is_some_and(|c| c.contains("hear")))
    })
    .await;
    assert_eq!(there["mention_everyone"], false, "{there}");
}

#[tokio::test(flavor = "multi_thread")]
async fn threads_open_on_the_other_side() {
    let link = Linked::new("link-threads").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;

    // Opened there, on a message of ours.
    link.say(&ann, general, "discuss this").await;
    let there = number(&link.there(general, "discuss this").await);
    link.fake()
        .open_thread(general, Some(there), "a discussion");
    link.fake().announce_channel(there);
    let inside = link.fake().say(there, 5, "in the thread");
    link.until_words(link.copy_of(inside).await, Some("in the thread"))
        .await;

    // Opened here, on a message of theirs.
    let said = link.fake().say(general, 6, "and this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("and this")).await;
    let path = format!(
        "/channels/{}/messages/{copy}/thread",
        link.here(general).await
    );
    let (status, thread) = link.ask(&ann, ("POST", &path), json!({})).await;
    assert!(status.is_success(), "{status} {thread}");
    let thread = thread["id"].as_str().unwrap().parse().unwrap();
    link.say_in(&ann, thread, json!({ "content": "from the thread here" }))
        .await;
    let _ = link.there(said, "from the thread here").await;

    // A post in a forum from there, and an answer from here.
    let forum = link.channel("questions");
    let post = link.fake().open_thread(forum, None, "how do I?");
    link.fake().announce_channel(post);
    let first = link.fake().say_as(Some(post), (post, 5), "like this?");
    link.until_words(link.copy_of(first).await, Some("like this?"))
        .await;
    let post_here = link.here(post).await;
    link.say_in(&ann, post_here, json!({ "content": "yes" }))
        .await;
    let _ = link.there(post, "yes").await;
}
