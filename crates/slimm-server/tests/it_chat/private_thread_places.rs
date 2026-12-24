// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A private thread goes where its channel goes, and forgets what that forgets.

use serde_json::{Value, json};
use slimm_server::ids::MessageId;
use slimm_server::permissions::Permissions;
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::private_threads::{Desk, id};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;

impl Desk {
    async fn category(&self, name: &str, parent: Option<&str>) -> String {
        let id = Uuid::now_v7().to_string();
        let body = json!({"id": id, "name": name, "parent_id": parent});
        let admin = &self.app.admin.token;
        let (status, said) = self.ask(admin, "POST", "/categories", Some(body)).await;
        assert_eq!(status, 200, "{said}");
        id
    }

    async fn order(&self, body: Value) -> (u16, Value) {
        let admin = &self.app.admin.token;
        self.ask(admin, "PUT", "/channels/order", Some(body)).await
    }

    /// The category and position of the channel and of its thread.
    async fn places(&self) -> [(Value, Value); 2] {
        let admin = &self.app.admin.token;
        let (_, all) = self.ask(admin, "GET", "/channels", None).await;
        let all = all.as_array().unwrap();
        [&self.under, &self.thread].map(|id| {
            let one = all.iter().find(|one| one["id"] == **id).unwrap();
            (one["category_id"].clone(), one["position"].clone())
        })
    }

    async fn rows_of_the_thread(&self) -> i64 {
        let count = "SELECT COUNT(*) FROM channel_overwrites WHERE channel_id = ?";
        let count = sqlx::query_scalar(count).bind(id(&self.thread));
        count.fetch_one(&self.app.pool).await.unwrap()
    }
}

#[tokio::test]
async fn channels_are_ordered_with_a_private_thread_named_or_not() {
    let desk = Desk::open("private-order").await;
    let general = desk.app.general_channel().await.to_string();
    let [above, thread] = desk.places().await;
    assert_eq!(above, thread, "it starts beside its channel");
    for list in [
        vec![&desk.under, &general],
        vec![&general, &desk.thread, &desk.under],
        vec![&desk.thread, &desk.under, &general],
    ] {
        let (status, said) = desk.order(json!({"channel_ids": list})).await;
        assert_eq!(status, 200, "{said}");
        let [above, thread] = desk.places().await;
        assert_eq!(above, thread);
        let at = list.iter().filter(|one| ***one != desk.thread);
        let at = at.clone().position(|one| **one == desk.under);
        assert_eq!(above.1, json!(at));
    }
    let list = [&general, &desk.under].map(|one| id(one));
    let done = desk.app.store.reorder_channels_flat(&list).await.unwrap();
    assert!(done.moved.contains(&id(&desk.thread)), "nobody is told");
}

#[tokio::test]
async fn it_moves_from_category_to_category_with_its_channel() {
    let desk = Desk::open("private-category").await;
    let general = desk.app.general_channel().await.to_string();
    let upper = desk.category("upper", None).await;
    let lower = desk.category("lower", Some(&upper)).await;
    let into = |category: &str, more: &[&String]| {
        json!({"categories": [{"category_id": null, "channel_ids": [&general]},
            {"category_id": lower, "channel_ids": more},
            {"category_id": category, "channel_ids": [&desk.under]}]})
    };
    let filed = into(&upper, &[&desk.thread]);
    assert_eq!(desk.order(filed).await.0, 200);
    assert_eq!(
        desk.places().await.map(|one| one.0),
        [json!(upper), json!(upper)]
    );
    let into = json!({"categories": [{"category_id": null, "channel_ids": [&general]},
        {"category_id": lower, "channel_ids": [&desk.under]}]});
    assert_eq!(desk.order(into).await.0, 200);
    // What a category says of its channels is said to the channel only.
    let sync = format!("/channels/{}/overwrites/sync", desk.under);
    let admin = &desk.app.admin.token;
    let (status, said) = desk.ask(admin, "POST", &sync, None).await;
    assert!(status < 300, "{said}");
    sqlx::query("UPDATE channels SET permissions_synced = 1 WHERE id = ?")
        .bind(id(&desk.thread))
        .execute(&desk.app.pool)
        .await
        .unwrap();
    let row = format!("/categories/{lower}/overwrites");
    let shut = json!({"kind": "member", "id": desk.app.member.id.to_string(),
        "allow": 0, "deny": Permissions::SEND_MESSAGES.bits()});
    let shut = json!({"overwrites": [shut]});
    let (status, said) = desk.ask(admin, "PUT", &row, Some(shut)).await;
    assert!(status < 300, "{said}");
    assert_eq!(desk.rows_of_the_thread().await, 0);

    let gone = format!("/categories/{lower}");
    assert!(desk.ask(admin, "DELETE", &gone, None).await.0 < 300);
    let [above, thread] = desk.places().await;
    assert_eq!(above.0, json!(upper));
    assert_eq!(above, thread);
}

impl Desk {
    /// Writes a message of ten days ago in the thread, and sweeps.
    async fn keeps_an_old_message(&self) -> bool {
        let (store, by) = (&self.app.store, self.app.admin.id);
        let old = MessageId::generate();
        let message = NewMessage::plain(id(&self.thread), by, old, "old");
        store.send_message(message).await.unwrap();
        sqlx::query("UPDATE messages SET created_at = created_at - ? WHERE id = ?")
            .bind(10 * DAY_MS)
            .bind(old)
            .execute(&self.app.pool)
            .await
            .unwrap();
        store.sweep_message_retention().await.unwrap();
        store.message(old).await.unwrap().is_some()
    }
}

#[tokio::test]
async fn its_messages_are_kept_as_long_as_those_of_its_channel() {
    let desk = Desk::open("private-retention").await;
    let (store, under) = (&desk.app.store, id(&desk.under));
    assert!(desk.keeps_an_old_message().await);
    let count = store.count_messages_past_channel_retention(under, 7);
    assert_eq!(count.await.unwrap(), 1);
    assert_eq!(store.count_messages_past_retention(7).await.unwrap(), 1);
    // Longer than the server's, and for ever.
    store.set_message_retention_days(7).await.unwrap();
    for days in [30, 0] {
        store
            .set_channel_retention_days(under, Some(days))
            .await
            .unwrap();
        assert!(desk.keeps_an_old_message().await, "{days}");
    }
    assert_eq!(store.count_messages_past_retention(7).await.unwrap(), 0);
    store
        .set_channel_retention_days(under, Some(7))
        .await
        .unwrap();
    store.set_message_retention_days(0).await.unwrap();
    assert!(!desk.keeps_an_old_message().await);
    // The log of what was deleted goes with the same window.
    sqlx::query("UPDATE message_ops SET created_at = created_at - ? WHERE channel_id = ?")
        .bind(10 * DAY_MS)
        .bind(id(&desk.thread))
        .execute(&desk.app.pool)
        .await
        .unwrap();
    let swept = store.sweep_message_retention().await.unwrap();
    assert!(swept.ops_reclaimed > 0);
}

#[tokio::test]
async fn it_takes_no_window_of_its_own_and_is_no_channel_in_any_count() {
    let desk = Desk::open("private-own-window").await;
    let admin = &desk.app.admin.token;
    let path = format!("/channels/{}/retention", desk.thread);
    let body = Some(json!({"retention_days": 1}));
    assert_eq!(desk.ask(admin, "PUT", &path, body).await.0, 400);
    assert_eq!(desk.ask(admin, "GET", &path, None).await.0, 400);
    let stats = desk.app.store.analytics_stats().await.unwrap();
    assert_eq!(stats.channel_count, 2);
    // Making a channel again under the id of a thread names no thread.
    let body = Some(json!({"id": desk.thread, "name": "x"}));
    let (status, said) = desk.ask(admin, "POST", "/channels", body).await;
    assert_eq!(status, 409, "{said}");
    assert!(!said.to_string().contains("ticket"));
}
