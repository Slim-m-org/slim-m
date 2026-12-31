// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A channel that opens later begins at its newest message: what was said before stays where it
//! was said, whichever way somebody asks for it.

use std::sync::Arc;

use serde_json::json;
use slimm_server::hub::Event;
use uuid::Uuid;

use super::world::{Linked, Member, number, until};

/// Says something about a message that must not cross: an answer, new words and a pin.
async fn speak_of(link: &Linked, who: &Member, (channel, secret): (u64, Uuid)) {
    let here = link.here(channel).await;
    let answer = json!({ "content": "an answer to it", "reply_to_id": secret });
    link.say_in(who, here, answer).await;
    link.rewrite(who, (channel, secret), "between us, still")
        .await;
    link.pin(who, (channel, secret), true).await;
}

fn assert_unsaid(link: &Linked, channel: u64) {
    let all = link.words_there(channel);
    let is_told = all.iter().any(|words| words.contains("between us"));
    assert!(!is_told, "{all:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_opened_here_keeps_its_past_to_itself() {
    let link = Linked::new("link-opened-here").await;
    let general = link.channel("general");
    let here = link.here(general).await;
    let keeper = link.keeper().await;
    link.show_here(&keeper, (here, false)).await;
    link.until_way_out(here, false).await;
    let secret = link.say(&keeper, general, "between us").await;
    link.settled().await;
    link.show_here(&keeper, (here, true)).await;
    link.until_way_out(here, true).await;

    speak_of(&link, &keeper, (general, secret)).await;
    let answer = "-# Reply to a message that is only in the Space\nan answer to it";
    link.there(general, answer).await;
    link.settled().await;
    link.compared_again().await;
    assert_unsaid(&link, general);
    assert_eq!(link.new_there(general).len(), 1);
}

/// Open again before anybody looked: the words that wait were still said for fewer people.
#[tokio::test(flavor = "multi_thread")]
async fn what_waits_is_not_sent_when_the_channel_was_closed_meanwhile() {
    let link = Linked::new("link-closed-while-resting").await;
    let (general, other) = (link.channel("general"), link.channel("off-topic"));
    let here = link.here(general).await;
    let keeper = link.keeper().await;
    link.links().pause(&link.side.state).await.unwrap();
    link.show_here(&keeper, (here, false)).await;
    let secret = link.say(&keeper, general, "between us").await;
    link.say(&keeper, other, "said while it rested").await;
    link.show_here(&keeper, (here, true)).await;
    link.links().start(&link.side.state).await.unwrap();
    link.there(other, "said while it rested").await;
    link.until_live().await;
    link.settled().await;
    speak_of(&link, &keeper, (general, secret)).await;
    link.settled().await;
    assert_unsaid(&link, general);
}

/// Discord answers late, so the link runs, reads what it missed, and compares no rights.
async fn cut_off(link: &Linked) {
    link.fake().faults().change(|plan| plan.latency_ms = 1_500);
    link.fake().log().cut(true);
    until("the link to lose Discord", async || {
        (!link.status().await.is_live).then_some(())
    })
    .await;
}

/// What was said before and after goes, and nothing of the time between.
async fn closed_for_a_moment(link: &mut Linked, is_restart: bool) {
    let general = link.channel("general");
    let here = link.here(general).await;
    let keeper = link.keeper().await;
    let known = link.say(&keeper, general, "as it was").await;
    link.there(general, "as it was").await;
    link.settled().await;
    match is_restart {
        true => link.links().halt().await,
        false => cut_off(link).await,
    }
    link.say(&keeper, general, "before it").await;
    link.show_here(&keeper, (here, false)).await;
    let secret = link.say(&keeper, general, "between us").await;
    link.rewrite(&keeper, (general, known), "between us as well")
        .await;
    link.show_here(&keeper, (here, true)).await;
    link.say(&keeper, general, "after it").await;
    match is_restart {
        true => link.restart().await,
        false => {
            assert!(!link.status().await.is_live, "it was back too early");
            link.fake().faults().change(|plan| plan.latency_ms = 0);
        }
    }
    link.there(general, "after it").await;
    link.settled().await;
    assert_eq!(
        link.words_there(general),
        ["as it was", "before it", "after it"]
    );
    speak_of(link, &keeper, (general, secret)).await;
    link.rewrite(&keeper, (general, known), "for everybody")
        .await;
    link.there(general, "for everybody").await;
    link.settled().await;
    assert_unsaid(link, general);
    assert_eq!(link.status().await.kept_here, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_moment_behind_closed_doors_stays_there_while_discord_is_away() {
    let mut link = Linked::new("link-closed-cut").await;
    closed_for_a_moment(&mut link, false).await;
}

/// Discord goes on with the same session, so nothing is read again.
#[tokio::test(flavor = "multi_thread")]
async fn a_moment_behind_closed_doors_stays_there_after_a_restart() {
    let mut link = Linked::new("link-closed-restart").await;
    closed_for_a_moment(&mut link, true).await;
}

/// The look of the line itself finds the channel open again, after the message was read.
#[tokio::test(flavor = "multi_thread")]
async fn the_message_that_finds_the_channel_open_again_stays_here() {
    let link = Linked::new("link-opened-by-look").await;
    let general = link.channel("general");
    let here = link.here(general).await;
    let keeper = link.keeper().await;
    link.settled().await;
    let shut = "UPDATE discord_link_channels SET closed_out = 'more people', is_shut = 1 WHERE channel_id = ?";
    sqlx::query(shut)
        .bind(here)
        .execute(&link.side.pool)
        .await
        .unwrap();
    link.say(&keeper, general, "between us").await;
    link.until_way_out(here, true).await;
    link.settled().await;
    link.say(&keeper, general, "for everybody").await;
    link.there(general, "for everybody").await;
    assert_eq!(link.words_there(general), ["for everybody"]);
}

pub async fn make_here(link: &Linked, keeper: &Member, name: &str) -> Uuid {
    let id = Uuid::now_v7();
    let body = json!({ "id": id, "name": name, "kind": "text" });
    let (status, made) = link.ask(keeper, ("POST", "/channels"), body).await;
    assert!(status.is_success(), "{status} {made}");
    made["id"].as_str().unwrap().parse().unwrap()
}

/// The number there of a channel that was made here.
pub async fn made_there(link: &Linked, name: &str) -> u64 {
    let made = until("the channel there", async || {
        let mut all = link.fake().made().into_iter();
        all.find(|channel| channel["name"] == name)
    })
    .await;
    super::world::number(&made)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_closed_before_it_was_made_there_begins_anew() {
    let link = Linked::new("link-closed-unmade").await;
    let keeper = link.keeper().await;
    // Discord makes no channel for now.
    link.fake().faults().change(|plan| plan.error_every = 1);
    let made = make_here(&link, &keeper, "den").await;
    link.say_in(&keeper, made, json!({ "content": "between us at first" }))
        .await;
    link.show_here(&keeper, (made, false)).await;
    link.say_in(
        &keeper,
        made,
        json!({ "content": "between us and nobody else" }),
    )
    .await;
    until("the closed channel to be noticed", async || {
        let shut = "SELECT COUNT(*) FROM discord_link_channels WHERE is_shut = 1";
        (link.side.count(shut).await == 1).then_some(())
    })
    .await;
    link.fake().faults().change(|plan| plan.error_every = 0);
    link.show_here(&keeper, (made, true)).await;
    let there = made_there(&link, "den").await;
    until("the channel to be linked", async || {
        link.closed(made).await.1.is_none().then_some(())
    })
    .await;
    link.settled().await;
    link.say_in(&keeper, made, json!({ "content": "for everybody" }))
        .await;
    link.there(there, "for everybody").await;
    assert_eq!(link.words_there(there), ["for everybody"]);
}

/// It is closed and open again before anybody makes it on Discord.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_channel_that_was_closed_for_a_moment_keeps_that_to_itself() {
    let link = Linked::new("link-closed-unmade-moment").await;
    let keeper = link.keeper().await;
    link.fake().faults().change(|plan| plan.error_every = 1);
    let made = make_here(&link, &keeper, "den").await;
    link.show_here(&keeper, (made, false)).await;
    link.say_in(&keeper, made, json!({ "content": "between us" }))
        .await;
    link.show_here(&keeper, (made, true)).await;
    link.fake().faults().change(|plan| plan.error_every = 0);
    let there = made_there(&link, "den").await;
    link.settled().await;
    link.say_in(&keeper, made, json!({ "content": "for everybody" }))
        .await;
    link.there(there, "for everybody").await;
    assert_eq!(link.words_there(there), ["for everybody"]);
}

/// The link is busy with another channel, so it looks at this one when it is open again. Only the
/// news of the rule says that it was closed: the triggers count rules of known channels alone.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_channel_that_nobody_looked_at_yet_keeps_its_moment_to_itself() {
    let link = Linked::new("link-closed-unknown-moment").await;
    let keeper = link.keeper().await;
    let asked = || link.fake().asked()["guilds/channels"];
    let before = asked();
    link.fake().faults().change(|plan| plan.latency_ms = 1_500);
    make_here(&link, &keeper, "first").await;
    until("the link to be busy", async || {
        (asked() > before).then_some(())
    })
    .await;
    let made = make_here(&link, &keeper, "den").await;
    link.show_here(&keeper, (made, false)).await;
    link.say_in(&keeper, made, json!({ "content": "between us" }))
        .await;
    link.show_here(&keeper, (made, true)).await;
    let known = "SELECT COUNT(*) FROM discord_link_channels WHERE snowflake IS NULL";
    assert_eq!(link.side.count(known).await, 1, "it was looked at already");
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    let there = made_there(&link, "den").await;
    link.settled().await;
    link.say_in(&keeper, made, json!({ "content": "for everybody" }))
        .await;
    link.there(there, "for everybody").await;
    assert_eq!(link.words_there(there), ["for everybody"]);
}

/// Nobody watched, so nobody knows who could read it when something was said.
#[tokio::test(flavor = "multi_thread")]
async fn a_channel_made_while_the_link_was_away_begins_at_its_newest_message() {
    let mut link = Linked::new("link-made-away").await;
    let keeper = link.keeper().await;
    link.links().halt().await;
    let made = make_here(&link, &keeper, "den").await;
    link.show_here(&keeper, (made, false)).await;
    link.say_in(&keeper, made, json!({ "content": "between us" }))
        .await;
    link.show_here(&keeper, (made, true)).await;
    link.restart().await;
    let there = made_there(&link, "den").await;
    link.settled().await;
    link.say_in(&keeper, made, json!({ "content": "for everybody" }))
        .await;
    link.there(there, "for everybody").await;
    assert_eq!(link.words_there(there), ["for everybody"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_direction_that_was_off_is_not_made_up_for() {
    let link = Linked::new("link-mode").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    let known = link.fake().say(general, 5, "as it was");
    let known_here = link.copy_of(known).await;
    link.until_words(known_here, Some("as it was")).await;
    link.set_mode(general, "off").await;
    let secret = link.say(&keeper, general, "between us").await;
    let unheard = link.fake().say(general, 5, "between them");
    link.fake().say_anew(general, known, "between them as well");
    link.settled().await;

    link.set_mode(general, "both").await;
    // An answer there to what stayed there, and an old message that is changed only now.
    let answer = json!({ "content": "why?", "type": 19, "message_reference":
        { "type": 0, "channel_id": general.to_string(), "message_id": unheard.to_string() } });
    let answer = link.fake().post(general, 6, answer);
    link.until_words(link.copy_of(answer).await, Some("why?"))
        .await;
    link.fake()
        .say_anew(general, unheard, "between them, still");
    link.fake().set_pin(general, unheard, true);
    speak_of(&link, &keeper, (general, secret)).await;
    link.heard(general).await;
    link.settled().await;
    link.compared_again().await;

    assert_unsaid(&link, general);
    assert_eq!(link.words(link.copy_of(unheard).await).await, None);
    assert_eq!(link.words(known_here).await.as_deref(), Some("as it was"));
    let to: Option<Uuid> = sqlx::query_scalar(
        "SELECT p.id FROM messages m JOIN messages p ON p.id = m.reply_to_id WHERE m.id = ?",
    )
    .bind(link.copy_of(answer).await)
    .fetch_optional(&link.side.pool)
    .await
    .unwrap();
    assert_eq!(to, None);
    link.fake().say_anew(general, known, "for everybody");
    link.until_words(known_here, Some("for everybody")).await;
}

/// The other direction goes on by itself.
#[tokio::test(flavor = "multi_thread")]
async fn one_direction_can_be_off_alone() {
    let link = Linked::new("link-mode-in").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    link.set_mode(general, "in").await;
    link.say(&keeper, general, "between us").await;
    link.heard(general).await;
    link.settled().await;
    assert_eq!(link.words_there(general), ["and on it goes"]);
    link.set_mode(general, "out").await;
    let unheard = link.fake().say(general, 5, "between them");
    link.say(&keeper, general, "for everybody").await;
    link.there(general, "for everybody").await;
    link.settled().await;
    assert_unsaid(&link, general);
    assert_eq!(link.words(link.copy_of(unheard).await).await, None);
}

/// The bot was let into it only now. Nobody here was meant to read what was said before.
#[tokio::test(flavor = "multi_thread")]
async fn a_channel_the_bot_sees_only_now_begins_now() {
    let mut link = Linked::new("link-seen-now").await;
    let hidden = link.fake().make_quietly(0, "back room", None);
    let past = link.fake().say(hidden, 5, "between them");
    link.settled().await;
    link.restart().await;
    link.until_live().await;
    link.compared_again().await;
    let now = link.fake().say(hidden, 5, "for everybody");
    link.until_words(link.copy_of(now).await, Some("for everybody"))
        .await;
    link.compared_again().await;
    assert_eq!(link.words(link.copy_of(past).await).await, None);
}

/// Words that were changed while nothing came from there stay as they were here.
#[tokio::test(flavor = "multi_thread")]
async fn an_edit_from_behind_closed_doors_stays_there() {
    let link = Linked::new("link-closed-edit").await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "as it was");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("as it was")).await;
    link.show_there(general, false);
    link.fake().say_anew(general, said, "between them");
    link.show_there(general, true);
    link.heard(general).await;
    link.compared_again().await;
    assert_eq!(link.words(copy).await.as_deref(), Some("as it was"));
    link.fake().say_anew(general, said, "for everybody");
    link.until_words(copy, Some("for everybody")).await;
}

/// The news of a new channel can be behind what is already said in it.
#[tokio::test(flavor = "multi_thread")]
async fn what_is_said_before_the_link_hears_of_a_channel_goes_too() {
    let link = Linked::new("link-said-before-heard").await;
    let keeper = link.keeper().await;
    let other = make_here(&link, &keeper, "hall").await;
    made_there(&link, "hall").await;
    let store = &link.side.state.store;
    let channel = store.create_channel("Unheard", "text").await.unwrap();
    let here = channel.id.0;
    let first = link
        .say_in(&keeper, here, json!({ "content": "right away" }))
        .await;
    link.react(&keeper, first, "\u{1F44D}", true).await;
    let path = format!("/channels/{here}/messages/{first}");
    let (status, _) = link
        .ask(&keeper, ("PUT", &format!("{path}/pin")), json!({}))
        .await;
    assert!(status.is_success());
    let (status, thread) = link
        .ask(&keeper, ("POST", &format!("{path}/thread")), json!({}))
        .await;
    assert!(status.is_success(), "{status} {thread}");
    let thread = thread["id"].as_str().unwrap().parse().unwrap();
    link.say_in(&keeper, thread, json!({ "content": "in its thread" }))
        .await;

    // A round of the watch over channels that runs before the news, seen by the name it tells.
    let other = format!("/channels/{other}");
    let (status, _) = link
        .ask(&keeper, ("PATCH", &other), json!({ "name": "Lobby" }))
        .await;
    assert!(status.is_success());
    until("the new name there", async || {
        let mut all = link.fake().made().into_iter();
        all.find(|channel| channel["name"] == "lobby")
    })
    .await;
    link.side
        .state
        .hub
        .publish(Event::ChannelCreated(Arc::new(channel), false));

    let there = made_there(&link, "unheard").await;
    let said = link.there(there, "right away").await;
    let said = number(&said);
    link.there(said, "in its thread").await;
    link.settled().await;
    let bot = link.fake().world().people.id(1);
    assert!(
        link.fake()
            .reactors(there, said, "\u{1F44D}")
            .contains(&bot)
    );
    assert_eq!(link.fake().message(there, said).unwrap()["pinned"], true);
}

/// Discord can take long to make the channel, and nobody is judged by rights it has not got.
#[tokio::test(flavor = "multi_thread")]
async fn what_is_said_while_the_channel_is_being_made_waits() {
    let link = Linked::new("link-said-while-made").await;
    let ann = link.member("ann", None).await;
    let keeper = link.keeper().await;
    link.fake().faults().change(|plan| plan.error_every = 1);
    let made = make_here(&link, &keeper, "slow").await;
    let said = link
        .say_in(&ann, made, json!({ "content": "right away" }))
        .await;
    until("the link to look at the words", async || {
        let sql = "SELECT EXISTS (SELECT 1 FROM discord_link_messages WHERE message_id = ?1)
                       OR EXISTS (SELECT 1 FROM discord_link_outbox WHERE message_id = ?1 AND not_before > 0)";
        sqlx::query_scalar::<_, bool>(sql)
            .bind(said)
            .fetch_one(&link.side.pool)
            .await
            .unwrap()
            .then_some(())
    })
    .await;
    link.fake().faults().change(|plan| plan.error_every = 0);
    link.side.state.hub.publish(Event::CategoryChanged);
    let there = made_there(&link, "slow").await;
    link.there(there, "right away").await;
}
