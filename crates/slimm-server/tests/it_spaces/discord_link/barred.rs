// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever may say nothing new does not get past it with old words or reactions, nor later.

use super::late::thumbs;
use super::rights::time_out_here;
use super::world::{Linked, small, until};

const FOREVER: u64 = 9_000_000_000_000;
const THUMB: &str = "\u{1f44d}";
const PARTY: &str = "\u{1f389}";

async fn nobody_is_timed_out_here(link: &Linked) {
    sqlx::query("DELETE FROM member_timeouts")
        .execute(&link.side.pool)
        .await
        .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn edits_there_by_barred_people_stay_there() {
    let link = Linked::copied("link-barred-edit-there", small()).await;
    let number = |who| link.fake().world().people.id(who);
    let ann = link.member("ann", Some(number(6))).await;
    let bob = link.member("bob", Some(number(7))).await;
    link.begin().await;
    let general = link.channel("general");
    let said = [6, 7, 8, 9].map(|who| link.fake().say(general, who, "as it was"));
    for id in said {
        link.until_words(link.copy_of(id).await, Some("as it was"))
            .await;
    }
    // One timed out here, one banned here, one timed out there and one who may.
    time_out_here(&link, ann.id.0).await;
    sqlx::query("INSERT INTO space_removals (user_id, removed_at, may_return) VALUES (?, 0, 0)")
        .bind(bob.id)
        .execute(&link.side.pool)
        .await
        .unwrap();
    link.fake().set_timeout(number(8), FOREVER);
    link.fake().announce_member(8);
    for id in said {
        link.fake().say_anew(general, id, "said in spite of it");
    }
    link.heard(general).await;
    let [barred @ .., free] = said;
    let free = link.copy_of(free).await;
    assert_eq!(
        link.words(free).await.as_deref(),
        Some("said in spite of it")
    );
    for id in barred {
        let copy = link.copy_of(id).await;
        assert_eq!(link.words(copy).await.as_deref(), Some("as it was"));
    }

    nobody_is_timed_out_here(&link).await;
    link.fake().set_timeout(number(8), 0);
    link.fake().announce_member(8);
    link.compared_again().await;
    for id in barred {
        let copy = link.copy_of(id).await;
        assert_eq!(link.words(copy).await.as_deref(), Some("as it was"));
    }
    link.fake().say_anew(general, said[0], "allowed again");
    link.until_words(link.copy_of(said[0]).await, Some("allowed again"))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn an_edit_here_by_somebody_timed_out_there_stays_here() {
    let link = Linked::copied("link-barred-edit-here", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    let mine = link.say(&ann, general, "as it was").await;
    link.there(general, "as it was").await;
    link.fake().set_timeout(number, FOREVER);
    link.fake().announce_member(6);
    link.heard(general).await;
    link.rewrite(&ann, (general, mine), "said in spite of it")
        .await;
    link.settled().await;
    let all = link.new_there(general);
    assert!(all.iter().any(|m| m["content"] == "as it was"), "{all:?}");
    link.fake().set_timeout(number, 0);
    link.fake().announce_member(6);
    link.heard(general).await;
    link.rewrite(&ann, (general, mine), "allowed again").await;
    link.there(general, "allowed again").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_reaction_there_by_somebody_timed_out_here_is_not_counted() {
    let link = Linked::copied("link-barred-reaction-there", small()).await;
    let number = |who| link.fake().world().people.id(who);
    let ann = link.member("ann", Some(number(6))).await;
    link.begin().await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "like this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("like this")).await;
    time_out_here(&link, ann.id.0).await;
    let at = (general, said);
    link.fake().react(at, number(6), THUMB, true);
    link.fake().react(at, number(8), THUMB, true);
    link.heard(general).await;
    link.settled().await;
    assert_eq!(thumbs(&link, copy).await, 1);
    // Discord counts two when it is asked, and says of nobody who they are.
    link.compared_again().await;
    assert_eq!(thumbs(&link, copy).await, 1);
    link.fake().react(at, number(6), THUMB, false);
    link.heard(general).await;
    link.settled().await;
    assert_eq!(thumbs(&link, copy).await, 1);
}

/// What Discord sends again after a cut is counted by asking, which names nobody.
#[tokio::test(flavor = "multi_thread")]
async fn a_member_takes_a_reaction_back_while_the_link_is_down() {
    let mut link = Linked::copied("link-replayed-removal", small()).await;
    let number = link.fake().world().people.id(6);
    link.member("ann", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "like this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("like this")).await;
    link.fake().react((general, said), number, THUMB, true);
    until("the reaction", async || {
        (thumbs(&link, copy).await == 1).then_some(())
    })
    .await;
    link.settled().await;
    link.links().halt().await;
    link.fake().react((general, said), number, THUMB, false);
    link.restart().await;
    link.settled().await;
    assert_eq!(thumbs(&link, copy).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_reaction_here_by_somebody_timed_out_there_is_not_shown() {
    let link = Linked::copied("link-barred-reaction-here", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    let bob = link.member("bob", None).await;
    link.begin().await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "like this");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("like this")).await;
    link.fake().set_timeout(number, FOREVER);
    link.fake().announce_member(6);
    link.heard(general).await;
    let shown = || link.fake().reactors(general, said, PARTY).len();
    link.react(&ann, copy, PARTY, true).await;
    link.settled().await;
    assert_eq!(shown(), 0);
    link.react(&bob, copy, PARTY, true).await;
    until("the bot's reaction", async || (shown() == 1).then_some(())).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn what_was_held_back_does_not_come_after_a_gap() {
    let link = Linked::copied("link-held-back", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    link.show_there(general, false);
    let secrets = ["a secret", "another"].map(|text| link.fake().say(general, 5, text));
    link.show_there(general, true);
    link.heard(general).await;
    time_out_here(&link, ann.id.0).await;
    let silenced = link.fake().say(general, 6, "not allowed to");
    link.heard(general).await;
    nobody_is_timed_out_here(&link).await;

    link.compared_again().await;
    for id in secrets.into_iter().chain([silenced]) {
        assert_eq!(link.words(link.copy_of(id).await).await, None);
    }
    // What the copy had left out before the channel was open is noted as well.
    let rows: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM discord_link_withheld WHERE last >= ?")
            .bind(secrets[0] as i64)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    assert_eq!(rows, 2, "one for each stretch");
}
