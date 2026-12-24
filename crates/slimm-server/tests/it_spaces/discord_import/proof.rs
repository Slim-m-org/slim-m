// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message that Discord showed and that is not here afterwards is read again, or reported.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::permissions::VIEW_CHANNEL;
use slimm_fake_discord::{Overwrite, Spec};
use slimm_server::discord::import::Options;
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::world::{Side, about};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

/// From now on the first `times` messages that say "lost" are gone as soon as they are written.
async fn lose(side: &Side, times: i64) {
    for sql in [
        "CREATE TABLE lost (times INTEGER NOT NULL)",
        "CREATE TRIGGER lose AFTER INSERT ON messages
           WHEN new.content = 'lost' AND (SELECT times FROM lost) > 0
         BEGIN
           UPDATE lost SET times = times - 1;
           DELETE FROM messages WHERE id = new.id;
         END",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    sqlx::query("INSERT INTO lost VALUES (?)")
        .bind(times)
        .execute(&side.pool)
        .await
        .unwrap();
}

/// A second copy with these new messages. Those that say "lost" get lost, `times` times in all.
async fn lost(texts: &[&str], times: i64) -> (Side, u64, Vec<(String, i64)>) {
    let side = Side::new("import-proof", small()).await;
    side.copy(Options::default()).await;
    let place = side.fake.world().channels[6].id;
    for text in texts {
        side.fake.say(place, 4, text);
    }
    lose(&side, times).await;
    let report = side.copy(Options::default()).await;
    let told = report.into_iter().filter(|one| one.kind == "lost");
    (
        side,
        place,
        told.map(|one| (one.subject, one.count)).collect(),
    )
}

#[tokio::test(flavor = "multi_thread")]
async fn what_got_lost_after_it_was_shown_is_read_again() {
    // In the middle, the newest, and the last two.
    for texts in [
        ["a", "lost", "c"],
        ["a", "b", "lost"],
        ["a", "lost", "lost"],
    ] {
        comes_back(&texts).await;
    }
}

async fn comes_back(texts: &[&str]) {
    let times = texts.iter().filter(|text| **text == "lost").count();
    let (side, _, told) = lost(texts, times as i64).await;
    let left: i64 = sqlx::query_scalar("SELECT times FROM lost")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(left, 0, "nothing was lost, so this proves nothing");
    side.assert_same().await;
    assert_eq!(told, [], "{texts:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn what_stays_lost_is_in_the_report() {
    let (side, place, told) = lost(&["a", "lost", "c"], 1000).await;
    let world = side.fake.world();
    let channel = world.channels.iter().find(|c| c.id == place).unwrap();
    assert_eq!(
        side.held(place).await.len() + 1,
        side.expected(channel).len()
    );
    assert_eq!(told, [(channel.name.clone(), 1)]);
}

/// A later copy that was stopped while it caught up, with a message gone from one channel.
async fn stopped_with_a_loss() -> (Side, u64) {
    let mut side = Side::new("import-proof-restart", small()).await;
    side.copy(Options::default()).await;
    let places: Vec<u64> = {
        let channels = side.fake.world().channels.iter();
        channels.filter(|c| c.kind == 0).map(|c| c.id).collect()
    };
    assert!(places.len() > 3, "{}", places.len());
    for place in &places {
        for text in ["first", "second", "third"] {
            side.fake.say(*place, 4, text);
        }
    }
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 60);
    side.start(Options::default()).await;
    let arrived = "SELECT COUNT(*) FROM messages WHERE content = 'third'";
    while side.count(arrived).await == 0 {
        assert_eq!(side.status().await.state, "running");
        tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    }
    side.restarted().await;
    let here = side.count(arrived).await;
    assert!(
        here < places.len() as i64,
        "all {here} came before the restart"
    );
    let (lost, place): (Uuid, i64) = sqlx::query_as(
        "SELECT m.id, d.snowflake FROM messages m JOIN discord_channels d USING (channel_id)
          WHERE m.content = 'second' LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let lost = sqlx::query("DELETE FROM messages WHERE id = ?").bind(lost);
    assert_eq!(lost.execute(&side.pool).await.unwrap().rows_affected(), 1);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    (side, place as u64)
}

#[tokio::test(flavor = "multi_thread")]
async fn what_stays_lost_because_discord_refuses_is_told_so() {
    let (side, place) = stopped_with_a_loss().await;
    side.fake
        .faults()
        .change(|plan| _ = plan.forbidden.insert(place));
    side.imports().start(&side.state, None).await.unwrap();
    let told = side.done().await.report.unwrap().differences;
    let lost: Vec<_> = told.iter().filter(|one| one.kind == "lost").collect();
    assert_eq!(lost.len(), 1, "{told:?}");
    assert_eq!(lost[0].count, 1);
    assert!(lost[0].detail.contains("refused to show them"), "{lost:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn what_got_lost_before_a_restart_is_found_after_it() {
    let (side, _) = stopped_with_a_loss().await;
    side.imports().start(&side.state, None).await.unwrap();
    let status = side.done().await;
    side.assert_same().await;
    let told = status.report.unwrap().differences;
    assert!(told.iter().all(|one| one.kind != "lost"), "{told:?}");
    assert_eq!(
        side.count("SELECT COUNT(*) FROM discord_caught_up").await,
        0
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_page_whose_place_is_taken_is_tried_again() {
    let side = Side::new("import-proof-taken", small()).await;
    side.copy(Options::default()).await;
    let place = side.fake.world().channels[6].id;
    let taken = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO messages (id, channel_id, seq, content, created_at)
         SELECT ?, channel_id, next_seq, 'in the way', 1 FROM channel_seq_counters
          WHERE channel_id = ? AND stream = 'message'",
    )
    .bind(taken)
    .bind(side.id(Kind::Channel, place).await)
    .execute(&side.pool)
    .await
    .unwrap();
    side.fake.say(place, 4, "needs that place");
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.until(|s| s.phase == "finishing" || s.state != "running")
        .await;
    // Only a copy that begins its steps again goes back to an earlier phase.
    let again = side.until(|s| s.phase != "finishing").await;
    assert_eq!((again.state, again.phase), ("running", "structure"));
    sqlx::query("DELETE FROM messages WHERE id = ?")
        .bind(taken)
        .execute(&side.pool)
        .await
        .unwrap();
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_number_in_two_channels_is_copied_once_and_named() {
    let side = Side::new("import-proof-twice", small()).await;
    side.copy(Options::default()).await;
    let channels = &side.fake.world().channels;
    let number = side.fake.say(channels[6].id, 4, "here");
    side.fake.say_as(Some(number), (channels[7].id, 4), "there");
    let report = side.copy(Options::default()).await;
    let taken: Vec<_> = report.iter().filter(|d| d.kind == "id_taken").collect();
    assert_eq!(taken.len(), 1, "{report:?}");
    assert_eq!(taken[0].count, 1);
    assert!(taken[0].detail.ends_with(&format!(": {number}")));
    assert!(about(&report, "lost").is_empty(), "{report:?}");
    let both = [
        side.held(channels[6].id).await,
        side.held(channels[7].id).await,
    ];
    assert_eq!(both.iter().flatten().filter(|n| **n == number).count(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_got_lost_comes_back_after_what_a_member_wrote_before_it() {
    let side = Side::new("import-proof-member", small()).await;
    side.with_keeper().await;
    side.copy(Options::default()).await;
    let place = side.fake.world().channels[6].id;
    let here = ChannelId(side.id(Kind::Channel, place).await);
    let mine = MessageId(Uuid::now_v7());
    let message = NewMessage::plain(here, side.admin, mine, "said here");
    side.state.store.send_message(message).await.unwrap();
    // Discord's clock has to be past it.
    tokio::time::sleep(std::time::Duration::from_millis(2100)).await;
    for text in ["lost", "lost"] {
        side.fake.say(place, 4, text);
    }
    lose(&side, 2).await;
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "lost").is_empty(), "{report:?}");
    side.assert_same().await;
    let last: Vec<String> = sqlx::query_scalar(
        "SELECT content FROM messages WHERE channel_id = ? ORDER BY seq DESC LIMIT 3",
    )
    .bind(here)
    .fetch_all(&side.pool)
    .await
    .unwrap();
    assert_eq!(last, ["lost", "lost", "said here"]);
    let falls = side
        .count(
            "SELECT COUNT(*) FROM (SELECT created_at, LAG(created_at) OVER
               (PARTITION BY channel_id ORDER BY seq) AS before FROM messages) WHERE before > created_at",
        )
        .await;
    assert_eq!(falls, 0);
}

/// Takes the newest message of a channel out here, as one that was shown while a copy caught up.
async fn lose_newest(side: &Side, place: u64) {
    let newest = *side.held(place).await.last().unwrap();
    let id = side.id(Kind::Message, newest).await;
    let gone = sqlx::query("DELETE FROM messages WHERE id = ?").bind(id);
    assert_eq!(gone.execute(&side.pool).await.unwrap().rows_affected(), 1);
    sqlx::query("INSERT INTO discord_caught_up VALUES (?, ?)")
        .bind(place as i64)
        .bind(newest as i64)
        .execute(&side.pool)
        .await
        .unwrap();
}

async fn listed(side: &Side) -> Vec<i64> {
    sqlx::query_scalar("SELECT channel FROM discord_caught_up ORDER BY channel")
        .fetch_all(&side.pool)
        .await
        .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn the_last_look_leaves_alone_what_the_copy_leaves_alone() {
    let side = Side::new("import-proof-chosen", small()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let [other, closed, gone] = [6, 7, 8].map(|n| world.channels[n].id);
    for place in [other, closed, gone] {
        lose_newest(&side, place).await;
    }
    let short = [side.held(other).await, side.held(closed).await];
    side.fake.remove_channel(gone);
    let rule = Overwrite {
        target: world.guild,
        is_person: false,
        allow: 0,
        deny: VIEW_CHANNEL,
    };
    side.fake.set_rules(closed, &[rule]);
    let chosen = Options {
        channels: Some(vec![Snowflake(closed), Snowflake(gone)]),
        ..Options::default()
    };
    let report = side.copy(chosen).await;
    assert_eq!(about(&report, "closed_on_discord").len(), 1, "{report:?}");
    assert!(about(&report, "lost").is_empty(), "{report:?}");
    assert_eq!([side.held(other).await, side.held(closed).await], short);
    let mut left = [other as i64, closed as i64];
    left.sort_unstable();
    assert_eq!(listed(&side).await, left);
}
