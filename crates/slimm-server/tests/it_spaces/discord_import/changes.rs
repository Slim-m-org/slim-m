// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happens on Discord during a copy or between two, and here in the meantime.

use serde_json::json;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::permissions::VIEW_CHANNEL as VIEW;
use slimm_fake_discord::world::Form;
use slimm_fake_discord::{Overwrite, Spec};
use slimm_server::discord::import::{Check, Options};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::world::{Side, about};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

/// Opens a post in the forum and a thread on an old message, both with something in them.
fn open_two(side: &Side) -> [(u64, Vec<u64>); 2] {
    let world = side.fake.world();
    let (general, forum) = (&world.channels[6], &world.channels[11]);
    let post = side.fake.open_thread(forum.id, None, "a late post");
    let first = side.fake.say_as(Some(post), (post, 3), "the post itself");
    let answer = side.fake.say(post, 4, "an answer");
    let on = side.expected(general)[30];
    let thread = side.fake.open_thread(general.id, Some(on), "a late thread");
    let said = side.fake.say(thread, 5, "said in the thread");
    [(post, vec![first, answer]), (thread, vec![said])]
}

async fn assert_open(side: &Side, threads: &[(u64, Vec<u64>)]) {
    for (thread, said) in threads {
        assert_eq!(&side.held(*thread).await, said);
        let id = side.id(Kind::Channel, *thread).await;
        let (parent, deleted): (Option<Uuid>, Option<i64>) =
            sqlx::query_as("SELECT parent_message_id, deleted_at FROM channels WHERE id = ?")
                .bind(id)
                .fetch_one(&side.pool)
                .await
                .unwrap();
        assert!(
            parent.is_some() && deleted.is_none(),
            "{parent:?} {deleted:?}"
        );
    }
    // The one on an old message hangs off that message, not off a line made for it.
    let on = side.id(Kind::Message, threads[1].0).await;
    let id = side.id(Kind::Channel, threads[1].0).await;
    let parent: Option<Uuid> =
        sqlx::query_scalar("SELECT parent_message_id FROM channels WHERE id = ?")
            .bind(id)
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert_eq!(parent, Some(on));
}

#[tokio::test(flavor = "multi_thread")]
async fn threads_opened_during_the_copy_are_seen() {
    let side = Side::new("import-late-threads", small()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 25);
    side.start(Options::default()).await;
    // The largest channel is read first, so its old messages are here by now.
    side.until(|s| s.phase == "history" && s.progress.messages > 1000)
        .await;
    let threads = open_two(&side);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    assert_open(&side, &threads).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn threads_opened_between_two_copies_are_seen() {
    let side = Side::new("import-later-threads", small()).await;
    side.copy(Options::default()).await;
    let threads = open_two(&side);
    side.copy(Options::default()).await;
    assert_open(&side, &threads).await;
    side.assert_same().await;
}

/// Whether somebody who opens the channel finds the thread, and what it hangs off.
async fn hangs_off(side: &Side, thread: u64) -> Option<(Uuid, String)> {
    sqlx::query_as(
        "SELECT m.id, m.content FROM channels c JOIN messages m ON m.id = c.parent_message_id
          WHERE c.id = ? AND c.deleted_at IS NULL AND m.deleted_at IS NULL",
    )
    .bind(side.id(Kind::Channel, thread).await)
    .fetch_optional(&side.pool)
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_thread_outlives_the_message_it_was_opened_on() {
    let side = Side::new("import-thread-outlives", small()).await;
    let world = side.fake.world();
    let general = world.channels[6].id;
    let mut on_messages = world.threads().filter(|t| {
        t.form == Form::FromMessage && t.parent == Some(general) && !side.expected(t).is_empty()
    });
    let thread = on_messages.next().unwrap();
    side.copy(Options::default()).await;
    let before = hangs_off(&side, thread.id).await.unwrap();
    let said = side.held(thread.id).await;

    side.fake.delete(general, thread.id);
    // A copy can go on for hours after that, so nobody waits for its end.
    for sql in [
        "CREATE TABLE seen_in (phase TEXT)",
        "CREATE TRIGGER sees AFTER UPDATE OF parent_message_id ON channels WHEN NEW.parent_message_id IS NOT NULL
         BEGIN INSERT INTO seen_in SELECT phase FROM discord_imports WHERE state = 'running'; END",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    side.copy(Options::default()).await;
    let phases: Vec<String> = sqlx::query_scalar("SELECT phase FROM seen_in")
        .fetch_all(&side.pool)
        .await
        .unwrap();
    assert_eq!(phases, ["history"]);
    let after = hangs_off(&side, thread.id).await.unwrap();
    assert_ne!(after.0, before.0);
    assert_eq!(after.1, format!("*started a thread: {}*", thread.name));
    assert_eq!(side.held(thread.id).await, said);
    side.assert_same().await;

    // Once is enough.
    side.copy(Options::default()).await;
    assert_eq!(hangs_off(&side, thread.id).await, Some(after));
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn what_was_said_in_a_thread_before_it_was_archived_arrives() {
    let side = Side::new("import-archived", small()).await;
    let general = &side.fake.world().channels[6];
    let on = side.expected(general)[30];
    let thread = side.fake.open_thread(general.id, Some(on), "short");
    let first = side.fake.say(thread, 5, "first");
    side.copy(Options::default()).await;
    assert_eq!(side.held(thread).await, [first]);
    tokio::time::sleep(std::time::Duration::from_millis(1100)).await;
    let second = side.fake.say(thread, 6, "second");
    side.fake.archive(thread);
    side.copy(Options::default()).await;
    assert_eq!(side.held(thread).await, [first, second]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_hole_of_ten_thousand_messages_is_filled() {
    let spec = Spec {
        messages: 14_000,
        biggest: 0.8,
        threads_every: 1_000_000,
        files: false,
        ..small()
    };
    let side = Side::new("import-large-hole", spec).await;
    side.copy(Options::default()).await;
    // Replies and threads would hold single messages, and then it is many small holes.
    sqlx::query("UPDATE messages SET reply_to_id = NULL")
        .execute(&side.pool)
        .await
        .unwrap();
    let gone = sqlx::query(
        "DELETE FROM messages WHERE id IN (SELECT id FROM (
            SELECT m.id, ROW_NUMBER() OVER (ORDER BY m.seq) AS nth FROM messages m
              JOIN discord_channels d ON d.channel_id = m.channel_id WHERE d.name = 'general' AND d.kind = 0)
          WHERE nth BETWEEN 201 AND 10206 AND nth % 1500 != 0)",
    )
    .execute(&side.pool)
    .await
    .unwrap()
    .rows_affected();
    assert_eq!(gone, 10_000);
    // The six left within the hole are gone on Discord, and so are ten just below it.
    let general = side.fake.world().channels[6].id;
    for id in &side.held(general).await[190..206] {
        side.fake.delete(general, *id);
    }
    side.copy(Options {
        check: Check::Full,
        ..Options::default()
    })
    .await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_that_was_closed_on_discord_gets_nothing_new_until_it_is_closed_here() {
    let side = Side::new("import-closed", small()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let channel = world.channels[7].id;
    let before = side.held(channel).await;
    let rule = Overwrite {
        target: world.guild,
        is_person: false,
        allow: 0,
        deny: VIEW,
    };
    side.fake.set_rules(channel, &[rule]);
    let secret = side.fake.say(channel, 3, "for few eyes");
    let report = side.copy(Options::default()).await;
    assert_eq!(side.held(channel).await, before);
    assert_eq!(about(&report, "closed_on_discord"), ["off-topic"]);

    let here = ChannelId(side.id(Kind::Channel, channel).await);
    let store = &side.state.store;
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    store
        .set_role_overwrite(here, everyone, none, view)
        .await
        .unwrap();
    let report = side.copy(Options::default()).await;
    assert_eq!(side.held(channel).await.last(), Some(&secret));
    assert_eq!(about(&report, "closed_on_discord").len(), 0);
}

/// One channel's count, which has to be what the list of channels says as well.
async fn unread(side: &Side, user: UserId, channel: u64) -> i64 {
    let channel = ChannelId(side.id(Kind::Channel, channel).await);
    let store = &side.state.store;
    let count = store.unread_count(user, channel).await.unwrap();
    let listed = store.read_states_for(user, &[channel]).await.unwrap();
    assert_eq!(listed[0].unread, count);
    count
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_makes_nothing_unread_and_writes_no_mark_per_thread() {
    let side = Side::new("import-marks", small()).await;
    let store = &side.state.store;
    let early = store.create_user("robin", "Robin").await.unwrap().id;
    side.copy(Options::default()).await;
    let marks = side
        .count("SELECT COUNT(*) FROM read_states r JOIN discord_channels d ON d.channel_id = r.channel_id")
        .await;
    assert_eq!(marks, 0);
    let late = store.create_user("sam", "Sam").await.unwrap().id;
    let world = side.fake.world();
    let general = world.channels[6].id;
    let thread = world.threads().next().unwrap().id;
    let everybody = [side.admin, early, late];
    for user in everybody {
        for channel in [general, thread] {
            assert_eq!(unread(&side, user, channel).await, 0);
        }
    }
    let here = ChannelId(side.id(Kind::Channel, general).await);
    store.mark_read(early, here, i64::MAX).await.unwrap();
    // Somebody opens it for the first time in the middle, and nothing after that is news either.
    let middle: i64 = sqlx::query_scalar(
        "SELECT seq FROM messages WHERE channel_id = ? ORDER BY seq LIMIT 1 OFFSET 20",
    )
    .bind(here)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    store.mark_read(late, here, middle).await.unwrap();
    assert_eq!(unread(&side, late, general).await, 0);

    // The next copy adds after them: they had read to the end and still have.
    side.fake.say(general, 3, "said since");
    side.copy(Options::default()).await;
    for user in everybody {
        assert_eq!(unread(&side, user, general).await, 0);
    }

    // Something said here is news, and stays it when more arrives behind it.
    let id = slimm_server::ids::MessageId(Uuid::now_v7());
    let message = slimm_server::store::NewMessage::plain(here, side.admin, id, "said here");
    store.send_message(message).await.unwrap();
    assert_eq!(unread(&side, early, general).await, 1);
    assert_eq!(unread(&side, late, general).await, 1);
    side.fake.say(general, 3, "and more");
    side.copy(Options::default()).await;
    assert_eq!(unread(&side, early, general).await, 2);
    assert_eq!(unread(&side, late, general).await, 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_deleted_channel_comes_back_with_its_messages() {
    let side = Side::new("import-revived", small()).await;
    side.copy(Options::default()).await;
    let store = &side.state.store;
    let channel = &side.fake.world().channels[7];
    let here = ChannelId(side.id(Kind::Channel, channel.id).await);
    // One message was taken out on its own before, and that stays so.
    let removed = side.expected(channel)[3];
    let id = slimm_server::ids::MessageId(side.id(Kind::Message, removed).await);
    store.delete_message(id, side.admin).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert!(store.delete_channel(here).await.unwrap());
    let state = &side.state;
    slimm_server::run_message_retention_sweep_pass(store, &state.media, &state.hub).await;
    assert_eq!(side.held(channel.id).await, Vec::<u64>::new());

    side.copy(Options::default()).await;
    let mut expected = side.expected(channel);
    expected.retain(|id| *id != removed);
    assert_eq!(side.held(channel.id).await, expected);
    assert!(store.channel(here).await.unwrap().is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_late_thread_adds_nothing_to_a_channel_that_is_left_alone() {
    let side = Side::new("import-late-closed", small()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let (general, off_topic) = (world.channels[6].id, world.channels[7].id);
    let here = ChannelId(side.id(Kind::Channel, off_topic).await);
    let messages = async || -> i64 {
        sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE channel_id = ?")
            .bind(here)
            .fetch_one(&side.pool)
            .await
            .unwrap()
    };
    let before = messages().await;
    let thread = side.fake.open_thread(off_topic, None, "a late one");
    side.fake.say(thread, 5, "said in it");
    let only = Options {
        channels: Some(vec![Snowflake(general)]),
        ..Options::default()
    };
    side.copy(only).await;
    assert_eq!(messages().await, before);
    let rule = Overwrite {
        target: world.guild,
        is_person: false,
        allow: 0,
        deny: VIEW,
    };
    side.fake.set_rules(off_topic, &[rule]);
    let report = side.copy(Options::default()).await;
    assert_eq!(messages().await, before);
    assert_eq!(about(&report, "closed_on_discord"), ["off-topic"]);
    assert_eq!(side.held(thread).await, Vec::<u64>::new());

    // Open again, it gets the line the thread hangs off, and nobody has to be told of it.
    side.fake.set_rules(off_topic, &[]);
    let report = side.copy(Options::default()).await;
    assert_eq!(messages().await, before + 1);
    assert_eq!(about(&report, "thread_hidden").len(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn threads_that_nobody_sees_are_in_the_report() {
    let side = Side::new("import-hidden-threads", small()).await;
    side.copy(Options::default()).await;
    let general = side.fake.world().channels[6].id;
    let thread = side.fake.open_thread(general, None, "a late one");
    side.fake.say(thread, 5, "said in it");
    side.copy(Options::default()).await;
    // The line it hung off is gone, and its channel is not part of the next copy.
    let id = side.id(Kind::Channel, thread).await;
    sqlx::query("UPDATE channels SET parent_message_id = NULL WHERE id = ?")
        .bind(id)
        .execute(&side.pool)
        .await
        .unwrap();
    let only = Options {
        channels: Some(vec![Snowflake(side.fake.world().channels[7].id)]),
        ..Options::default()
    };
    let report = side.copy(only).await;
    assert_eq!(about(&report, "thread_hidden"), ["general"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_is_said_in_a_thread_that_is_archived_at_the_last_moment_arrives() {
    let side = Side::new("import-archived-last", small()).await;
    let general = &side.fake.world().channels[6];
    let on = side.expected(general)[30];
    let thread = side.fake.open_thread(general.id, Some(on), "short");
    let first = side.fake.say(thread, 5, "first");
    side.begin_agreed().await;
    side.start(Options {
        files: false,
        avatars: false,
        ..Options::default()
    })
    .await;
    side.until(|s| s.phase == "history").await;
    side.fake.faults().change(|plan| plan.latency_ms = 150);
    side.until(|s| s.phase == "finishing").await;
    let asked = |what: &str| side.fake.asked().get(what).copied().unwrap_or(0);
    // The threads are listed once more, and after that only the open ones are.
    let begun = asked("guilds/threads/active");
    let listed = async |more: u64| {
        while asked("guilds/threads/active") < begun + more {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
    };
    listed(1).await;
    let channels = asked("guilds/channels");
    while asked("guilds/channels") == channels {
        tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    }
    let second = side.fake.say(thread, 6, "second");
    side.fake.archive(thread);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    assert_eq!(side.held(thread).await, [first, second]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_deleted_here_is_no_work_for_a_later_copy() {
    let side = Side::new("import-deleted-here", small()).await;
    let general = side.fake.world().channels[6].id;
    let said = side.fake.say(general, 3, "a word too many");
    side.copy(Options::default()).await;
    let here = MessageId(side.id(Kind::Message, said).await);
    let store = &side.state.store;
    assert!(
        store
            .delete_message(here, side.admin)
            .await
            .unwrap()
            .deleted
    );
    let changed = json!({
        "content": "said otherwise",
        "edited_timestamp": "2031-01-01T00:00:00.000000+00:00",
        "reactions": [{ "count": 3, "emoji": { "id": null, "name": "x" } }],
    });
    side.fake.change(said, changed);
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "repaired").is_empty(), "{report:?}");
    assert!(!side.held(general).await.contains(&said));
    let reactions = "SELECT COUNT(*) FROM imported_reactions WHERE message_id = ?";
    let reactions: i64 = sqlx::query_scalar(reactions)
        .bind(here)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(reactions, 0);
}
