// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Requests and answers that take their time while something newer happens.

use std::time::Duration;

use serde_json::json;
use uuid::Uuid;

use super::world::{Linked, Member, until};

/// The process dies right after the request for a message has left, which lands only when the
/// test says so.
pub async fn dies_while_sending(link: &Linked, who: &Member, text: &str) -> Uuid {
    let general = link.channel("general");
    let asked = || link.fake().asked().get("webhooks/x").copied();
    let before = asked();
    link.fake().faults().change(|plan| plan.latency_ms = 6_000);
    let id = link.say(who, general, text).await;
    // Written down is not enough: by then it could still go out after the delay is over.
    until("the request to reach Discord", async || {
        (asked() != before).then_some(())
    })
    .await;
    link.links().halt().await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    let there = link.words_there(general);
    assert!(there.iter().all(|one| one != text), "it died too late");
    id
}

fn lands(link: &Linked, text: &str) {
    let hook = link.fake().webhooks().remove(0);
    let body = json!({ "content": text, "username": "ann (slim-m)" });
    link.fake().post_through(&hook, body);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_request_that_arrives_after_the_crash_does_not_post_twice() {
    let mut link = Linked::new("link-late").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    dies_while_sending(&link, &ann, "the second").await;
    link.restart().await;
    lands(&link, "the second");
    link.settled().await;
    assert_eq!(
        link.words_there(link.channel("general")),
        ["the first", "the second"]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_deleted_on_its_way_there_does_not_stay() {
    let mut link = Linked::new("link-late-delete").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "before").await;
    link.there(general, "before").await;
    let id = dies_while_sending(&link, &ann, "oops").await;
    link.delete(&ann, (general, id)).await;
    lands(&link, "oops");
    link.restart().await;
    link.settled().await;
    assert_eq!(link.words_there(link.channel("general")), ["before"]);
    let here = "SELECT COUNT(*) FROM messages WHERE content = 'oops'";
    assert_eq!(link.side.count(here).await, 0, "it came back");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_old_answer_does_not_undo_a_new_event() {
    let link = Linked::new("link-late-answer").await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "first");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("first")).await;

    link.fake().faults().change(|plan| plan.answer_ms = 800);
    let asked = || link.fake().asked().get("channels/messages/x").copied();
    let before = asked();
    sqlx::query("INSERT INTO discord_link_notes (snowflake, channel, is_gone, created_at) VALUES (?, ?, 0, 0)")
        .bind(said as i64)
        .bind(general as i64)
        .execute(&link.side.pool)
        .await
        .unwrap();
    until("it to be read again", async || {
        (asked() != before).then_some(())
    })
    .await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    link.fake().say_anew(general, said, "second");
    link.fake().set_pin(general, said, true);
    link.until_words(copy, Some("second")).await;
    until("the note to be dealt with", async || {
        let left = "SELECT COUNT(*) FROM discord_link_notes";
        (link.side.count(left).await == 0).then_some(())
    })
    .await;
    assert_eq!(link.words(copy).await.as_deref(), Some("second"));
    let pinned: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM pinned_messages WHERE message_id = ?")
            .bind(copy)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    let there = link.fake().message(general, said).unwrap();
    assert_eq!(there["pinned"], true);
    assert_eq!(pinned, 1, "the pin stays as well");
}

pub async fn thumbs(link: &Linked, id: Uuid) -> i64 {
    sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM reactions WHERE message_id = ?1)
              + COALESCE((SELECT SUM(count) FROM imported_reactions WHERE message_id = ?1), 0)",
    )
    .bind(id)
    .fetch_one(&link.side.pool)
    .await
    .unwrap()
}

/// Many channels take long to read, and the event waits all that time.
#[tokio::test(flavor = "multi_thread")]
async fn a_reaction_counted_long_before_its_event_counts_once() {
    let link = Linked::new("link-late-reaction").await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "like this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("like this")).await;

    link.fake().faults().change(|plan| plan.latency_ms = 1_700);
    let asked = || link.fake().asked().get("guilds/channels").copied();
    let before = asked();
    link.fake().log().cut(true);
    until("what was missed to be read", async || {
        (asked() != before).then_some(())
    })
    .await;
    link.fake().react((general, said), 12, "\u{1f44d}", true);
    link.settled().await;
    assert_eq!(thumbs(&link, copy).await, 1);
}

/// The process that counted it is gone, and with it what it knew.
#[tokio::test(flavor = "multi_thread")]
async fn a_reaction_that_is_sent_again_after_a_restart_counts_once() {
    let mut link = Linked::new("link-replayed-reaction").await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "like this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("like this")).await;
    link.settled().await;
    link.links().halt().await;
    link.fake().react((general, said), 12, "\u{1f44d}", true);
    sqlx::query("INSERT INTO imported_reactions (message_id, emoji, count) VALUES (?, ?, 1)")
        .bind(copy)
        .bind("\u{1f44d}")
        .execute(&link.side.pool)
        .await
        .unwrap();
    link.restart().await;
    link.settled().await;
    assert_eq!(thumbs(&link, copy).await, 1);
}

/// Something here does not take what Discord says, for longer than an event is tried.
#[tokio::test(flavor = "multi_thread")]
async fn what_did_not_fit_is_made_up_for() {
    let link = Linked::new("link-did-not-fit").await;
    let general = link.channel("general");
    let said = super::gaps::talk(&link, general, 3).await;
    // The second look would find it as well, but there is none until the next gap.
    link.swept().await;
    link.settled().await;
    let run = async |sql: &str| {
        let sql = sqlx::AssertSqlSafe(sql.to_owned());
        sqlx::query(sql).execute(&link.side.pool).await.unwrap();
    };
    let noted = "SELECT COUNT(*) FROM discord_link_notes";
    run("CREATE TRIGGER no_delete BEFORE UPDATE OF deleted_at ON messages BEGIN SELECT RAISE(ABORT, 'no'); END")
        .await;
    link.fake().delete_many(general, &said);
    until("the deletes to be noted", async || {
        (link.side.count(noted).await == 3).then_some(())
    })
    .await;
    run("DROP TRIGGER no_delete").await;
    for id in said {
        link.until_words(link.copy_of(id).await, None).await;
    }
    run("CREATE TRIGGER no_poison BEFORE INSERT ON messages WHEN NEW.content = 'poison' BEGIN SELECT RAISE(ABORT, 'no'); END")
        .await;
    let poison = link.fake().say(general, 5, "poison");
    until("the message to be noted", async || {
        (link.side.count(noted).await == 1).then_some(())
    })
    .await;
    run("DROP TRIGGER no_poison").await;
    link.until_words(link.copy_of(poison).await, Some("poison"))
        .await;
}
