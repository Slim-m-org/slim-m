// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people do here while a copy runs, and the numbers and times that have to come out right.

use std::time::Duration;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_fake_discord::world::Form;
use slimm_server::discord::import::{self, Options, WaitingFor};
use slimm_server::hub::{Event, MessageEvent};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::world::Side;

const FIRST_LIVE: i64 = 1 << 40;

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

/// A copy that is on its way, slowly enough to do something meanwhile.
async fn running(prefix: &str, spec: Spec) -> Side {
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 15);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    side.fake.faults().change(|plan| plan.latency_ms = 60);
    side
}

async fn here(side: &Side, channel: u64) -> ChannelId {
    ChannelId(Snowflake(channel).imported_uuid(Kind::Channel, &side.key().await))
}

async fn says(side: &Side, channel: ChannelId) -> MessageId {
    let id = MessageId(Uuid::now_v7());
    let message = NewMessage::plain(channel, side.admin, id, "said here");
    side.state.store.send_message(message).await.unwrap();
    id
}

/// The number an object is known by because it was written down.
async fn written(side: &Side, kind: Kind, id: Uuid) -> Option<u64> {
    let number: Option<i64> =
        sqlx::query_scalar("SELECT snowflake FROM discord_id_overrides WHERE kind = ? AND id = ?")
            .bind(kind as i64)
            .bind(id)
            .fetch_optional(&side.pool)
            .await
            .unwrap();
    number.map(|number| number as u64)
}

async fn assert_time_rises(side: &Side) {
    let wrong = side
        .count(
            "SELECT COUNT(*) FROM (SELECT created_at, LAG(created_at) OVER (PARTITION BY channel_id ORDER BY seq) AS before
               FROM messages) WHERE created_at < before",
        )
        .await;
    assert_eq!(wrong, 0, "messages older than the one before them");
}

#[tokio::test(flavor = "multi_thread")]
async fn time_rises_with_the_number_whatever_is_said_meanwhile() {
    let side = running("import-live", small()).await;
    let world = side.fake.world();
    let (general, empty) = (&world.channels[6], &world.channels[15]);
    assert_eq!((empty.name.as_str(), empty.size), ("empty", 0));
    // The made-up Discord tells time in seconds; the empty channel was seen before this one.
    side.fake.faults().change(|plan| plan.latency_ms = 300);
    tokio::time::sleep(Duration::from_millis(1100)).await;
    let mut last = Vec::new();
    for channel in [general.id, empty.id] {
        // Discord's line is the older one and still arrives after ours.
        side.fake.say(channel, 2, "said there first");
        tokio::time::sleep(Duration::from_millis(30)).await;
        last.push(says(&side, here(&side, channel).await).await);
    }
    assert_eq!(side.status().await.state, "running");
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    side.assert_same().await;
    assert_time_rises(&side).await;
    for ours in last {
        let (seq, time): (i64, i64) =
            sqlx::query_as("SELECT seq, created_at FROM messages WHERE id = ?")
                .bind(ours)
                .fetch_one(&side.pool)
                .await
                .unwrap();
        assert_eq!(seq, FIRST_LIVE);
        let (late, said_at): (i64, i64) = sqlx::query_as(
            "SELECT m.created_at, json_extract(e.body, '$.said_at') FROM messages m
               JOIN imported_message_extras e ON e.message_id = m.id
              WHERE m.seq = ? AND m.channel_id = (SELECT channel_id FROM messages WHERE id = ?)",
        )
        .bind(FIRST_LIVE + 1)
        .bind(ours)
        .fetch_one(&side.pool)
        .await
        .unwrap();
        assert_eq!(late, time);
        assert!(said_at < time);
    }

    // The next copy brings more, and what was said here since stays where it is.
    side.fake.say(general.id, 3, "and again");
    tokio::time::sleep(Duration::from_millis(30)).await;
    says(&side, here(&side, general.id).await).await;
    side.begin_agreed().await;
    side.start(Options {
        check: import::Check::Full,
        ..Options::default()
    })
    .await;
    side.done().await;
    side.assert_same().await;
    assert_time_rises(&side).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn bots_find_everything_by_the_number_it_had() {
    let side = Side::new("import-numbers", small()).await;
    let world = side.fake.world();
    let general = &world.channels[6];
    side.begin_agreed().await;
    // Somebody here has a message whose id spells the number of one on Discord.
    let number = Snowflake(side.expected(general)[10]);
    let squatter = number.imported_uuid(Kind::Message, &[9; 32]);
    let lobby = Uuid::now_v7();
    sqlx::query("INSERT INTO channels (id, name, kind, position, created_at) VALUES (?, 'lobby', 'text', 0, 1)")
        .bind(lobby)
        .execute(&side.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO messages (id, channel_id, author_id, seq, content, created_at) VALUES (?, ?, ?, 1, 'mine', ?)")
        .bind(squatter)
        .bind(lobby)
        .bind(side.admin)
        .bind(number.unix_ms() as i64)
        .execute(&side.pool)
        .await
        .unwrap();
    side.start(Options::default()).await;
    side.done().await;
    side.assert_same().await;

    let key = side.key().await;
    let copied = number.imported_uuid(Kind::Message, &key);
    assert_eq!(written(&side, Kind::Message, squatter).await, None);
    let own = written(&side, Kind::Message, copied).await.unwrap();
    assert_ne!(own, number.0);

    let guild: i64 = sqlx::query_scalar(
        "SELECT snowflake FROM discord_id_overrides WHERE kind = 1 AND id = (SELECT id FROM roles WHERE is_everyone = 1)",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert_eq!(guild as u64, world.guild);

    let mut seen = 0;
    for thread in world.channels.iter().filter(|c| c.is_thread()) {
        if thread.form == Form::Private {
            continue;
        }
        let id = here(&side, thread.id).await;
        assert_eq!(written(&side, Kind::Channel, id.0).await, Some(thread.id));
        let first = Snowflake(thread.id).imported_uuid(Kind::Message, &key);
        assert_eq!(written(&side, Kind::Message, first).await, Some(thread.id));
        let parent: Option<Uuid> =
            sqlx::query_scalar("SELECT parent_message_id FROM channels WHERE id = ?")
                .bind(id)
                .fetch_one(&side.pool)
                .await
                .unwrap();
        let parent = parent.expect("every thread hangs off something");
        if parent != first {
            // A line made here must not answer to the thread's number.
            let made = written(&side, Kind::Message, parent).await.unwrap();
            assert_ne!(made, thread.id);
            seen += 1;
        }
    }
    assert!(seen > 3);
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_erased_during_the_copy_is_not_written_down_again() {
    let side = running("import-erase-live", small()).await;
    let (discord, account): (i64, UserId) = sqlx::query_as(
        "SELECT p.snowflake, p.user_id FROM imported_people p JOIN messages m ON m.author_id = p.user_id
          WHERE p.is_bot = 0 AND p.is_webhook = 0 GROUP BY p.user_id ORDER BY COUNT(*) DESC LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert!(import::erase(&side.state, account).await.unwrap());
    assert_eq!(side.status().await.state, "running");
    side.done().await;
    let left: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM messages WHERE author_id = ? AND (deleted_at IS NULL OR content != '')",
    )
    .bind(account)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let known: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM imported_people WHERE snowflake = ?")
        .bind(discord)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!((left, known), (0, 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn what_an_administrator_deletes_during_the_copy_stays_deleted() {
    let side = running("import-delete-live", small()).await;
    let store = &side.state.store;
    let world = side.fake.world();
    let channel = here(&side, world.channels[7].id).await;
    assert!(store.delete_channel(channel).await.unwrap());
    let role = Snowflake(world.roles[3]).imported_uuid(Kind::Role, &side.key().await);
    store
        .delete_role(slimm_server::ids::RoleId(role))
        .await
        .unwrap();
    side.done().await;
    assert!(store.channel(channel).await.unwrap().is_none());
    let roles: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM roles WHERE id = ?")
        .bind(role)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(roles, 0);

    // Whoever copies again wants the channel back.
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    assert!(store.channel(channel).await.unwrap().is_some());
}

/// All of them in one transaction kept everybody else waiting until their messages failed.
#[tokio::test(flavor = "multi_thread")]
async fn hundreds_of_threads_are_made_a_few_at_a_time() {
    let spec = Spec {
        messages: 4000,
        threads_every: 10,
        ..small()
    };
    let side = Side::new("import-many-threads", spec).await;
    let threads = side.fake.world().channels.iter().filter(|c| c.is_thread());
    let all = threads.count() as i64;
    assert!(all > 300);
    side.begin_agreed().await;
    side.start(Options {
        files: false,
        avatars: false,
        ..Options::default()
    })
    .await;
    let mut steps = std::collections::BTreeSet::new();
    loop {
        let made = side.count("SELECT COUNT(*) FROM channels").await;
        steps.insert(made);
        if made >= all {
            break;
        }
        tokio::task::yield_now().await;
    }
    assert!(steps.len() > 3, "seen only {steps:?}");
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn hiding_names_hides_the_account_names_too() {
    let side = Side::new("import-hidden", small()).await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    let names = "SELECT COUNT(*) FROM users u JOIN imported_people p ON p.user_id = u.id
                  WHERE p.is_bot = 0 AND p.is_webhook = 0 AND u.username = p.username";
    let before = side.count(names).await;
    assert!(before > 10);
    side.imports().show_names(&side.state, false).await.unwrap();
    assert_eq!(side.count(names).await, 0);
    // Nor does the next copy bring them back.
    side.copy(Options::default()).await;
    assert_eq!(side.count(names).await, 0);
    side.imports().show_names(&side.state, true).await.unwrap();
    assert_eq!(side.count(names).await, before);
}

#[tokio::test(flavor = "multi_thread")]
async fn pictures_hidden_for_days_are_there_when_names_are_shown_again() {
    let side = Side::new("import-hidden-pictures", small()).await;
    side.copy(Options::default()).await;
    let (store, media) = (&side.state.store, &side.state.media);
    let pictured: Vec<UserId> = sqlx::query_scalar(
        "SELECT u.id FROM users u JOIN imported_people p ON p.user_id = u.id
          WHERE u.avatar_updated_at IS NOT NULL AND p.is_bot = 0 AND p.is_webhook = 0",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    assert!(!pictured.is_empty());
    side.imports().show_names(&side.state, false).await.unwrap();
    let days_later = std::time::SystemTime::now() + Duration::from_secs(3 * 24 * 60 * 60);
    slimm_server::blobs::collect_garbage(store, media, days_later)
        .await
        .unwrap();
    side.imports().show_names(&side.state, true).await.unwrap();
    for user in pictured {
        let shown = store.user_profile(user).await.unwrap().unwrap();
        assert!(shown.avatar_updated_at.is_some());
        assert!(media.read_avatar(&user.to_string()).await.is_ok());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_who_wrote_much_is_removed_a_block_at_a_time() {
    let side = Side::new("import-erase-blocks", small()).await;
    side.copy(Options::default()).await;
    side.with_keeper().await;
    let who: UserId = sqlx::query_scalar(
        "SELECT user_id FROM imported_people WHERE is_bot = 0 AND is_webhook = 0 LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    sqlx::query("UPDATE messages SET author_id = ? WHERE id IN (SELECT id FROM messages WHERE deleted_at IS NULL LIMIT 600)")
        .bind(who)
        .execute(&side.pool)
        .await
        .unwrap();
    let mut heard = side.state.hub.subscribe();
    let deletions = tokio::spawn(async move {
        let mut at = Vec::new();
        while at.len() < 600 {
            let event = heard.recv().await.unwrap();
            if matches!(event, Event::Message(MessageEvent::Deleted { .. })) {
                at.push(std::time::Instant::now());
            }
        }
        at
    });
    let began = std::time::Instant::now();
    assert!(import::erase(&side.state, who).await.unwrap());
    while side.state.store.user_profile(who).await.unwrap().is_some() {
        assert!(began.elapsed() < Duration::from_secs(60));
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    // Three blocks, and everybody connected has a moment to take each in.
    let at = deletions.await.unwrap();
    let pauses = at
        .windows(2)
        .filter(|two| two[1] - two[0] >= Duration::from_millis(190));
    assert!(pauses.count() >= 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_says_that_it_waits_while_discord_does_not_answer() {
    let side = running("import-live-away", small()).await;
    side.fake.faults().change(|plan| plan.error_every = 1);
    let began = std::time::Instant::now();
    let away = side.until(|s| s.progress.waiting_for.is_some()).await;
    assert!(began.elapsed() < Duration::from_secs(30), "told too late");
    assert_eq!(away.progress.waiting_for, Some(WaitingFor::Away));
    assert_eq!(away.state, "running");
    side.imports().pause(&side.state).await.unwrap();
    assert_eq!(side.status().await.progress.waiting_for, None);
}
