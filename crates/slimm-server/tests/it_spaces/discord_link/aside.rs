// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Nothing holds a channel up for ever: not one message that Discord refuses, and not a flood.

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::discord::import::SourceConfig;
use uuid::Uuid;

use super::world::{Linked, Member, number, small, until};

#[tokio::test(flavor = "multi_thread")]
async fn a_message_discord_refuses_is_set_aside_and_listed() {
    let link = Linked::new("link-aside").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.fake()
        .faults()
        .change(|plan| plan.refused_words = "poison".to_owned());
    let refused = link.say(&ann, general, "poison").await;
    link.react(&ann, refused, "\u{1f44d}", true).await;
    let after = link.say(&ann, general, "after it").await;
    let there = number(&link.there(general, "after it").await);
    let status = until("it to be listed", async || {
        let status = link.status().await;
        ((status.set_aside, status.waiting) == (1, 0)).then_some(status)
    })
    .await;
    let listed = &status.aside[0];
    assert_eq!(
        (listed.message.0, listed.channel.0),
        (refused, link.here(general).await)
    );
    assert!(!listed.why.is_empty());
    assert!(link.is_alerted("set aside").await);
    // The next ones do not wait for it either.
    link.rewrite(&ann, (general, after), "after it, better")
        .await;
    let changed = link.there(general, "after it, better").await;
    assert_eq!(number(&changed), there);

    // Something moved there, so it is tried again at once, and its reaction with it.
    link.fake()
        .faults()
        .change(|plan| plan.refused_words.clear());
    link.fake().announce_channel(general);
    let there = number(&link.there(general, "poison").await);
    until("its reaction", async || {
        let who = link.fake().reactors(general, there, "\u{1f44d}");
        (!who.is_empty()).then_some(())
    })
    .await;
    link.settled().await;
    assert_eq!(link.status().await.set_aside, 0);
}

/// One that is set aside and then taken back is not listed any more, and never goes.
#[tokio::test(flavor = "multi_thread")]
async fn what_is_set_aside_can_be_taken_back() {
    let link = Linked::new("link-aside-gone").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.fake()
        .faults()
        .change(|plan| plan.refused_words = "poison".to_owned());
    let refused = link.say(&ann, general, "poison").await;
    until("it to be listed", async || {
        (link.status().await.set_aside == 1).then_some(())
    })
    .await;
    link.fake()
        .faults()
        .change(|plan| plan.refused_words.clear());
    link.delete(&ann, (general, refused)).await;
    until("it to be forgotten", async || {
        (link.status().await.set_aside == 0).then_some(())
    })
    .await;
    link.settled().await;
    assert_eq!(link.new_there(general).len(), 0);
}

/// An administrator gives it up: it does not go there later either, and everything else does.
#[tokio::test(flavor = "multi_thread")]
async fn what_is_set_aside_can_be_dismissed() {
    let link = Linked::new("link-aside-dismiss").await;
    let general = link.channel("general");
    let (ann, keeper) = (link.member("ann", None).await, link.keeper().await);
    let good = link.say(&ann, general, "all is well").await;
    let there = number(&link.there(general, "all is well").await);
    link.fake()
        .faults()
        .change(|plan| plan.refused_words = "poison".to_owned());
    let refused = link.say(&ann, general, "poison").await;
    link.rewrite(&ann, (general, good), "poisoned").await;
    until("both to be listed", async || {
        (link.status().await.set_aside == 2).then_some(())
    })
    .await;
    let path = |id: Uuid| format!("/discord-link/aside/{id}");
    let dismiss = async |who: &Member, id: Uuid| {
        let (status, _) = link.ask(who, ("DELETE", &path(id)), Value::Null).await;
        status
    };
    assert_eq!(dismiss(&ann, refused).await, StatusCode::FORBIDDEN);
    assert_eq!(dismiss(&keeper, refused).await, StatusCode::NO_CONTENT);
    // Asked again because the answer got lost, and about one that is not set aside.
    assert_eq!(dismiss(&keeper, refused).await, StatusCode::NO_CONTENT);
    assert_eq!(link.status().await.set_aside, 1);
    assert_eq!(dismiss(&keeper, good).await, StatusCode::NO_CONTENT);
    assert_eq!(link.status().await.set_aside, 0);
    link.fake()
        .faults()
        .change(|plan| plan.refused_words.clear());
    // One that never got there stays here. Of one that is there only that change was given up.
    link.rewrite(&ann, (general, refused), "harmless").await;
    link.rewrite(&ann, (general, good), "all is well again")
        .await;
    let changed = link.there(general, "all is well again").await;
    assert_eq!(number(&changed), there);
    link.settled().await;
    assert_eq!(link.words_there(general), ["all is well again"]);
}

/// Somebody there takes one part away, and no other may stay alone. Also when nothing that is
/// said here goes there at that moment.
#[tokio::test(flavor = "multi_thread")]
async fn no_part_of_a_text_stays_alone() {
    let link = Linked::new("link-parts").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let line = "words ".repeat(180);
    let text = [line.as_str(); 3].join("\n");
    for part in [0, 1, 2] {
        let mine = link.say(&ann, general, &text).await;
        until("three parts", async || {
            (link.new_there(general).len() == 3).then_some(())
        })
        .await;
        link.settled().await;
        let of = &link.new_there(general)[part];
        link.set_mode(general, if part == 1 { "off" } else { "both" })
            .await;
        link.fake().delete(general, number(of));
        link.until_words(mine, None).await;
        until("the others to go", async || {
            link.new_there(general).is_empty().then_some(())
        })
        .await;
        link.set_mode(general, "both").await;
    }
}

/// A line about an answered message must not open what somebody hid behind a spoiler.
#[tokio::test(flavor = "multi_thread")]
async fn an_answer_does_not_show_a_spoiler() {
    let link = Linked::new("link-reply-spoiler").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let hidden = format!("the end is ||{} the butler||", "long ".repeat(30));
    let first = link.say(&ann, general, &hidden).await;
    link.there(general, &hidden).await;
    let here = link.here(general).await;
    let answer = json!({ "content": "no!", "reply_to_id": first });
    link.say_in(&ann, here, answer).await;
    let answer = until("the answer", async || {
        let mut all = link.words_there(general).into_iter();
        all.find(|words| words.ends_with("\nno!"))
    })
    .await;
    let line = answer.lines().next().unwrap();
    assert!(line.contains("the end is"), "{line}");
    assert!(!line.contains("long long"), "{line}");
}

/// As much at once as a bot may write here; the rest comes in its order and nothing is lost.
#[tokio::test(flavor = "multi_thread")]
async fn a_flood_from_discord_comes_step_by_step() {
    let mut link = Linked::copied("link-flood", small()).await;
    let config = SourceConfig {
        arrivals: None,
        ..link.side.config.clone()
    };
    link.reach(config);
    link.begin().await;
    let (busy, quiet) = (link.channel("general"), link.channel("off-topic"));
    let began = Instant::now();
    let mut said: Vec<u64> = (0..80)
        .map(|n| link.fake().say(busy, 5, &format!("line {n}")))
        .collect();
    link.heard(quiet).await;
    let here = "SELECT COUNT(*) FROM messages m JOIN channels c ON c.id = m.channel_id
                 WHERE c.name = 'general' AND m.seq >= 1099511627776 AND m.deleted_at IS NULL";
    let most = 30 + began.elapsed().as_secs() as i64 * 5 + 5;
    let first = link.side.count(here).await;
    assert!(first <= most, "{first} came at once");
    // What waits can still change and go.
    link.fake().say_anew(busy, said[70], "line 70, better");
    link.fake().delete(busy, said.remove(75));
    let last = link.copy_of(*said.last().unwrap()).await;
    until("the last line", async || link.words(last).await).await;
    assert!(began.elapsed() > Duration::from_secs(8));
    link.settled().await;
    assert_eq!(link.side.count(here).await, 79);
    let changed = link.copy_of(said[70]).await;
    link.until_words(changed, Some("line 70, better")).await;
    let order: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM messages WHERE channel_id = ? AND seq >= 1099511627776 AND deleted_at IS NULL ORDER BY seq",
    )
    .bind(link.here(busy).await)
    .fetch_all(&link.side.pool)
    .await
    .unwrap();
    let mut wanted = Vec::new();
    for id in &said {
        wanted.push(link.copy_of(*id).await);
    }
    assert_eq!(order, wanted);
}

/// The process died in the middle of it.
#[tokio::test(flavor = "multi_thread")]
async fn a_flood_goes_on_after_a_crash() {
    let mut link = Linked::copied("link-flood-crash", small()).await;
    let config = SourceConfig {
        arrivals: Some((10.0, 20.0)),
        ..link.side.config.clone()
    };
    link.reach(config);
    link.begin().await;
    let general = link.channel("general");
    let said: Vec<u64> = (0..60)
        .map(|n| link.fake().say(general, 5, &format!("line {n}")))
        .collect();
    let fifteenth = link.copy_of(said[14]).await;
    until("a few lines", async || link.words(fifteenth).await).await;
    link.restart().await;
    let after = link.fake().say(general, 6, "after all of it");
    let last = link.copy_of(after).await;
    until("the last line", async || link.words(last).await).await;
    link.settled().await;
    for (n, id) in said.iter().enumerate() {
        let here = link.words(link.copy_of(*id).await).await;
        assert_eq!(here, Some(format!("line {n}")));
    }
}
