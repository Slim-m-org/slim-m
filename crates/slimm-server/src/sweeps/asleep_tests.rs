// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever gives a sleeping sweep work rings it, or the work would wait.

use std::collections::HashSet;
use std::time::Duration;

use crate::alarm::Alarm;
use crate::config::Config;
use crate::data_key::DataKey;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::media::Sealing;
use crate::media::sealed_blob::BlobKeys;
use crate::presence::canvas_viewers::CanvasViewers;
use crate::store::discord_import::{Page, PlacedMessage};
use crate::store::{ChannelPatch, NewMessage, NewPoll, Removal, Store, TimerSpec, now_ms};
use crate::voice::VoiceService;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::Poll;
use uuid::Uuid;

async fn rang(alarm: &Alarm) -> bool {
    tokio::time::timeout(Duration::ZERO, alarm.rung())
        .await
        .is_ok()
}

struct Space {
    store: Store,
    pool: sqlx::SqlitePool,
    dir: std::path::PathBuf,
}

impl Drop for Space {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

async fn space() -> Space {
    let dir = std::env::temp_dir().join(format!("slimm-asleep-{}", uuid::Uuid::now_v7()));
    let config = Config {
        database_path: dir.join("slimm.db").to_string_lossy().into_owned(),
        ..Config::default()
    };
    let pool = crate::db::connect(&config).await.unwrap();
    let store = Store::new(pool.clone());
    Space { store, pool, dir }
}

#[tokio::test]
async fn a_new_poll_rings_and_says_when_it_ends() {
    let space = space().await;
    let store = &space.store;
    let author = store.create_user("ada", "Ada").await.unwrap().id;
    let channel = store.create_channel("votes", "text").await.unwrap().id;
    assert_eq!(store.next_poll_end_at().await.unwrap(), None);
    assert!(!rang(&store.alarms.poll_end).await);

    let close_at = now_ms() + 3_600_000;
    let poll = NewPoll {
        question: "When",
        options: &["now".to_owned(), "later".to_owned()],
        close_at: Some(close_at),
        ranked: false,
        multiple: false,
        reply_to_id: None,
    };
    let id = MessageId::generate();
    store
        .send_poll_message(channel, author, id, "", poll, None)
        .await
        .unwrap();
    assert!(rang(&store.alarms.poll_end).await);
    assert_eq!(store.next_poll_end_at().await.unwrap(), Some(close_at));
}

#[tokio::test]
async fn a_module_timer_rings_when_set_and_when_put_back() {
    let space = space().await;
    let store = &space.store;
    sqlx::query(
        "INSERT INTO installed_modules (id, name, version, artifact_sha256, installed_at) \
         VALUES ('m', 'M', '1', 'none', 0)",
    )
    .execute(&space.pool)
    .await
    .unwrap();
    assert_eq!(store.next_module_timer_at().await.unwrap(), None);

    let run_at = now_ms() - 1;
    let timer = TimerSpec {
        command: "go",
        key: "",
        input: "",
        channel_id: None,
        run_at,
        armed_by: None,
    };
    assert!(store.set_module_timer("m", &timer, 8).await.unwrap());
    assert!(rang(&store.alarms.module_timer).await);
    assert_eq!(store.next_module_timer_at().await.unwrap(), Some(run_at));

    let listed = store.due_module_timers(now_ms(), 8).await.unwrap();
    let claimed = store
        .claim_module_timer(&listed[0], now_ms())
        .await
        .unwrap();
    assert!(!rang(&store.alarms.module_timer).await);
    store.release_module_timer(&claimed.unwrap()).await.unwrap();
    assert!(rang(&store.alarms.module_timer).await);
}

#[tokio::test]
async fn a_scene_that_asks_again_rings_and_so_does_opening_a_board() {
    let space = space().await;
    let store = &space.store;
    let author = store.create_user("ada", "Ada").await.unwrap().id;
    let channel = store.create_channel("talk", "voice").await.unwrap().id;
    let plain = NewMessage {
        channel_id: channel,
        author_id: author,
        id: MessageId::generate(),
        content: "x",
        attachment_ids: &[],
        spoiler_ids: &[],
        reply_to_id: None,
        forward: None,
    };
    let message = store.send_message(plain).await.unwrap().message.id;
    assert_eq!(store.next_scene_refresh_at().await.unwrap(), None);
    store
        .schedule_scene_refresh(message, (5_000, 9_000), true)
        .await
        .unwrap();
    assert!(rang(&store.alarms.redraw).await);
    assert_eq!(store.next_scene_refresh_at().await.unwrap(), Some(5_000));

    let open = ChannelPatch {
        canvas_enabled: Some(true),
        ..ChannelPatch::default()
    };
    store.update_channel_settings(channel, open).await.unwrap();
    assert!(rang(&store.alarms.redraw).await);
}

#[tokio::test]
async fn a_change_of_who_views_a_board_rings_until_it_is_flushed() {
    let viewers = CanvasViewers::default();
    let (user, channel) = (UserId::generate(), ChannelId::generate());
    assert!(!viewers.has_changes());
    viewers.replace(user, 1, HashSet::from([channel]), 0);
    assert!(rang(viewers.alarm()).await && viewers.has_changes());
    viewers.flush_at(|_| None, 0);
    assert!(!viewers.has_changes());
    viewers.mark_user_dirty(user, 1);
    assert!(rang(viewers.alarm()).await && viewers.has_changes());
    viewers.flush_at(|_| None, 1);
    viewers.remove_connection(1);
    assert!(rang(viewers.alarm()).await && viewers.has_changes());
}

#[tokio::test]
async fn a_call_rings_the_sweeps_that_watch_it() {
    let voice = VoiceService::new(&Config::default()).unwrap();
    let (user, channel) = (UserId::generate(), ChannelId::generate());
    let rings = voice.rings();
    assert!(!voice.has_call_work() && voice.afk().is_empty() && rings.is_empty());

    voice.record_heartbeat_reporting_new(user, channel);
    assert!(rang(voice.call_work()).await && voice.has_call_work());
    voice.forget_heartbeat_reporting_removed(user, channel);
    assert!(!voice.has_call_work());

    voice.live_state().defer_session_reopen(channel);
    assert!(rang(voice.call_work()).await && voice.has_call_work());

    voice
        .afk()
        .report_at(user, channel, false, std::time::Instant::now());
    assert!(rang(voice.afk().alarm()).await && !voice.afk().is_empty());

    rings.start(channel, user, &[UserId::generate()]);
    assert!(rang(rings.alarm()).await && !rings.is_empty());
    rings.sweep_stale_at(std::time::Instant::now() + Duration::from_secs(3600));
    assert!(rings.is_empty());
}

#[tokio::test]
async fn sealing_that_is_off_is_decided_once() {
    let space = space().await;
    let keys = BlobKeys::derive(&DataKey::from_bytes([7u8; 32]));
    let gate = crate::blob_sealing::spawn_blob_sealing_gate(
        space.store.clone(),
        Sealing::with_keys(keys),
        false,
    );
    tokio::time::timeout(Duration::from_secs(20), gate)
        .await
        .expect("it goes on looking")
        .unwrap();
}

#[tokio::test]
async fn copied_messages_ring_the_poll_ends() {
    let space = space().await;
    let store = &space.store;
    sqlx::query(
        "INSERT INTO discord_channels (snowflake, guild_id, kind, name, raw) \
         VALUES (1, 1, 0, 'general', '{}')",
    )
    .execute(&space.pool)
    .await
    .unwrap();
    let channel = (Snowflake(1), ChannelId::generate());
    let page = Page {
        import: Uuid::now_v7(),
        key: &[0; 32],
        guild: Snowflake(1),
        channel: channel.0,
        channel_id: channel.1,
        messages: &[],
        people: &[],
        before: None,
        notes: &[],
        is_last: true,
        uneven: &[],
    };
    store
        .write_discord_page(&page, &Default::default())
        .await
        .unwrap();
    assert!(rang(&store.alarms.poll_end).await);

    let author = store.create_user("ada", "Ada").await.unwrap().id;
    let target = store.create_channel("votes", "text").await.unwrap().id;
    let id = MessageId::generate();
    let plain = NewMessage {
        channel_id: target,
        author_id: author,
        id,
        content: "x",
        attachment_ids: &[],
        spoiler_ids: &[],
        reply_to_id: None,
        forward: None,
    };
    store.send_message(plain).await.unwrap();
    sqlx::query("UPDATE messages SET deleted_at = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    let gone = PlacedMessage {
        id: id.0,
        snowflake: Snowflake(2),
        author: None,
        shown_as: None,
        shown_with: None,
        content: String::new(),
        created_at: 0,
        edited_at: None,
        reply_to: None,
        thread: None,
        files: Vec::new(),
        cards: Vec::new(),
        components: None,
        reactions: Vec::new(),
        nameless: Vec::new(),
        poll: Some(Poll {
            question: "When".into(),
            options: vec![("now".into(), 0), ("later".into(), 0)],
            multiple: false,
            closes_ms: Some(now_ms() + 3_600_000),
        }),
        forward: None,
        without_previews: false,
        extras: None,
    };
    let restored = store
        .restore_discord_messages(&[0; 32], (channel.0, target), &[(gone, None)])
        .await
        .unwrap();
    assert_eq!(restored, 1);
    assert!(rang(&store.alarms.poll_end).await);
}

#[tokio::test]
async fn somebody_who_has_to_wait_rings_for_a_notice() {
    let space = space().await;
    let store = &space.store;
    let owner = store.create_user("root", "Root").await.unwrap().id;
    store.bootstrap_deployment(owner).await.unwrap();
    sqlx::query("UPDATE space_settings SET join_policy = 'open'")
        .execute(&space.pool)
        .await
        .unwrap();
    let new = |name| store.register_account(name, name, "hash", None, true);
    new("in").await.unwrap();
    assert!(!rang(&store.alarms.join_notice).await);
    sqlx::query("UPDATE space_settings SET join_approval = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    let waits = new("waits").await.unwrap();
    assert!(rang(&store.alarms.join_notice).await);
    let now = now_ms();
    assert!(store.next_join_notice_at(now).await.unwrap().is_some());

    // Their time starts again when a ban is lifted.
    let ban = Removal {
        by: owner,
        reason: None,
        may_return: false,
    };
    store.apply_removal(waits.id, ban).await.unwrap();
    assert!(!rang(&store.alarms.join_notice).await);
    store.lift_removal(waits.id, owner).await.unwrap();
    assert!(rang(&store.alarms.join_notice).await);
}
