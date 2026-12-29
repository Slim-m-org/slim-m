// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a sleeping server is woken for. Each moment is held against the sweep that acts on it: the
//! sweep takes the thing at that moment and not before, and afterwards it is not named again.

use slimm_server::config::Config;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{NewMessage, Store};
use sqlx::SqlitePool;

use crate::support;

const DAY_MS: i64 = 24 * 60 * 60 * 1000;

struct World {
    store: Store,
    pool: SqlitePool,
    owner: UserId,
    channel: ChannelId,
    _guard: support::TestDbGuard,
}

async fn world(prefix: &str) -> World {
    let (path, guard) = support::TestDbGuard::new(prefix);
    let config = Config {
        database_path: path,
        ..Config::default()
    };
    let pool = slimm_server::db::connect(&config).await.unwrap();
    let store = Store::new(pool.clone());
    let owner = support::app::register_id(&store, "root").await;
    let channel = store.list_channels().await.unwrap()[0].id;
    World {
        store,
        pool,
        owner,
        channel,
        _guard: guard,
    }
}

impl World {
    async fn message(&self, channel: ChannelId, created_at: i64) -> MessageId {
        let id = MessageId::generate();
        let message = NewMessage::plain(channel, self.owner, id, "hello");
        let sent = self.store.send_message(message).await.unwrap().message.id;
        sqlx::query("UPDATE messages SET created_at = ? WHERE id = ?")
            .bind(created_at)
            .bind(sent)
            .execute(&self.pool)
            .await
            .unwrap();
        sent
    }

    /// Runs `sql` with `?1` the owner, `?2` the channel and `?3` `at`.
    async fn put(&self, sql: &'static str, at: i64) {
        let put = sqlx::query(sql).bind(self.owner).bind(self.channel);
        put.bind(at).execute(&self.pool).await.unwrap();
    }

    async fn ages_out(&self, sweep: &str) -> Vec<i64> {
        let found = self.store.ageing_out().await.unwrap();
        let of_this = found.iter().filter(|found| found.sweep == sweep);
        of_this.map(|found| found.at).collect()
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

#[tokio::test]
async fn a_new_space_has_nothing_due() {
    let w = world("slimm-due-none").await;
    assert_eq!(w.store.next_appointment().await.unwrap(), None);
    assert_eq!(w.store.ageing_out().await.unwrap(), []);
}

#[tokio::test]
async fn the_first_of_all_appointments_is_named() {
    let w = world("slimm-due-first").await;
    let now = now_ms();
    let message = w.message(w.channel, now).await;
    w.put(
        "INSERT INTO data_exports (id, user_id, kind, status, created_at, expires_at)
         VALUES (?2, ?1, 'member', 'ready', 1, ?3)",
        now + 9000,
    )
    .await;
    assert_eq!(w.store.next_appointment().await.unwrap(), Some(now + 9000));

    w.store
        .schedule_scene_refresh(message, (now + 5000, now + DAY_MS), true)
        .await
        .unwrap();
    assert_eq!(w.store.next_appointment().await.unwrap(), Some(now + 5000));

    sqlx::query(
        "INSERT INTO polls (message_id, channel_id, question, close_at, created_at) VALUES (?, ?, 'q', ?, 1)",
    )
    .bind(message)
    .bind(w.channel)
    .bind(now - 1000)
    .execute(&w.pool)
    .await
    .unwrap();
    assert_eq!(w.store.next_appointment().await.unwrap(), Some(now - 1000));

    assert_eq!(w.store.take_ended_polls(0).await.unwrap().len(), 1);
    assert_eq!(w.store.next_appointment().await.unwrap(), Some(now + 5000));
    w.store.clear_scene_refresh(message).await.unwrap();
    let expired = w.store.expire_data_exports(now + 9000).await.unwrap();
    assert_eq!(expired.len(), 1);
    assert_eq!(w.store.next_appointment().await.unwrap(), None);
}

#[tokio::test]
async fn a_message_is_due_when_the_window_of_its_channel_ends() {
    let w = world("slimm-due-message").await;
    let now = now_ms();
    w.message(w.channel, now - 5 * DAY_MS).await;
    let young = w.message(w.channel, now).await;
    assert!(w.ages_out("message_retention").await.is_empty(), "kept");

    w.store.set_message_retention_days(30).await.unwrap();
    assert_eq!(w.ages_out("message_retention").await, [now + 25 * DAY_MS]);

    let short = w.store.create_channel("short", "text").await.unwrap().id;
    w.message(short, now - DAY_MS).await;
    sqlx::query(
        "INSERT INTO channel_retention (channel_id, retention_days, updated_at) VALUES (?, 3, 1)",
    )
    .bind(short)
    .execute(&w.pool)
    .await
    .unwrap();
    assert_eq!(w.ages_out("message_retention").await, [now + 2 * DAY_MS]);

    // With its window at a day everything old is due, and the sweep that runs then leaves the rest.
    w.store.set_message_retention_days(1).await.unwrap();
    assert_eq!(w.ages_out("message_retention").await, [now - 4 * DAY_MS]);
    let pruned = w.store.sweep_message_retention().await.unwrap().pruned;
    assert_eq!(pruned.len(), 1);
    let kept: i64 = sqlx::query_scalar("SELECT created_at FROM messages WHERE id = ?")
        .bind(young)
        .fetch_one(&w.pool)
        .await
        .unwrap();
    assert_eq!(w.ages_out("message_retention").await, [kept + DAY_MS]);
}

#[tokio::test]
async fn what_is_left_in_a_deleted_channel_is_due_whatever_the_window() {
    let w = world("slimm-due-gone").await;
    let now = now_ms();
    let gone = w.store.create_channel("gone", "text").await.unwrap().id;
    w.message(gone, now - 1000).await;
    sqlx::query("UPDATE channels SET deleted_at = ? WHERE id = ?")
        .bind(now)
        .bind(gone)
        .execute(&w.pool)
        .await
        .unwrap();
    let due = w.ages_out("message_retention").await;
    assert_eq!(due, [now - 1000]);
    let pruned = w.store.sweep_message_retention().await.unwrap().pruned;
    assert_eq!(pruned.len(), 1);
    assert!(w.ages_out("message_retention").await.is_empty());
}

/// Each row is one thing with an age limit, and `at` the moment that its own sweep first takes it.
#[tokio::test]
async fn every_other_limit_is_named_to_the_millisecond_and_gone_after_its_sweep() {
    let w = world("slimm-due-limits").await;
    let now = now_ms();
    // One second past each limit, as its sweep counts it.
    let past = |days: i64| now - days * DAY_MS - 1000;

    w.put(
        "INSERT INTO voice_call_events (user_id, channel_id, at, kind) VALUES (?1, ?2, ?3, 'joined')",
        past(30),
    )
    .await;
    assert_eq!(w.ages_out("call_history").await, [now - 1000]);
    assert_eq!(w.store.sweep_voice_events().await.unwrap(), 1);
    assert!(w.ages_out("call_history").await.is_empty());

    w.put(
        "INSERT INTO voice_sessions (user_id, channel_id, left_at, sid, joined_at) VALUES (?1, ?2, ?3, 's', 1)",
        past(30),
    )
    .await;
    assert_eq!(w.ages_out("voice_sessions").await, [now - 1000]);
    assert_eq!(w.store.sweep_voice_sessions().await.unwrap(), 1);
    assert!(w.ages_out("voice_sessions").await.is_empty());

    w.put(
        "INSERT INTO debug_logs (user_id, note, created_at, app_version, platform, log, size_bytes)
         VALUES (?1, CASE WHEN ?2 IS NULL THEN '' ELSE 'n' END, ?3, '1', 'linux', 'x', 1)",
        past(30),
    )
    .await;
    assert_eq!(w.ages_out("token").await, [now - 1000]);
    assert_eq!(w.store.sweep_debug_logs().await.unwrap(), 1);
    assert!(w.ages_out("token").await.is_empty());

    w.store
        .set_call_transcript_retention_days(Some(7))
        .await
        .unwrap();
    w.put(
        "INSERT INTO call_transcripts (id, started_by, channel_id, ended_at, started_at, mode)
         VALUES (x'01900000000070008000000000000001', ?1, ?2, ?3, 1, 'always')",
        past(7),
    )
    .await;
    assert_eq!(w.ages_out("call_transcripts").await, [now - 1000]);
    assert_eq!(w.store.sweep_call_transcripts(now).await.unwrap(), 1);
    assert!(w.ages_out("call_transcripts").await.is_empty());

    w.put(
        "INSERT INTO trial_accounts (user_id, created_at, last_seen_at)
         SELECT ?1, 1, ?3 WHERE ?2 IS NOT NULL",
        past(7),
    )
    .await;
    assert_eq!(w.ages_out("trial_accounts").await, [now - 1000]);
    assert_eq!(w.store.idle_trial_accounts(now).await.unwrap(), [w.owner]);
}

#[tokio::test]
async fn a_copy_that_nobody_goes_on_with_ends_sooner_when_it_is_from_a_file() {
    let w = world("slimm-due-copies").await;
    for (origin, days) in [("discord", 14), ("slack", 7)] {
        sqlx::query("DELETE FROM discord_imports")
            .execute(&w.pool)
            .await
            .unwrap();
        sqlx::query(
            "INSERT INTO discord_imports (id, state, origin, created_at, updated_at) VALUES (x'0a', 'ready', ?, 1, 1000)",
        )
        .bind(origin)
        .execute(&w.pool)
        .await
        .unwrap();
        let next = w.store.next_appointment().await.unwrap();
        assert_eq!(next, Some(1000 + days * DAY_MS), "{origin}");
    }
}
