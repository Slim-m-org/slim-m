// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A relay that takes the connection and then says nothing.

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicI64, AtomicU32, AtomicU64};

use tokio::net::TcpListener;

use super::*;
use crate::ids::{ChannelId, MessageId, Seq};
use crate::presence::PresenceTracker;
use crate::push::SentMessage;
use crate::push::outbox::Outbox;
use crate::push::relay_key::RelayKey;
use crate::push::resend::{self, Resend};

/// Accepts by its backlog and never answers.
async fn hanging_relay() -> (TcpListener, Enabled) {
    let relay = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let impatient = reqwest::Client::builder().timeout(Duration::from_millis(100));
    let enabled = Enabled {
        http: impatient.build().unwrap(),
        send_url: format!("http://{}/v1/send", relay.local_addr().unwrap()),
        relay_url: String::new(),
        key: RelayKey::given("key"),
        forbidden: AtomicU64::new(0),
        relay_failures: AtomicU32::new(0),
        legacy_kinds_until: AtomicI64::new(0),
        ended_rings: Mutex::new(HashMap::new()),
    };
    (relay, enabled)
}

fn messages(count: usize, send_id: Option<&str>) -> Vec<SealedMessage> {
    let message = |i| SealedMessage {
        user_id: UserId::generate(),
        device_id: DeviceId::generate(),
        platform: "android".to_owned(),
        token: format!("token-{i}"),
        slot: TokenSlot::Push,
        kind: "message",
        payload: String::new(),
        ring_id: None,
        send_id: send_id.map(str::to_owned),
    };
    (0..count).map(message).collect()
}

/// Never opened: only a token reported dead is written down.
fn store() -> Store {
    Store::new(sqlx::SqlitePool::connect_lazy("sqlite:never-opened.db").unwrap())
}

async fn waiting(messages: &[SealedMessage]) -> Vec<DeviceId> {
    let (_relay, enabled) = hanging_relay().await;
    let of = SentMessage {
        channel_id: ChannelId::generate(),
        author_id: UserId::generate(),
        message_id: MessageId::generate(),
        seq: Seq(1),
        content: String::new(),
        presence: PresenceTracker::new(),
        reply_ping: None,
        mass_authority: None,
        mention_only: None,
    };
    let (store, here) = (store(), None);
    let resend = Resend {
        store: &store,
        sent: &of,
        here,
        outbox: &Outbox::default(),
    };
    let sent = resend::send(&enabled, messages.to_vec(), &resend).await;
    assert!(!sent.was_answered);
    assert_eq!(enabled.relay_failures.load(Ordering::Relaxed), 1);
    sent.waiting
}

/// Nothing sends a notice again later, so it gets its other try at once.
#[tokio::test]
async fn a_notice_that_timed_out_gets_one_more_try() {
    let (_relay, enabled) = hanging_relay().await;
    let messages = messages(3, None);
    send_and_prune(&enabled, &store(), &messages, "notice").await;
    assert_eq!(enabled.relay_failures.load(Ordering::Relaxed), 2);
}

/// Without the secret the ids are made with, its row must still outlive the timeout.
#[tokio::test]
async fn a_push_without_an_id_waits_on_after_a_timeout() {
    let messages = messages(3, None);
    let all: Vec<_> = messages.iter().map(|m| m.device_id).collect();
    assert_eq!(waiting(&messages).await, all);
}

#[tokio::test]
async fn who_was_not_asked_yet_comes_first_the_next_time() {
    let messages = messages(relay::MAX_BATCH * 2 + 1, Some("id"));
    let mut next: Vec<_> = messages.iter().map(|m| m.device_id).collect();
    next.rotate_left(relay::MAX_BATCH);
    assert_eq!(waiting(&messages).await, next);
}
