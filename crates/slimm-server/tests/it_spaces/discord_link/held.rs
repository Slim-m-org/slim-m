// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deletes: they cross whatever else is closed, many at once wait for somebody to look, and the
//! end of the link does not forget them.

use axum::http::StatusCode;
use serde_json::Value;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::discord::link::{Held, Way};
use uuid::Uuid;

use super::gaps::talk;
use super::world::{Linked, Member, number, until};
use crate::discord_import::world::SPACE;

const LEFT_HERE: &str =
    "SELECT COUNT(*) FROM messages WHERE seq >= 1099511627776 AND deleted_at IS NULL";
const FREE: usize = 300;

#[tokio::test(flavor = "multi_thread")]
async fn deletes_cross_a_closed_channel() {
    let link = Linked::new("link-delete-closed").await;
    let general = link.channel("general");
    let here = link.here(general).await;
    let keeper = link.keeper().await;
    let mut pairs = Vec::new();
    for n in 0..4 {
        let (mine, theirs) = (format!("mine {n}"), format!("theirs {n}"));
        let mine = (link.say(&keeper, general, &mine).await, mine);
        let there = number(&link.there(general, &mine.1).await);
        let said = link.fake().say(general, 5, &theirs);
        let copy = link.copy_of(said).await;
        link.until_words(copy, Some(&theirs)).await;
        pairs.push(((mine.0, there), (copy, said)));
    }
    link.settled().await;
    let cross = async |((mine, there), (copy, said)): ((Uuid, u64), (Uuid, u64))| {
        link.fake().delete(general, there);
        link.until_words(mine, None).await;
        link.delete(&keeper, (general, copy)).await;
        until("the delete there", async || {
            link.fake().is_deleted(said).then_some(())
        })
        .await;
    };
    // Of a channel that is switched off only what one side has from the other goes with it.
    link.set_mode(general, "off").await;
    let ((mine, there), (copy, said)) = pairs[0];
    link.fake().delete(general, there);
    link.until_words(mine, None).await;
    link.delete(&keeper, (general, copy)).await;
    link.set_mode(general, "both").await;
    link.show_there(general, false);
    until("the way here to close", async || link.closed(here).await.0).await;
    cross(pairs[1]).await;
    link.show_there(general, true);
    link.show_here(&keeper, (here, false)).await;
    link.until_way_out(here, false).await;
    cross(pairs[2]).await;
    assert!(!link.fake().is_deleted(said), "theirs stays theirs");
    let ((mine, _), (copy, _)) = pairs[3];
    assert!(link.words(mine).await.is_some() && link.words(copy).await.is_some());
}

/// Says so much there and takes it all back at once, until the brake holds the rest.
async fn hold_from_there(link: &Linked, count: u64) {
    let general = link.channel("general");
    let said = talk(link, general, count).await;
    link.fake().delete_many(general, &said);
    let rest = count as i64 - FREE as i64;
    until("the brake", async || {
        let status = link.status().await;
        (status.is_held_in && status.held_in == rest).then_some(())
    })
    .await;
    assert_eq!(link.side.count(LEFT_HERE).await, rest);
}

/// Somebody deletes three hundred, and as many after every restart.
#[tokio::test(flavor = "multi_thread")]
async fn a_restart_begins_no_new_count_of_deletes() {
    let mut link = Linked::new("link-brake-restart").await;
    let general = link.channel("general");
    let said = talk(&link, general, FREE as u64 + 20).await;
    link.fake().delete_many(general, &said[..FREE]);
    until("the first ones to go", async || {
        (link.side.count(LEFT_HERE).await == 20).then_some(())
    })
    .await;
    assert!(!link.status().await.is_held_in);
    link.restart().await;
    link.until_live().await;
    link.fake().delete_many(general, &said[FREE..]);
    let is_held = async |link: &Linked| {
        until("the brake", async || {
            let status = link.status().await;
            (status.is_held_in && status.held_in == 20).then_some(())
        })
        .await;
        assert_eq!(link.side.count(LEFT_HERE).await, 20);
    };
    is_held(&link).await;
    // As if the process had died before it could say so.
    let unsaid = sqlx::query("DELETE FROM admin_alerts");
    unsaid.execute(&link.side.pool).await.unwrap();
    link.restart().await;
    link.until_live().await;
    link.settled().await;
    is_held(&link).await;
    assert!(link.is_alerted("from Discord").await);
}

/// The same with deletes from here.
async fn hold_from_here(link: &Linked, keeper: &Member, count: u64) -> Vec<u64> {
    let general = link.channel("general");
    let said = talk(link, general, count).await;
    for id in &said {
        let copy = link.copy_of(*id).await;
        link.delete(keeper, (general, copy)).await;
    }
    let rest = count as i64 - FREE as i64;
    until("the brake", async || {
        let status = link.status().await;
        (status.is_held_out && status.held_out == rest).then_some(())
    })
    .await;
    assert_eq!(left_there(link, &said) as i64, rest);
    said
}

fn left_there(link: &Linked, said: &[u64]) -> usize {
    said.iter()
        .filter(|id| !link.fake().is_deleted(**id))
        .count()
}

/// More than the brake lets through a second time.
#[tokio::test(flavor = "multi_thread")]
async fn one_word_lets_everything_go_that_waits() {
    let link = Linked::new("link-release").await;
    let state = &link.side.state;
    hold_from_there(&link, 700).await;
    let shown = link
        .links()
        .let_go(state, (Way::FromDiscord, Held::CarryOut))
        .await
        .unwrap();
    assert!(!shown.is_held_in);
    until("everything to go here", async || {
        (link.side.count(LEFT_HERE).await == 0).then_some(())
    })
    .await;
    assert!(!link.status().await.is_held_in, "it was held again");

    let keeper = link.keeper().await;
    let said = hold_from_here(&link, &keeper, 700).await;
    link.links()
        .let_go(state, (Way::ToDiscord, Held::CarryOut))
        .await
        .unwrap();
    until("everything to go there", async || {
        (left_there(&link, &said) == 0).then_some(())
    })
    .await;
    assert!(!link.status().await.is_held_out, "it was held again");
}

const CARRY_OUT: &str = "/discord-link?held=carry_out";
const DROP: &str = "/discord-link?held=drop";

async fn end(link: &Linked, keeper: &Member, path: &str) -> Value {
    let (status, ended) = link.ask(keeper, ("DELETE", path), Value::Null).await;
    assert!(status.is_success(), "{status} {ended}");
    ended
}

#[tokio::test(flavor = "multi_thread")]
async fn the_end_carries_out_what_was_held_from_there() {
    let link = Linked::new("link-end-held-in").await;
    let keeper = link.keeper().await;
    hold_from_there(&link, 320).await;
    let answer = end(&link, &keeper, CARRY_OUT).await;
    assert!(
        answer["ending"] == true || answer["state"] == "ended",
        "{answer}"
    );
    link.until_state("ended").await;
    assert_eq!(link.side.count(LEFT_HERE).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_end_carries_out_what_was_held_from_here() {
    let mut link = Linked::new("link-end-held-out").await;
    let keeper = link.keeper().await;
    let said = hold_from_here(&link, &keeper, 320).await;
    // Also from a rest, and through a restart in between.
    link.links().pause(&link.side.state).await.unwrap();
    link.fake().faults().change(|plan| plan.latency_ms = 300);
    end(&link, &keeper, CARRY_OUT).await;
    link.restart().await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.until_state("ended").await;
    assert_eq!(left_there(&link, &said), 0);
}

/// The process dies right after somebody chose, before anything was carried out.
#[tokio::test(flavor = "multi_thread")]
async fn a_choice_outlives_a_crash() {
    let mut link = Linked::new("link-end-choice-crash").await;
    let keeper = link.keeper().await;
    let said = hold_from_here(&link, &keeper, 320).await;
    link.links().halt().await;
    let answer = end(&link, &keeper, CARRY_OUT).await;
    assert_eq!(answer["ending"], true, "{answer}");
    assert_eq!(left_there(&link, &said), 20);
    link.restart().await;
    link.until_state("ended").await;
    assert_eq!(left_there(&link, &said), 0);
    assert!(!link.is_alerted("left on Discord").await);
}

/// Few enough to go by themselves, but Discord does not answer when the link is ended.
#[tokio::test(flavor = "multi_thread")]
async fn the_end_asks_about_every_delete_that_waits() {
    let link = Linked::new("link-end-waiting").await;
    let keeper = link.keeper().await;
    let general = link.channel("general");
    let mine = link.say(&keeper, general, "mine").await;
    let there = number(&link.there(general, "mine").await);
    let said = talk(&link, general, 3).await;
    link.settled().await;
    link.fake().faults().change(|plan| plan.error_every = 1);
    for id in &said {
        let copy = link.copy_of(*id).await;
        link.delete(&keeper, (general, copy)).await;
    }
    link.delete(&keeper, (general, mine)).await;
    // This one never went there, so nobody has to choose anything about it.
    let unsaid = link.say(&keeper, general, "never there").await;
    link.delete(&keeper, (general, unsaid)).await;
    let ask = ("DELETE", "/discord-link");
    let (status, refused) = link.ask(&keeper, ask, Value::Null).await;
    assert_eq!(status, StatusCode::CONFLICT, "{refused}");
    let words = "4 deletes are not carried out yet, 0 from Discord and 4 to Discord";
    let error = refused["error"].as_str().unwrap();
    assert!(error.starts_with(words), "{error}");
    let status = link.status().await;
    assert_eq!((status.undone_in, status.undone_out), (0, 4));
    end(&link, &keeper, CARRY_OUT).await;
    link.fake().faults().change(|plan| plan.error_every = 0);
    link.until_state("ended").await;
    assert_eq!(left_there(&link, &said), 0);
    assert!(link.fake().is_deleted(there));
}

/// Asks to end it without a choice, which has to be refused with the number.
async fn is_asked(link: &Linked, keeper: &Member, (from_there, from_here): (i64, i64)) {
    let before = link.status().await.state;
    let ask = ("DELETE", "/discord-link");
    let (status, refused) = link.ask(keeper, ask, Value::Null).await;
    assert_eq!(status, StatusCode::CONFLICT, "{refused}");
    assert_eq!(refused["code"], "held_deletes");
    let count = from_there + from_here;
    let words = format!(
        "{count} deletes are not carried out yet, {from_there} from Discord and {from_here} to Discord"
    );
    let said = refused["error"].as_str().unwrap();
    assert!(said.starts_with(&words), "{said}");
    let after = link.status().await;
    assert_eq!((after.state, after.is_ending), (before, false));
    assert_eq!((after.held_in, after.held_out), (from_there, from_here));
}

/// So many at once can be an accident, or somebody who took over an account.
#[tokio::test(flavor = "multi_thread")]
async fn the_end_carries_out_nothing_that_nobody_chose() {
    let link = Linked::new("link-end-asks").await;
    let keeper = link.keeper().await;
    hold_from_there(&link, 320).await;
    is_asked(&link, &keeper, (20, 0)).await;
    link.links().pause(&link.side.state).await.unwrap();
    is_asked(&link, &keeper, (20, 0)).await;
    assert_eq!(link.side.count(LEFT_HERE).await, 20);
    let (status, _) = link
        .ask(&keeper, ("DELETE", "/discord-link?held=later"), Value::Null)
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let answer = end(&link, &keeper, DROP).await;
    assert_eq!(answer["state"], "ended");
    assert_eq!(answer["held_from_discord"], 0);
    assert_eq!(link.side.count(LEFT_HERE).await, 20);
    assert!(!link.is_alerted("from Discord").await);
    // Asked once more, there is nothing left to choose.
    end(&link, &keeper, "/discord-link").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn dropped_deletes_leave_the_messages_there() {
    let link = Linked::new("link-end-drop-out").await;
    let keeper = link.keeper().await;
    let said = hold_from_here(&link, &keeper, 320).await;
    is_asked(&link, &keeper, (0, 20)).await;
    let answer = end(&link, &keeper, DROP).await;
    assert_eq!(
        (&answer["state"], &answer["held_to_discord"]),
        (&"ended".into(), &0.into())
    );
    assert_eq!(left_there(&link, &said), 20);
    assert!(!link.is_alerted("left on Discord").await);
}

async fn ended_there(link: &Linked) {
    let owner = link.fake().owner();
    link.fake().command(owner, "stop", None).await.unwrap();
    link.until_state("ended").await;
}

/// Nobody here was asked before it ended, so they still are, and before anything else.
#[tokio::test(flavor = "multi_thread")]
async fn held_deletes_outlive_a_link_that_discord_ended() {
    let link = Linked::new("link-end-there-held").await;
    let keeper = link.keeper().await;
    hold_from_there(&link, 320).await;
    ended_there(&link).await;
    assert!(link.status().await.is_held_in);
    is_asked(&link, &keeper, (20, 0)).await;
    let state = &link.side.state;
    let again = link.links().begin(state, link.side.admin, TOKEN, SPACE);
    assert!(again.await.is_err(), "a new link began over a choice");
    assert_eq!(link.side.count(LEFT_HERE).await, 20);
    let after = end(&link, &keeper, CARRY_OUT).await;
    assert_eq!(after["deletes_held_from_discord"], false);
    assert_eq!(after["held_from_discord"], 0);
    assert_eq!(link.side.count(LEFT_HERE).await, 0);
    assert!(!link.is_alerted("from Discord").await);
}

/// A later link finds these messages missing on Discord, and must not take that for news.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_link_does_not_delete_what_was_dropped() {
    let link = Linked::new("link-drop-again").await;
    let keeper = link.keeper().await;
    hold_from_there(&link, 320).await;
    ended_there(&link).await;
    end(&link, &keeper, DROP).await;
    assert_eq!(link.side.count(LEFT_HERE).await, 20);
    link.begin().await;
    link.compared_again().await;
    assert_eq!(link.side.count(LEFT_HERE).await, 20);
}

/// Nothing can go there any more, so all that is left is to say so.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_runs_the_space_hears_what_stays_on_discord() {
    let link = Linked::new("link-end-there-out").await;
    let keeper = link.keeper().await;
    let said = hold_from_here(&link, &keeper, 320).await;
    ended_there(&link).await;
    assert_eq!(left_there(&link, &said), 20);
    assert!(link.is_alerted("left on Discord").await);
    assert!(!link.is_alerted("to Discord").await);
    end(&link, &keeper, "/discord-link").await;
}
