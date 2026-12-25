// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A read marker stays between the end of what was copied in and the newest message, whoever
//! moves it and whatever they ask for.

use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{NewMessage, SendRules, Store};
use sqlx::SqlitePool;

use crate::support;
use support::app::register_id as register;

struct Room {
    store: Store,
    pool: SqlitePool,
    channel: ChannelId,
    author: UserId,
    _db: support::TestDbGuard,
}

impl Room {
    /// Three messages, of which the first two were copied in.
    async fn new(prefix: &str) -> Self {
        let (store, pool, db) = support::new_store_with_pool(prefix).await;
        let author = register(&store, "author").await;
        let channel = store.create_channel("room", "text").await.unwrap().id;
        let room = Self {
            store,
            pool,
            channel,
            author,
            _db: db,
        };
        for _ in 0..3 {
            room.say(room.author, None.into()).await;
        }
        sqlx::query("INSERT INTO copied_history (channel_id, read_to) VALUES (?, 2)")
            .bind(channel)
            .execute(&room.pool)
            .await
            .unwrap();
        room
    }

    async fn say(&self, by: UserId, rules: SendRules) -> Option<i64> {
        let words = NewMessage::plain(self.channel, by, MessageId::generate(), "m");
        let sent = self.store.send_message_with(words, rules).await.unwrap();
        sent.author_read
    }

    async fn mark(&self, who: UserId, seq: i64) -> Option<i64> {
        let marked = self.store.mark_read(who, self.channel, seq).await;
        marked.unwrap()
    }
}

#[tokio::test]
async fn a_mark_is_kept_between_the_copied_history_and_the_newest_message() {
    let room = Room::new("slimm-marks-bounds").await;
    for (name, asked, stored) in [
        ("below", 0, 2),
        ("least", i64::MIN, 2),
        ("newest", 3, 3),
        ("beyond", i64::MAX, 3),
    ] {
        let who = register(&room.store, name).await;
        assert_eq!(room.mark(who, asked).await, Some(stored), "{name}");
        assert_eq!(room.mark(who, asked).await, None, "{name} again");
        assert_eq!(room.mark(who, 1).await, None, "{name} never goes back");
    }
    let who = register(&room.store, "later").await;
    assert_eq!(room.mark(who, 0).await, Some(2));
    assert_eq!(room.mark(who, 3).await, Some(3));
}

/// A copy can come to a channel somebody has a marker in already. Any mark lifts it to the end of
/// that copy, also one that asks for less than the marker has.
#[tokio::test]
async fn a_marker_from_before_the_copy_rises_to_its_end() {
    let room = Room::new("slimm-marks-before").await;
    let who = register(&room.store, "early").await;
    sqlx::query("DELETE FROM read_states WHERE user_id = ?")
        .bind(who)
        .execute(&room.pool)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO read_states (user_id, channel_id, last_read_seq, updated_at) VALUES (?, ?, 1, 0)",
    )
    .bind(who)
    .bind(room.channel)
    .execute(&room.pool)
    .await
    .unwrap();
    assert_eq!(room.mark(who, 1).await, Some(2));
    assert_eq!(room.mark(who, 1).await, None);
    let left = room.store.unread_count(who, room.channel).await;
    assert_eq!(left.unwrap(), 1);
}

#[tokio::test]
async fn a_mark_takes_the_wish_for_unread_back_without_moving() {
    let room = Room::new("slimm-marks-unread").await;
    let who = register(&room.store, "reader").await;
    assert_eq!(room.mark(who, 3).await, Some(3));
    room.store.mark_unread(who, room.channel).await.unwrap();
    assert_eq!(room.mark(who, 1).await, Some(3));
    let is_unread = room.store.manually_unread(who, room.channel).await;
    assert!(!is_unread.unwrap());
}

#[tokio::test]
async fn a_channel_without_a_count_or_a_copy_is_read_to_its_start() {
    let room = Room::new("slimm-marks-empty").await;
    let empty = room.store.create_channel("empty", "text").await.unwrap();
    for who in ["one", "two"] {
        let who = register(&room.store, who).await;
        let marked = room.store.mark_read(who, empty.id, 9).await;
        assert_eq!(marked.unwrap(), Some(0));
        sqlx::query("DELETE FROM channel_seq_counters WHERE channel_id = ?")
            .bind(empty.id)
            .execute(&room.pool)
            .await
            .unwrap();
    }
}

#[tokio::test]
async fn an_author_has_read_what_they_wrote_and_the_copy_before_it() {
    let room = Room::new("slimm-marks-author").await;
    let who = register(&room.store, "writer").await;
    let rules = || SendRules {
        read_by_author: true,
        ..SendRules::from(None)
    };
    assert_eq!(room.say(who, rules()).await, Some(4));
    assert_eq!(room.say(who, rules()).await, Some(5));
    assert_eq!(room.mark(who, 4).await, None);
}
