// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the link's triggers cost a Space that has no link, and that they stay quiet there.

use std::time::{Duration, Instant};

use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{NewMessage, Store};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::support::{self, TestDbGuard};

struct Space {
    store: Store,
    pool: SqlitePool,
    channel: ChannelId,
    author: UserId,
    took: Vec<Duration>,
    _db: TestDbGuard,
}

async fn space(prefix: &str) -> Space {
    let (store, pool, db) = support::new_store_with_pool(prefix).await;
    let author = store.create_user("ann", "Ann").await.unwrap().id;
    let channel = store.create_channel("general", "text").await.unwrap().id;
    Space {
        channel,
        store,
        pool,
        author,
        took: Vec::new(),
        _db: db,
    }
}

impl Space {
    async fn send(&mut self, count: usize) {
        for n in 0..count {
            let id = MessageId(Uuid::now_v7());
            let text = format!("message {n} with a few words in it");
            let message = NewMessage::plain(self.channel, self.author, id, &text);
            let at = Instant::now();
            self.store.send_message(message).await.unwrap();
            self.took.push(at.elapsed());
        }
    }

    /// Microseconds at the middle and near the end.
    fn times(&mut self) -> (u128, u128) {
        self.took.sort_unstable();
        let at = |part: usize| self.took[self.took.len() * part / 100].as_micros();
        (at(50), at(95))
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn without_a_link_nothing_is_written_down() {
    let mut space = space("link-off").await;
    space.send(3).await;
    for table in [
        "discord_link_outbox",
        "discord_link_messages",
        "discord_link_notes",
    ] {
        let sql = format!("SELECT COUNT(*) FROM {table}");
        let count: i64 = sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
            .fetch_one(&space.pool)
            .await
            .unwrap();
        assert_eq!(count, 0, "{table}");
    }
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement"]
async fn link_cost_of_sending() {
    let mut with = space("link-cost-with").await;
    let mut without = space("link-cost-without").await;
    let triggers: Vec<String> = sqlx::query_scalar(
        "SELECT name FROM sqlite_schema WHERE type = 'trigger' AND name LIKE 'discord_link%'",
    )
    .fetch_all(&without.pool)
    .await
    .unwrap();
    assert!(triggers.len() > 5);
    for name in &triggers {
        let sql = format!("DROP TRIGGER {name}");
        sqlx::query(sqlx::AssertSqlSafe(sql))
            .execute(&without.pool)
            .await
            .unwrap();
    }
    with.send(500).await;
    without.send(500).await;
    (with.took, without.took) = (Vec::new(), Vec::new());
    // In turns, so that both see the same machine.
    for round in 0..100 {
        if round % 2 == 0 {
            with.send(100).await;
            without.send(100).await;
        } else {
            without.send(100).await;
            with.send(100).await;
        }
    }
    let count = with.took.len();
    println!("{count} messages each, microseconds at (p50, p95):");
    println!(
        "  with the triggers {:?}, without {:?}",
        with.times(),
        without.times()
    );
}
