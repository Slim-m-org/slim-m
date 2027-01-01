// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages the link takes back itself, and webhooks that somebody moves to another channel.

use serde_json::{Value, json};
use uuid::Uuid;

use super::late::dies_while_sending;
use super::world::{Linked, Member, number, until};

const LONG: &str = "seven words are in this one line\n";

/// A text of two messages there, and the number of the second.
async fn long(link: &Linked, who: &Member, channel: u64) -> (Uuid, u64) {
    let mine = link.say(who, channel, &LONG.repeat(100)).await;
    until("both parts", async || {
        (link.new_there(channel).len() == 2).then_some(())
    })
    .await;
    link.settled().await;
    let last = link.new_there(channel).pop().unwrap();
    (mine, number(&last))
}

async fn assert_short(link: &Linked, (channel, mine): (u64, Uuid)) {
    link.settled().await;
    assert_eq!(link.words(mine).await.as_deref(), Some("short now"));
    assert_eq!(link.words_there(channel), ["short now"]);
}

/// The event about the part that is taken back is here before the answer.
#[tokio::test(flavor = "multi_thread")]
async fn a_text_made_shorter_stays_on_both_sides() {
    let link = Linked::new("link-shorter").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let (mine, _) = long(&link, &ann, general).await;
    link.fake().faults().change(|plan| plan.answer_ms = 800);
    link.rewrite(&ann, (general, mine), "short now").await;
    until("the second part to go", async || {
        (link.new_there(general).len() == 1).then_some(())
    })
    .await;
    assert_short(&link, (general, mine)).await;
    link.fake().faults().change(|plan| plan.answer_ms = 0);
    link.compared_again().await;
    assert_short(&link, (general, mine)).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_text_made_shorter_survives_a_crash_after_the_part_went() {
    let mut link = Linked::new("link-shorter-crash").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let (mine, last) = long(&link, &ann, general).await;
    link.fake().faults().change(|plan| plan.answer_ms = 1_500);
    link.rewrite(&ann, (general, mine), "short now").await;
    until("the second part to go", async || {
        link.fake().is_deleted(last).then_some(())
    })
    .await;
    link.links().halt().await;
    link.fake().faults().change(|plan| plan.answer_ms = 0);
    link.restart().await;
    assert_short(&link, (general, mine)).await;
}

/// It died between writing down that the part goes and the request.
#[tokio::test(flavor = "multi_thread")]
async fn a_part_that_was_to_go_goes_after_a_crash() {
    let mut link = Linked::new("link-leaving-crash").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let (mine, last) = long(&link, &ann, general).await;
    link.fake().faults().change(|plan| plan.latency_ms = 1_500);
    link.rewrite(&ann, (general, mine), "short now").await;
    until("the part to be marked", async || {
        let marked = "SELECT COUNT(*) FROM discord_link_messages WHERE is_leaving = 1";
        (link.side.count(marked).await == 1).then_some(())
    })
    .await;
    link.links().halt().await;
    assert!(!link.fake().is_deleted(last), "it died too late");
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.restart().await;
    assert_short(&link, (general, mine)).await;
}

/// The number of the webhook the link made in a channel.
fn hook_of(link: &Linked, channel: u64) -> u64 {
    let all = link.fake().webhooks().into_iter();
    let mut of = all.filter(|hook| hook.channel == channel);
    of.next().expect("a webhook of the link").id
}

#[tokio::test(flavor = "multi_thread")]
async fn a_moved_webhook_carries_nothing_into_another_channel() {
    let link = Linked::new("link-moved-hook").await;
    let (general, other) = (link.channel("general"), link.channel("off-topic"));
    let ann = link.member("ann", None).await;
    let first = link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    let hook = hook_of(&link, general);
    // Nobody tells the link, so only the answer can.
    link.fake().move_webhook_quietly(hook, other);
    let second = link.say(&ann, general, "the second").await;
    link.there(general, "the second").await;
    link.settled().await;
    assert_eq!(link.words_there(other), [""; 0]);
    assert_eq!(link.words(second).await.as_deref(), Some("the second"));
    assert_eq!(link.words_there(general), ["the first", "the second"]);
    assert!(link.is_alerted("a moved webhook").await);
    let mut left = link.fake().webhooks().into_iter();
    assert!(left.all(|one| one.id != hook), "it is still there");
    // What came through it before can still be taken back.
    link.delete(&ann, (general, first)).await;
    until("the first to go", async || {
        (link.words_there(general) == ["the second"]).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_webhook_that_is_moved_is_dropped_before_anybody_speaks() {
    let link = Linked::new("link-moved-hook-told").await;
    let (general, other) = (link.channel("general"), link.channel("off-topic"));
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    let hook = hook_of(&link, general);
    // Somebody else's in the same channel is no business of the link.
    let foreign = link.fake().add_webhook(general, "stranger").id;
    link.fake().move_webhook(hook, other);
    until("the webhook to go", async || {
        let all = link.fake().webhooks();
        all.iter().all(|one| one.id != hook).then_some(())
    })
    .await;
    assert!(link.fake().webhooks().iter().any(|one| one.id == foreign));
    link.say(&ann, general, "the second").await;
    link.there(general, "the second").await;
}

/// The process died with the request on its way, and it came out elsewhere.
async fn strays_during_a_crash(link: &mut Linked) -> (Uuid, u64, u64) {
    let (general, other) = (link.channel("general"), link.channel("off-topic"));
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    let hook = hook_of(link, general);
    let mine = dies_while_sending(link, &ann, "the second").await;
    link.fake().move_webhook_quietly(hook, other);
    let mut all = link.fake().webhooks().into_iter();
    let moved = all.find(|one| one.id == hook).unwrap();
    let body = json!({ "content": "the second", "username": "ann (slim-m)" });
    link.fake().post_through(&moved, body);
    assert_eq!(link.words_there(other), ["the second"]);
    (mine, general, other)
}

#[tokio::test(flavor = "multi_thread")]
async fn what_strayed_during_a_crash_is_taken_back() {
    let mut link = Linked::new("link-moved-hook-crash").await;
    let (mine, general, other) = strays_during_a_crash(&mut link).await;
    link.restart().await;
    link.there(general, "the second").await;
    link.settled().await;
    assert_eq!(link.words_there(other), [""; 0]);
    assert_eq!(link.words_there(general), ["the first", "the second"]);
    assert_eq!(link.words(mine).await.as_deref(), Some("the second"));
}

/// Others read it where it is now, whether or not the right channel still carries anything.
#[tokio::test(flavor = "multi_thread")]
async fn what_strayed_is_taken_back_from_behind_a_closed_channel() {
    let mut link = Linked::new("link-moved-hook-closed").await;
    let (mine, general, other) = strays_during_a_crash(&mut link).await;
    // It was noticed, and the process died again before the request that takes it back.
    link.fake().faults().change(|plan| plan.latency_ms = 700);
    link.restart().await;
    until("it to be marked", async || {
        let marked = "SELECT COUNT(*) FROM discord_link_messages WHERE is_leaving = 1";
        (link.side.count(marked).await == 1).then_some(())
    })
    .await;
    link.links().halt().await;
    assert_eq!(link.words_there(other), ["the second"], "it died too late");
    link.set_mode(general, "off").await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.restart().await;
    link.until_live().await;
    link.settled().await;
    assert_eq!(link.words_there(other), [""; 0]);
    assert_eq!(link.words_there(general), ["the first"]);
    assert_eq!(link.words(mine).await.as_deref(), Some("the second"));
}

/// A forum names no channel in its answers, so the webhook is looked at before.
#[tokio::test(flavor = "multi_thread")]
async fn a_moved_webhook_of_a_forum_is_noticed() {
    let link = Linked::new("link-moved-hook-forum").await;
    let (forum, other) = (link.channel("questions"), link.channel("off-topic"));
    let ann = link.member("ann", None).await;
    let post = link.fake().open_thread(forum, None, "how do I?");
    link.fake().announce_channel(post);
    let first = link.fake().say_as(Some(post), (post, 5), "like this?");
    link.until_words(link.copy_of(first).await, Some("like this?"))
        .await;
    link.say(&ann, post, "yes").await;
    link.there(post, "yes").await;
    link.fake()
        .move_webhook_quietly(hook_of(&link, forum), other);
    link.say(&ann, post, "or like that").await;
    link.there(post, "or like that").await;
    link.settled().await;
    assert_eq!(link.words_there(other), [""; 0]);
}

/// One address that is refused says nothing about the bot.
#[tokio::test(flavor = "multi_thread")]
async fn a_refused_webhook_ends_only_itself() {
    let link = Linked::new("link-refused-hook").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "the first").await;
    link.there(general, "the first").await;
    let hook = hook_of(&link, general);
    link.fake()
        .faults()
        .change(|plan| plan.refused_hooks = [hook].into());
    let second = link.say(&ann, general, "the second").await;
    link.there(general, "the second").await;
    link.rewrite(&ann, (general, second), "the second, better")
        .await;
    link.there(general, "the second, better").await;
    link.settled().await;
    assert_eq!(link.status().await.state, "running");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_bot_ends_the_link() {
    let link = Linked::new("link-refused-bot").await;
    let ann = link.member("ann", None).await;
    link.fake()
        .faults()
        .change(|plan| plan.token_revoked = true);
    link.say(&ann, link.channel("general"), "anybody?").await;
    link.until_state("ended").await;
}

/// Discord does not let the part go, and whoever ends the link does not want to wait for that.
#[tokio::test(flavor = "multi_thread")]
async fn a_second_end_does_not_wait_for_what_is_to_be_taken_back() {
    let link = Linked::new("link-end-twice").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    let (mine, last) = long(&link, &keeper, general).await;
    link.fake().faults().change(|plan| plan.latency_ms = 700);
    link.rewrite(&keeper, (general, mine), "short now").await;
    until("the part to be marked", async || {
        (link.status().await.to_take_back == 1).then_some(())
    })
    .await;
    link.fake().faults().change(|plan| {
        plan.latency_ms = 0;
        plan.error_every = 1;
    });
    let end = async || {
        let ask = ("DELETE", "/discord-link");
        let (status, answer) = link.ask(&keeper, ask, Value::Null).await;
        assert!(status.is_success(), "{status} {answer}");
        answer
    };
    let first = end().await;
    assert_eq!(
        (&first["state"], &first["ending"]),
        (&json!("running"), &json!(true))
    );
    let second = end().await;
    assert_eq!(second["state"], "ended", "{second}");
    assert!(!link.fake().is_deleted(last));
    assert!(link.is_alerted("left on Discord").await);
}
