// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot at the bound of its open private threads.

use serde_json::{Value, json};
use uuid::Uuid;

use super::channel_edit::{KEEPER, at};
use super::world::World;

impl World {
    /// Private threads of the bot's, as if started long ago.
    async fn add_private_threads(&self, count: usize) {
        let mut tx = self.app.pool.begin().await.unwrap();
        for _ in 0..count {
            let thread = Uuid::now_v7();
            let row = "INSERT INTO channels (id, name, kind, position, created_at, private_under)
                       VALUES (?, 'old', 'text', 1, 1, ?)";
            let row = sqlx::query(row).bind(thread);
            let under = Uuid::parse_str(&self.general_uuid).unwrap();
            row.bind(under).execute(&mut *tx).await.unwrap();
            let row = "INSERT INTO private_threads (channel_id, made_by) VALUES (?, ?)";
            let row = sqlx::query(row).bind(thread);
            let bot = Uuid::parse_str(&self.bot_uuid).unwrap();
            row.bind(bot).execute(&mut *tx).await.unwrap();
        }
        tx.commit().await.unwrap();
    }

    async fn no_place(&self, method: &str, path: &str, body: Value) -> String {
        let said = self.refused((method, path), body, 400, 160_006).await;
        said["message"].as_str().unwrap().to_owned()
    }
}

#[tokio::test]
async fn closed_threads_give_their_place_back_and_need_one_again() {
    let world = World::with("private-room", KEEPER).await;
    let first = world.private_thread("one").await;
    world.add_private_threads(249).await;
    let start = format!("/channels/{}/threads", world.general);
    let another = json!({"name": "more", "type": 12});
    world.no_place("POST", &start, another.clone()).await;

    for (close, open) in [
        (json!({"locked": true}), json!({"locked": false})),
        (json!({"archived": true}), json!({"archived": false})),
        (
            json!({"archived": true, "locked": true}),
            json!({"archived": false, "locked": false}),
        ),
    ] {
        world.ok("PATCH", &at(&first), close).await;
        let second = world.private_thread("two").await;
        world.no_place("PATCH", &at(&first), open.clone()).await;
        // Closing one needs no place, whatever else is said with it.
        let away = json!({"archived": true, "locked": false});
        world.ok("PATCH", &at(&second), away).await;
        world.ok("PATCH", &at(&first), open).await;
        world.ok("DELETE", &at(&second), Value::Null).await;
    }

    // A message would open it again.
    world
        .ok("PATCH", &at(&first), json!({"archived": true}))
        .await;
    world.private_thread("three").await;
    let path = format!("{}/messages", at(&first));
    world
        .no_place("POST", &path, json!({"content": "hi"}))
        .await;
    let poll = json!({"question": {"text": "?"}, "duration": 1,
        "answers": [{"poll_media": {"text": "a"}}, {"poll_media": {"text": "b"}}]});
    world.no_place("POST", &path, json!({"poll": poll})).await;
    let shown = world.get(&at(&first)).await;
    assert_eq!(shown["thread_metadata"]["archived"], true);
}

#[tokio::test]
async fn too_many_closed_ones_are_said_to_be_the_reason() {
    let world = World::with("private-room-all", KEEPER).await;
    world.add_private_threads(5000).await;
    let shut = "INSERT INTO thread_locks (channel_id) SELECT channel_id FROM private_threads";
    sqlx::query(shut).execute(&world.app.pool).await.unwrap();
    let start = format!("/channels/{}/threads", world.general);
    let another = json!({"name": "more", "type": 12});
    let said = world.no_place("POST", &start, another).await;
    assert!(said.contains("Delete some"), "{said}");
}
