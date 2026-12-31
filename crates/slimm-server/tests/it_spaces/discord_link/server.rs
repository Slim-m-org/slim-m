// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, roles and people change, and the link ends.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::discord::link::Options;
use slimm_server::ids::ChannelId;
use slimm_server::store::NewPrivateThread;

use super::openings::{made_there, make_here};
use super::world::{Linked, number, until};

async fn name_here(link: &Linked, channel: u64) -> Option<String> {
    let sql = "SELECT name FROM channels WHERE id = ? AND deleted_at IS NULL";
    let id = link.here(channel).await;
    sqlx::query_scalar(sql)
        .bind(id)
        .fetch_optional(&link.side.pool)
        .await
        .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn channels_appear_and_change_on_both_sides() {
    let link = Linked::new("link-channels").await;
    let (ann, keeper) = (link.member("ann", None).await, link.keeper().await);
    let new = link.fake().make_channel(0, "Fresh Start", None);
    let first = link.fake().say(new, 5, "first");
    link.until_words(link.copy_of(first).await, Some("first"))
        .await;
    assert_eq!(name_here(&link, new).await.as_deref(), Some("fresh-start"));
    link.fake()
        .change_place(new, &json!({ "name": "better name", "topic": "words" }));
    until("the new name", async || {
        name_here(&link, new)
            .await
            .filter(|name| name == "better-name")
    })
    .await;

    let path = format!("/channels/{}", link.here(new).await);
    let (status, _) = link
        .ask(&keeper, ("PATCH", &path), json!({ "name": "Named Here" }))
        .await;
    assert!(status.is_success());
    until("the name there", async || {
        let all = link.fake().made();
        all.into_iter().find(|c| c["name"] == "named-here")
    })
    .await;

    let body = json!({ "id": uuid::Uuid::now_v7(), "name": "Made Here", "kind": "text" });
    let (status, made) = link.ask(&keeper, ("POST", "/channels"), body).await;
    assert!(status.is_success(), "{status} {made}");
    let made = made["id"].as_str().unwrap().parse().unwrap();
    link.say_in(&ann, made, json!({ "content": "right away" }))
        .await;
    let there = until("the channel there", async || {
        let all = link.fake().made();
        all.into_iter().find(|c| c["name"] == "made-here")
    })
    .await;
    link.there(number(&there), "right away").await;
    link.settled().await;
    let twins = "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL AND name LIKE 'made%'";
    assert_eq!(link.side.count(twins).await, 1);
}

/// On Discord a channel of its own would show it to everybody.
#[tokio::test(flavor = "multi_thread")]
async fn a_private_thread_stays_here() {
    let link = Linked::new("link-private-thread").await;
    let ann = link.member("ann", None).await;
    let general = link.here(link.channel("general")).await;
    let id = ChannelId(uuid::Uuid::now_v7());
    let thread = NewPrivateThread {
        id,
        under: ChannelId(general),
        name: "just us",
        slow_mode_seconds: 0,
        by: ann.id,
        invitable: true,
    };
    let store = &link.side.state.store;
    let turn = store.turn().await.unwrap();
    store.start_private_thread(turn, thread).await.unwrap();
    link.say_in(&ann, id.0, json!({ "content": "a secret" }))
        .await;
    let body = json!({ "id": uuid::Uuid::now_v7(), "name": "for all", "kind": "text" });
    let (status, _) = link
        .ask(&link.keeper().await, ("POST", "/channels"), body)
        .await;
    assert!(status.is_success());
    until("the open channel there", async || {
        let all = link.fake().made();
        all.into_iter().find(|c| c["name"] == "for-all")
    })
    .await;
    link.settled().await;
    let all = link.fake().made();
    assert!(all.iter().all(|c| c["name"] != "just-us"), "{all:?}");
    let armed: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM discord_link_channels WHERE channel_id = ?")
            .bind(id)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    assert_eq!(armed, 0);
}

/// It is closed here after the request left, so by then it does not look like the one that comes.
#[tokio::test(flavor = "multi_thread")]
async fn a_channel_closed_while_it_is_made_there_gets_no_twin() {
    let link = Linked::new("link-channel-twin").await;
    let keeper = link.keeper().await;
    let asked = || link.fake().asked()["guilds/channels"];
    let before = asked();
    // The news of the channel is here long before the answer that says which one it is.
    link.fake().faults().change(|plan| {
        plan.latency_ms = 1_500;
        plan.answer_ms = 2_000;
    });
    let made = make_here(&link, &keeper, "den").await;
    until("the request to leave", async || {
        (asked() == before + 2).then_some(())
    })
    .await;
    link.show_here(&keeper, (made, false)).await;
    made_there(&link, "den").await;
    until("its number to be written down", async || {
        let unmade = "SELECT COUNT(*) FROM discord_link_channels WHERE snowflake IS NULL";
        (link.side.count(unmade).await == 0).then_some(())
    })
    .await;
    link.fake().faults().change(|plan| {
        plan.latency_ms = 0;
        plan.answer_ms = 0;
    });
    link.settled().await;
    let twins = "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL AND name = 'den'";
    assert_eq!(link.side.count(twins).await, 1);
    link.until_way_out(made, false).await;
}

/// Another channel appears there while the link waits for Discord to make one, and somebody
/// speaks in it.
async fn appears_meanwhile(link: &Linked) -> (u64, u64) {
    let asked = || link.fake().asked()["guilds/channels"];
    let before = asked();
    link.fake().faults().change(|plan| plan.latency_ms = 4_000);
    make_here(link, &link.keeper().await, "den").await;
    until("the link to ask", async || (asked() > before).then_some(())).await;
    let other = link.fake().make_channel(0, "other", None);
    (other, link.fake().say(other, 5, "first"))
}

async fn assert_no_twins(link: &Linked) {
    link.settled().await;
    let twins =
        "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL AND name IN ('den', 'other')";
    assert_eq!(link.side.count(twins).await, 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_waits_while_a_channel_is_made_there() {
    let link = Linked::new("link-channel-slow").await;
    let general = link.channel("general");
    let said = link.fake().say(general, 5, "to go");
    let copy = link.copy_of(said).await;
    link.until_words(copy, Some("to go")).await;
    let (other, first) = appears_meanwhile(&link).await;
    link.fake().delete(general, said);
    let began = Instant::now();
    link.until_words(copy, None).await;
    assert!(began.elapsed() < Duration::from_secs(2), "it waited");
    made_there(&link, "den").await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.until_words(link.copy_of(first).await, Some("first"))
        .await;
    let second = link.fake().say(other, 5, "second");
    link.until_words(link.copy_of(second).await, Some("second"))
        .await;
    assert_no_twins(&link).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_thread_in_a_channel_that_appeared_meanwhile_comes_too() {
    let link = Linked::new("link-channel-slow-thread").await;
    let (other, first) = appears_meanwhile(&link).await;
    let thread = link.fake().open_thread(other, Some(first), "aside");
    link.fake().announce_channel(thread);
    let inside = link.fake().say(thread, 5, "in the thread");
    made_there(&link, "den").await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.until_words(link.copy_of(inside).await, Some("in the thread"))
        .await;
}

/// It is out of sight while it has no message to hang off, which is not the same as deleted.
#[tokio::test(flavor = "multi_thread")]
async fn a_thread_waiting_for_its_first_line_stays_linked() {
    let link = Linked::new("link-thread-out-of-sight").await;
    let general = link.channel("general");
    let first = link.fake().say(general, 5, "start");
    link.until_words(link.copy_of(first).await, Some("start"))
        .await;
    let thread = link.fake().open_thread(general, Some(first), "aside");
    link.fake().announce_channel(thread);
    let linked = async || {
        let sql =
            "SELECT COUNT(*) FROM discord_link_channels l JOIN channels c ON c.id = l.channel_id
                    WHERE l.snowflake = ? AND c.deleted_at IS NULL";
        let count: i64 = sqlx::query_scalar(sql)
            .bind(thread as i64)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
        count == 1
    };
    until("the thread here", async || linked().await.then_some(())).await;
    let hide = "UPDATE channels SET parent_message_id = NULL, deleted_at = 1 WHERE id =
                  (SELECT channel_id FROM discord_link_channels WHERE snowflake = ?)";
    let hide = sqlx::query(hide).bind(thread as i64);
    hide.execute(&link.side.pool).await.unwrap();
    // Making a channel there takes a round that looks for deleted ones first.
    make_here(&link, &link.keeper().await, "den").await;
    made_there(&link, "den").await;
    let kept =
        "SELECT COUNT(*) FROM discord_link_channels WHERE parent IS NOT NULL AND snowflake = ?";
    let kept: i64 = sqlx::query_scalar(kept)
        .bind(thread as i64)
        .fetch_one(&link.side.pool)
        .await
        .unwrap();
    assert_eq!(kept, 1, "the thread was unlinked");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_that_appeared_meanwhile_is_not_lost_in_a_crash() {
    let mut link = Linked::new("link-channel-slow-crash").await;
    let (_, first) = appears_meanwhile(&link).await;
    until("it to be noted", async || {
        let noted = "SELECT COUNT(*) FROM discord_link_unsettled WHERE last IS NOT NULL";
        (link.side.count(noted).await == 1).then_some(())
    })
    .await;
    link.heard(link.channel("general")).await;
    link.links().halt().await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.restart().await;
    link.until_words(link.copy_of(first).await, Some("first"))
        .await;
    made_there(&link, "den").await;
    assert_no_twins(&link).await;
}

/// Half of a channel that is being brought: a crash or a slow disk can leave it at that.
/// It was renamed there since, so only its id says which channel it is.
#[tokio::test(flavor = "multi_thread")]
async fn a_channel_on_its_way_here_is_not_sent_back() {
    let link = Linked::new("link-channel-half").await;
    let keeper = link.keeper().await;
    let there = link.fake().make_quietly(0, "from there", None);
    let half = link.here(there).await;
    for sql in [
        "INSERT INTO channels (id, name, kind, position, created_at)
         VALUES (?, 'its-old-name', 'text', 90, CAST(unixepoch('subsec') * 1000 AS INTEGER))",
        "INSERT INTO channel_seq_counters (channel_id, stream, next_seq) VALUES (?, 'message', 1099511627776)",
    ] {
        let half = sqlx::query(sql).bind(half);
        half.execute(&link.side.pool).await.unwrap();
    }
    let body = json!({ "id": uuid::Uuid::now_v7(), "name": "from here", "kind": "text" });
    let (status, _) = link.ask(&keeper, ("POST", "/channels"), body).await;
    assert!(status.is_success());
    let named = |name: &str| {
        let all = link.fake().made().into_iter();
        all.filter(|c| c["name"] == name).count()
    };
    until("the channel there", async || {
        (named("from-here") == 1).then_some(())
    })
    .await;
    link.settled().await;
    // Its event comes late and finishes it.
    link.fake().announce_channel(there);
    let said = link.fake().say(there, 5, "hello");
    link.until_words(link.copy_of(said).await, Some("hello"))
        .await;
    link.settled().await;
    let (stale, right) = (named("its-old-name"), named("from-there"));
    assert_eq!((stale, right), (0, 1), "a twin was made, or it was renamed");
    let here: String = sqlx::query_scalar("SELECT name FROM channels WHERE id = ?")
        .bind(half)
        .fetch_one(&link.side.pool)
        .await
        .unwrap();
    assert_eq!(here, "from-there");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_deleted_channel_goes_only_when_the_owner_chose_so() {
    let link = Linked::new("link-channel-delete").await;
    let one = link.fake().make_channel(0, "one", None);
    let two = link.fake().make_channel(0, "two", None);
    for channel in [one, two] {
        let said = link.fake().say(channel, 5, "here");
        link.until_words(link.copy_of(said).await, Some("here"))
            .await;
    }
    link.fake().remove_channel(one);
    let after = link.fake().say(two, 5, "after");
    link.until_words(link.copy_of(after).await, Some("after"))
        .await;
    assert!(name_here(&link, one).await.is_some());
    let options = Options {
        follow_channel_deletes: true,
        ..Options::default()
    };
    link.links()
        .choose(&link.side.state, (&options, None))
        .await
        .unwrap();
    link.fake().remove_channel(two);
    until("the channel to go", async || {
        name_here(&link, two).await.is_none().then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ban_there_follows_only_when_the_owner_chose_so() {
    let link = Linked::copied("link-bans", super::world::small()).await;
    let people = [6, 8].map(|n| link.fake().world().people.id(n));
    let ann = link.member("ann", Some(people[0])).await;
    let ben = link.member("ben", Some(people[1])).await;
    link.begin().await;
    let ban = |n: u64| {
        let user = link.fake().world().people.user(n);
        link.fake().tell("GUILD_BAN_ADD", json!({ "user": user }));
    };
    let is_out = async |who| link.side.state.store.is_removed(who).await.unwrap();
    ban(6);
    let general = link.channel("general");
    let after = link.fake().say(general, 5, "after the ban");
    link.until_words(link.copy_of(after).await, Some("after the ban"))
        .await;
    assert!(!is_out(ann.id).await);
    let options = Options {
        follow_bans: true,
        ..Options::default()
    };
    link.links()
        .choose(&link.side.state, (&options, None))
        .await
        .unwrap();
    ban(8);
    until("the ban here", async || is_out(ben.id).await.then_some(())).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_end_takes_the_webhooks_and_the_token_and_leaves_the_words() {
    let link = Linked::new("link-end").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    let mine = link.say(&keeper, general, "to stay").await;
    let there = number(&link.there(general, "to stay").await);
    assert_eq!(link.fake().webhooks().len(), 1);
    let (status, ended) = link
        .ask(&keeper, ("DELETE", "/discord-link"), Value::Null)
        .await;
    assert!(status.is_success(), "{status} {ended}");
    assert_eq!(ended["state"], "ended");
    until("no webhook", async || {
        link.fake().webhooks().is_empty().then_some(())
    })
    .await;
    let tokens = "SELECT (SELECT COUNT(*) FROM discord_links WHERE token IS NOT NULL OR session IS NOT NULL)
                       + (SELECT COUNT(*) FROM discord_link_webhooks WHERE token IS NOT NULL)
                       + (SELECT COUNT(*) FROM discord_link_channels) + (SELECT COUNT(*) FROM discord_link_outbox)";
    until("nothing left", async || {
        (link.side.count(tokens).await == 0).then_some(())
    })
    .await;
    link.delete(&keeper, (general, mine)).await;
    link.say(&keeper, general, "unheard").await;
    assert_eq!(link.side.count(tokens).await, 0);
    assert!(!link.fake().is_deleted(there));
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_there_ends_it_with_a_word() {
    let link = Linked::new("link-stop-there").await;
    let owner = link.fake().owner();
    link.fake().command(owner, "stop", None).await.unwrap();
    let ended = link.until_state("ended").await;
    assert!(ended.problem.is_some());
}

/// A topic can name another channel, which has another id on each side.
#[tokio::test(flavor = "multi_thread")]
async fn a_topic_names_the_same_channel_on_both_sides() {
    let link = Linked::new("link-topic").await;
    let keeper = link.keeper().await;
    let general = link.channel("general");
    let general_here = link.here(general).await;
    let new = link.fake().make_channel(0, "rules", None);
    let first = link.fake().say(new, 5, "first");
    link.until_words(link.copy_of(first).await, Some("first"))
        .await;
    link.fake()
        .change_place(new, &json!({ "topic": format!("talk in <#{general}>") }));
    let here = link.here(new).await;
    until("the topic here", async || {
        let topic: Option<String> = sqlx::query_scalar("SELECT topic FROM channels WHERE id = ?")
            .bind(here)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
        topic.filter(|topic| topic == "talk in #general")
    })
    .await;
    let topic = format!("ask in <#{general_here}>");
    let (status, _) = link
        .ask(
            &keeper,
            ("PATCH", &format!("/channels/{here}")),
            json!({ "topic": topic }),
        )
        .await;
    assert!(status.is_success());
    until("the topic there", async || {
        let mut all = link.fake().made().into_iter();
        all.find(|c| c["topic"] == format!("ask in <#{general}>"))
    })
    .await;
}
