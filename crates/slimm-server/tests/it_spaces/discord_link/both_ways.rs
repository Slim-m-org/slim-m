// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is said on one side appears once on the other, and changes and goes there as well.

use std::time::Duration;

use serde_json::json;

use super::world::{Linked, number, until};

const A_MOMENT: Duration = Duration::from_millis(600);

#[tokio::test(flavor = "multi_thread")]
async fn words_cross_once_in_both_directions() {
    let link = Linked::new("link-words").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;

    let said = link.fake().say(general, 5, "hello from there");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("hello from there")).await;
    link.fake().say_anew(general, said, "changed there");
    link.until_words(copy, Some("changed there")).await;

    let mine = link.say(&ann, general, "hello from here").await;
    let there = link.there(general, "hello from here").await;
    assert_eq!(there["author"]["username"], "ann (slim-m)");
    assert!(there["webhook_id"].is_string());
    link.rewrite(&ann, (general, mine), "changed here").await;
    let changed = link.there(general, "changed here").await;
    assert_eq!(changed["id"], there["id"]);

    tokio::time::sleep(A_MOMENT).await;
    link.settled().await;
    assert_eq!(link.new_there(general).len(), 2, "nothing came back");
    let here = "SELECT COUNT(*) FROM messages WHERE seq >= 1099511627776 AND deleted_at IS NULL";
    assert_eq!(link.side.count(here).await, 2, "nothing came back");

    link.fake().delete(general, said);
    link.until_words(copy, None).await;
    link.delete(&ann, (general, mine)).await;
    until("the delete there", async || {
        link.fake().is_deleted(number(&there)).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delete_there_takes_ours_and_a_moderator_here_takes_theirs() {
    let link = Linked::new("link-deletes").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let keeper = link.keeper().await;

    let mine = link.say(&ann, general, "soon gone").await;
    let there = link.there(general, "soon gone").await;
    link.fake().delete(general, number(&there));
    link.until_words(mine, None).await;

    let said = link.fake().say(general, 6, "not allowed");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("not allowed")).await;
    link.delete(&keeper, (general, copy)).await;
    until("the delete there", async || {
        link.fake().is_deleted(said).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn what_is_deleted_before_its_turn_is_never_sent() {
    let link = Linked::new("link-early-delete").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.links().pause(&link.side.state).await.unwrap();
    let gone = link.say(&ann, general, "said and taken back").await;
    link.delete(&ann, (general, gone)).await;
    let edited = link.say(&ann, general, "first words").await;
    link.rewrite(&ann, (general, edited), "last words").await;
    link.links().start(&link.side.state).await.unwrap();
    link.there(general, "last words").await;
    link.settled().await;
    let contents: Vec<_> = link.new_there(general);
    assert_eq!(contents.len(), 1, "{contents:#?}");
    assert_eq!(contents[0]["edited_timestamp"], json!(null));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_long_text_is_several_messages_that_go_together() {
    let link = Linked::new("link-long").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let text = "seven words are in this one line\n".repeat(100);
    let mine = link.say(&ann, general, &text).await;
    until("both parts", async || {
        (link.new_there(general).len() == 2).then_some(())
    })
    .await;
    link.rewrite(&ann, (general, mine), "short now").await;
    link.there(general, "short now").await;
    link.settled().await;
    assert_eq!(link.new_there(general).len(), 1);

    let mine = link.say(&ann, general, &text).await;
    until("both parts", async || {
        (link.new_there(general).len() == 3).then_some(())
    })
    .await;
    link.settled().await;
    let last = link.new_there(general).pop().unwrap();
    link.fake().delete(general, number(&last));
    link.until_words(mine, None).await;
    until("no part is left", async || {
        (link.new_there(general).len() == 1).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_lost_answer_does_not_post_twice() {
    let link = Linked::new("link-lost").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    link.fake().faults().change(|plan| plan.lose_every = 2);
    for n in 0..5 {
        link.say(&ann, general, &format!("number {n}")).await;
    }
    link.there(general, "number 4").await;
    link.fake().faults().change(|plan| plan.lose_every = 0);
    link.settled().await;
    let there = link.new_there(general).into_iter();
    let there: Vec<_> = there
        .map(|m| m["content"].as_str().unwrap().to_owned())
        .collect();
    let mut wanted = vec!["the first".to_owned()];
    wanted.extend((0..5).map(|n| format!("number {n}")));
    assert_eq!(there, wanted);
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_with_a_linked_account_is_one_person() {
    let link = Linked::copied("link-one-person", super::world::small()).await;
    let number_there = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number_there)).await;
    link.begin().await;
    let general = link.channel("general");
    let said = link.fake().say(general, 6, "from my phone");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("from my phone")).await;
    let author: Option<uuid::Uuid> =
        sqlx::query_scalar("SELECT author_id FROM messages WHERE id = ?")
            .bind(copy)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    assert_eq!(author, Some(ann.id.0));
    link.say(&ann, general, "from my desk").await;
    let there = link.there(general, "from my desk").await;
    let name = there["author"]["username"].as_str().unwrap();
    assert!(!name.ends_with("(slim-m)"), "{name}");
}

#[tokio::test(flavor = "multi_thread")]
async fn another_bridge_does_not_carry_it_round() {
    let link = Linked::new("link-circle").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "round and round").await;
    link.there(general, "round and round").await;
    // Somebody else's bridge says it again, by a webhook of its own.
    let again = json!({ "content": "round and round", "webhook_id": "77",
        "author": { "id": "77", "username": "ann", "bot": true, "avatar": null } });
    let again = link.fake().post(general, 7, again);
    let after = link.fake().say(general, 5, "after it");
    link.until_words(link.copy_of(after).await, Some("after it"))
        .await;
    assert_eq!(link.words(link.copy_of(again).await).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_somebody_posts_through_our_webhook_is_theirs() {
    let link = Linked::new("link-foreign-hook").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "through the webhook").await;
    let there = link.there(general, "through the webhook").await;
    let foreign = json!({ "content": "I found the address", "webhook_id": there["webhook_id"],
        "author": there["author"] });
    let foreign = link.fake().post(general, 7, foreign);
    link.until_words(link.copy_of(foreign).await, Some("I found the address"))
        .await;
}
