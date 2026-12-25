// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot at the bound of its open private threads.

use futures_util::future::join_all;
use serde_json::{Value, json};
use uuid::Uuid;

use super::channel_edit::{KEEPER, at};
use super::world::{PLAIN, World, make_bot};

impl World {
    /// Private threads as if started long ago.
    async fn add_private_threads(&self, count: usize, by: &str) {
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
            let by = Uuid::parse_str(by).unwrap();
            row.bind(by).execute(&mut *tx).await.unwrap();
        }
        tx.commit().await.unwrap();
    }

    async fn shut_all(&self) {
        let shut = "INSERT INTO thread_locks (channel_id) SELECT channel_id FROM private_threads
                    WHERE true ON CONFLICT DO NOTHING";
        sqlx::query(shut).execute(&self.app.pool).await.unwrap();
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
    world.add_private_threads(249, &world.bot_uuid).await;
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
        // And then nothing of the change is stored.
        let before = world.get(&at(&first)).await;
        let mut refused = open.clone();
        refused["name"] = json!("another");
        refused["rate_limit_per_user"] = json!(5);
        world.no_place("PATCH", &at(&first), refused).await;
        assert_eq!(world.get(&at(&first)).await, before);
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
    let (admin, member) = (world.app.admin.id, world.app.member.id);
    world.add_private_threads(2500, &admin.to_string()).await;
    world.add_private_threads(2500, &member.to_string()).await;
    world.shut_all().await;
    let start = format!("/channels/{}/threads", world.general);
    let another = json!({"name": "more", "type": 12});
    let said = world.no_place("POST", &start, another).await;
    assert!(said.contains("Delete some"), "{said}");
}

/// A ticket bot without any large right, whose tickets fill up what it may have.
#[tokio::test]
async fn one_maker_leaves_places_for_others_and_deletes_its_own() {
    let world = World::start("private-room-own").await;
    let own = world.private_thread("one").await;
    world.add_private_threads(2499, &world.bot_uuid).await;
    let shut = "INSERT INTO thread_locks (channel_id) SELECT id FROM channels WHERE name = 'old'";
    sqlx::query(shut).execute(&world.app.pool).await.unwrap();
    let start = format!("/channels/{}/threads", world.general);
    let another = json!({"name": "more", "type": 12});
    let said = world.no_place("POST", &start, another).await;
    assert!(said.contains("Delete some"), "{said}");
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let another = json!({"name": "more", "type": 12});
    let theirs = world.call_as(&other, "POST", &start, another).await;
    assert_eq!(theirs.status, 201, "{}", theirs.body);
    let theirs = at(&theirs.body);
    let not_seen = world.call("DELETE", &theirs, Value::Null).await;
    assert!(not_seen.status.is_client_error(), "{}", not_seen.body);

    world.ok("DELETE", &at(&own), Value::Null).await;
    let third = world.private_thread("three").await;
    // One that somebody locked is for those who manage it, also as evidence.
    world.shut_all().await;
    world
        .refused(("DELETE", &at(&third)), Value::Null, 403, 50013)
        .await;
}

#[tokio::test]
async fn messages_sent_at_once_open_no_more_than_there_are_places() {
    let world = World::with("private-room-burst", KEEPER).await;
    let mut paths = Vec::new();
    for n in 0..8 {
        let thread = world.private_thread(&format!("t{n}")).await;
        world
            .ok("PATCH", &at(&thread), json!({"archived": true}))
            .await;
        paths.push(format!("{}/messages", at(&thread)));
    }
    world.add_private_threads(247, &world.bot_uuid).await;
    let hello = json!({"content": "hello"});
    let sent = paths
        .iter()
        .map(|path| world.call("POST", path, hello.clone()));
    let sent = join_all(sent).await;
    let stored = sent.iter().filter(|reply| reply.status.is_success());
    assert_eq!(stored.count(), 3);
    // A refused message counts nothing up: every thread that holds none is still at its start.
    let gaps = "SELECT COUNT(*) FROM channel_seq_counters c WHERE stream = 'message'
        AND next_seq != 1 + (SELECT COUNT(*) FROM messages m WHERE m.channel_id = c.channel_id)";
    let gaps: i64 = sqlx::query_scalar(gaps)
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(gaps, 0);
}
