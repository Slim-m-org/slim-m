// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sender's read marker is stored in the commit that stores the message, so a send costs one
//! commit and a crash can never come between the two.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::json;
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::http;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{AppLaunch, NewMessage, NewPoll, SendRules, Store};
use sqlx::sqlite::{SqliteConnectOptions, SqliteConnection};
use sqlx::{ConnectOptions, Connection, Row};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;

const LOG_HEAD: usize = 32;
const FRAME_HEAD: usize = 24;

struct Lab {
    store: Store,
    path: String,
    channel: ChannelId,
    user: UserId,
    _guard: support::TestDbGuard,
}

impl Lab {
    /// A Space whose log is empty, so that everything in it comes from the test.
    async fn new() -> Self {
        let (path, guard) = support::TestDbGuard::new("slimm-marker-with-message");
        let config = Config {
            port: 0,
            database_path: path.clone(),
            hash_concurrency: 2,
            ..Config::default()
        };
        let store = Store::new(db::connect(&config).await.expect("connect + migrate"));
        let everyone = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        store.create_role("everyone", everyone, true).await.unwrap();
        let channel = store.create_channel("general", "text").await.unwrap().id;
        let user = store.create_user("alice", "Alice").await.unwrap().id;
        Self {
            store,
            path,
            channel,
            user,
            _guard: guard,
        }
    }

    async fn empty_the_log(&self) {
        let mut db = open(&self.path).await;
        let row = sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
            .fetch_one(&mut db)
            .await
            .unwrap();
        assert_eq!(row.get::<i64, _>(0), 0, "somebody held the log");
        db.close().await.unwrap();
    }

    fn log(&self) -> Vec<u8> {
        std::fs::read(format!("{}-wal", self.path)).unwrap()
    }

    fn commits(&self) -> usize {
        frames(&self.log()).iter().filter(|it| it.commit).count()
    }

    async fn marker(&self) -> i64 {
        let read = self.store.last_read_seq(self.user, self.channel).await;
        read.unwrap()
    }
}

async fn open(path: &str) -> SqliteConnection {
    let options = SqliteConnectOptions::new().filename(path);
    options.connect().await.unwrap()
}

struct Frame {
    end: usize,
    commit: bool,
}

/// The frames of the log's present round, as SQLite's file format lays them out.
fn frames(log: &[u8]) -> Vec<Frame> {
    if log.len() < LOG_HEAD {
        return Vec::new();
    }
    let page = u32::from_be_bytes(log[8..12].try_into().unwrap()) as usize;
    let salts = &log[16..24];
    log[LOG_HEAD..]
        .chunks_exact(FRAME_HEAD + page)
        .take_while(|frame| &frame[8..16] == salts)
        .enumerate()
        .map(|(n, frame)| Frame {
            end: LOG_HEAD + (n + 1) * (FRAME_HEAD + page),
            commit: frame[4..8] != [0; 4],
        })
        .collect()
}

#[tokio::test]
async fn a_send_over_http_is_one_commit() {
    let lab = Lab::new().await;
    let tokens = lab.store.open_session(lab.user, "device").await.unwrap();
    let router = http::router(support::app::state(lab.store.clone()));
    let send = || async {
        let body = json!({ "id": Uuid::now_v7().to_string(), "content": "hi" });
        let request = Request::builder()
            .method("POST")
            .uri(format!("/channels/{}/messages", lab.channel))
            .header("authorization", format!("Bearer {}", tokens.access_token))
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        let response = router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
    };
    // The first request also notes when the session was last used.
    send().await;
    lab.empty_the_log().await;
    for n in 1..=3 {
        send().await;
        assert_eq!(lab.commits(), n, "commits after {n} sends");
        assert_eq!(lab.marker().await, n as i64 + 1);
    }
}

fn by_hand() -> SendRules {
    SendRules {
        slow_mode_window_ms: None,
        read_by_author: true,
        hides_previews: false,
        to_discord: None,
        wake: None,
    }
}

#[tokio::test]
async fn polls_apps_and_calls_store_the_marker_with_their_message() {
    let lab = Lab::new().await;
    let (store, channel, user) = (&lab.store, lab.channel, lab.user);
    lab.empty_the_log().await;

    let options = ["yes".to_owned(), "no".to_owned()];
    let poll = NewPoll {
        question: "lunch?",
        options: &options,
        close_at: None,
        ranked: false,
        multiple: false,
        reply_to_id: None,
    };
    let sent = store
        .send_poll_message(channel, user, MessageId::generate(), "", poll, by_hand())
        .await
        .unwrap();
    assert_eq!((sent.author_read, lab.commits()), (Some(1), 1));

    let launch = AppLaunch {
        module_id: "chess",
        command: "play",
    };
    let sent = store
        .send_app_message(channel, user, MessageId::generate(), "", launch, by_hand())
        .await
        .unwrap();
    assert_eq!((sent.author_read, lab.commits()), (Some(2), 2));

    let (sent, _) = store
        .record_call(channel, user, "timed_out", None, None)
        .await
        .unwrap();
    assert_eq!((sent.author_read, lab.commits()), (Some(3), 3));
    assert_eq!(lab.marker().await, 3);
}

/// A webhook posts as the member who made it, who has not read anything by that.
#[tokio::test]
async fn a_send_nobody_made_by_hand_leaves_the_marker() {
    let lab = Lab::new().await;
    let message = NewMessage::plain(lab.channel, lab.user, MessageId::generate(), "deployed");
    let sent = lab.store.send_message_with_slow_mode(message, None).await;
    assert_eq!(sent.unwrap().author_read, None);
    assert_eq!(lab.marker().await, 0);
}

/// Cuts the log after every frame, as a crash or a power cut does.
#[tokio::test]
async fn a_crash_at_any_point_never_parts_the_marker_from_its_message() {
    const SENDS: usize = 4;
    let lab = Lab::new().await;
    lab.empty_the_log().await;
    let before = std::fs::read(&lab.path).unwrap();
    for _ in 0..SENDS {
        let message = NewMessage::plain(lab.channel, lab.user, MessageId::generate(), "hi");
        lab.store
            .send_message_with(message, by_hand())
            .await
            .unwrap();
    }
    let log = lab.log();

    let mut seen = Vec::new();
    for cut in std::iter::once(LOG_HEAD).chain(frames(&log).iter().map(|it| it.end)) {
        let (path, _guard) = support::TestDbGuard::new("slimm-marker-after-crash");
        std::fs::write(&path, &before).unwrap();
        std::fs::write(format!("{path}-wal"), &log[..cut]).unwrap();
        let mut db = open(&path).await;
        let row = sqlx::query(
            "SELECT (SELECT COUNT(*) FROM messages), \
                    (SELECT COALESCE(MAX(last_read_seq), 0) FROM read_states)",
        )
        .fetch_one(&mut db)
        .await
        .unwrap();
        let (messages, marker) = (row.get::<i64, _>(0), row.get::<i64, _>(1));
        assert_eq!(messages, marker, "log cut at byte {cut}");
        seen.push(messages);
        db.close().await.unwrap();
    }
    seen.dedup();
    let all: Vec<i64> = (0..=SENDS as i64).collect();
    assert_eq!(seen, all, "every send was cut before and after its commit");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn sends_at_the_same_time_never_move_the_marker_back() {
    const SENDS: i64 = 40;
    let lab = Lab::new().await;
    let mut sends = tokio::task::JoinSet::new();
    for _ in 0..SENDS {
        let (store, channel, user) = (lab.store.clone(), lab.channel, lab.user);
        sends.spawn(async move {
            let message = NewMessage::plain(channel, user, MessageId::generate(), "hi");
            let sent = store.send_message_with(message, by_hand()).await.unwrap();
            let now = store.last_read_seq(user, channel).await.unwrap();
            (sent.message.seq.0, sent.author_read, now)
        });
    }
    while let Some(sent) = sends.join_next().await {
        let (seq, moved, now) = sent.unwrap();
        assert_eq!(moved, Some(seq), "each one moves it to itself");
        assert!(now >= seq, "read as {now} after {seq} was stored");
    }
    assert_eq!(lab.marker().await, SENDS);
    // A mark that comes late, for an earlier message, changes nothing.
    let late = lab.store.mark_read(lab.user, lab.channel, 1).await.unwrap();
    assert_eq!((late, lab.marker().await), (None, SENDS));
}
