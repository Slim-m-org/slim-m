// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many private threads there may be, and which of them count.

use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::ThreadPatch;
use uuid::Uuid;

use super::private_threads::{Desk, id};
use crate::support::app::{Account, register_account};

const STARTS: i64 = Permissions::MANAGE_CHANNELS.bits() | Permissions::MANAGE_ROLES.bits();
const WRITES: i64 = Permissions::VIEW_CHANNEL.bits() | Permissions::SEND_MESSAGES.bits();

impl Desk {
    /// Threads as they are after a while, without asking for each.
    async fn add_threads(&self, count: usize, under: &str, by: UserId) {
        let mut tx = self.app.pool.begin().await.unwrap();
        for n in 0..count {
            let thread = Uuid::now_v7();
            let row = "INSERT INTO channels (id, name, kind, position, created_at, private_under)
                       VALUES (?, ?, 'text', 1, 1, ?)";
            let row = sqlx::query(row).bind(thread).bind(format!("t{n}"));
            row.bind(id(under)).execute(&mut *tx).await.unwrap();
            let row = "INSERT INTO private_threads (channel_id, made_by) VALUES (?, ?)";
            let row = sqlx::query(row).bind(thread).bind(by);
            row.execute(&mut *tx).await.unwrap();
        }
        tx.commit().await.unwrap();
    }

    /// The code of the refusal, and its sentence.
    async fn refused(&self, who: &Account) -> (Value, String) {
        let (status, said) = self.start(&who.token, Uuid::now_v7()).await;
        assert_eq!(status, 409, "{said}");
        let sentence = said["error"].as_str().unwrap().to_owned();
        (said["code"].clone(), sentence)
    }

    async fn lock(&self, thread: &Value, locked: bool) -> (u16, Value) {
        let path = format!("/channels/{}/thread-lock", thread["id"].as_str().unwrap());
        let body = Some(json!({"locked": locked}));
        self.ask(&self.app.admin.token, "PUT", &path, body).await
    }

    async fn write(&self, token: &str, thread: &Value) -> u16 {
        let path = format!("/channels/{}/messages", thread["id"].as_str().unwrap());
        let body = json!({"id": Uuid::now_v7(), "content": "hello"});
        self.ask(token, "POST", &path, Some(body)).await.0
    }

    /// As a bot does it over the Discord-compatible API.
    async fn put_away(&self, thread: &Value, at: Option<i64>) -> bool {
        let thread = id(thread["id"].as_str().unwrap());
        let extras = at.map(|at| json!({"thread": {"archived_at": at}}).to_string());
        let store = &self.app.store;
        let patch = ThreadPatch {
            extras: Some((thread, extras.as_deref())),
            ..ThreadPatch::default()
        };
        let turn = store.turn().await.unwrap();
        store
            .edit_thread(turn, thread, patch)
            .await
            .unwrap()
            .is_ok()
    }
}

fn now_ms() -> i64 {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    i64::try_from(now.unwrap().as_millis()).unwrap()
}

const LATER: Option<i64> = Some(i64::MAX);

#[tokio::test]
async fn one_account_has_only_so_many_open_at_once() {
    let desk = Desk::open("private-room-maker").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    desk.above(member.id, STARTS, 0).await;
    let elsewhere = desk.app.create_channel("elsewhere").await;
    desk.add_threads(249, &elsewhere, member.id).await;
    let start = async || desk.start(&member.token, Uuid::now_v7()).await;
    let (status, first) = start().await;
    assert_eq!(status, 200, "{first}");
    let (code, said) = desk.refused(member).await;
    assert_eq!(code, "too_many_open_private_threads");
    assert!(said.contains("whoever started it"), "{said}");
    assert_eq!(desk.start(&admin.token, Uuid::now_v7()).await.0, 200);

    // A lock gives the place back, and opening it takes one again.
    assert_eq!(desk.lock(&first, true).await.0, 204);
    let (status, second) = start().await;
    assert_eq!(status, 200, "{second}");
    let (status, said) = desk.lock(&first, false).await;
    assert_eq!(
        (status, &said["code"]),
        (409, &json!("too_many_open_private_threads"))
    );
    desk.refused(member).await;

    // So does putting one away.
    assert!(desk.put_away(&second, LATER).await);
    assert_eq!(desk.lock(&first, false).await.0, 204);
    assert!(!desk.put_away(&second, None).await);
    // Unlocked while it is put away it stays closed.
    assert_eq!(desk.lock(&second, true).await.0, 204);
    assert_eq!(desk.lock(&second, false).await.0, 204);
    desk.refused(member).await;
    assert_eq!(desk.lock(&first, true).await.0, 204);
    assert!(desk.put_away(&second, None).await);
    desk.refused(member).await;
}

#[tokio::test]
async fn a_message_opens_one_again_and_a_bots_needs_a_place_for_it() {
    let desk = Desk::open("private-room-message").await;
    let (token, bot) = desk.bot(WRITES).await;
    let (_, thread) = desk.start(&token, Uuid::now_v7()).await;
    assert_eq!(desk.write(&token, &thread).await, 200);
    let now = Some(now_ms() + 1);
    assert!(desk.put_away(&thread, now).await);
    let elsewhere = desk.app.create_channel("elsewhere").await;
    desk.add_threads(250, &elsewhere, bot).await;
    assert_eq!(desk.write(&token, &thread).await, 409);
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert_eq!(desk.write(&desk.app.admin.token, &thread).await, 200);
    assert_eq!(desk.write(&token, &thread).await, 200, "it is open now");
}

#[tokio::test]
async fn the_server_and_a_channel_have_only_so_many() {
    let desk = Desk::open("private-room-server").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    desk.add_threads(499, &desk.under, member.id).await;
    let (_, said) = desk.refused(admin).await;
    assert!(said.contains("the channel has"), "{said}");
    let elsewhere = desk.app.create_channel("elsewhere").await;
    desk.add_threads(1500, &elsewhere, member.id).await;
    let own = json!({"id": desk.thread});
    assert_eq!(desk.lock(&own, true).await.0, 204);
    assert_eq!(desk.start(&admin.token, Uuid::now_v7()).await.0, 200);
    let third = desk.app.create_channel("third").await;
    let path = format!("/channels/{third}/private-threads");
    let start = async || {
        let body = json!({"id": Uuid::now_v7(), "name": "ticket"});
        desk.ask(&admin.token, "POST", &path, Some(body)).await
    };
    let (status, said) = start().await;
    assert_eq!(
        (status, &said["code"]),
        (409, &json!("too_many_open_private_threads"))
    );

    // Closed ones leave room, until there are too many of all kinds.
    let shut = "INSERT INTO thread_locks (channel_id) SELECT channel_id FROM private_threads
                WHERE true ON CONFLICT DO NOTHING";
    sqlx::query(shut).execute(&desk.app.pool).await.unwrap();
    assert_eq!(start().await.0, 200);
    let third = register_account(&desk.app.store, "third").await.id;
    for (count, by) in [(2000, admin.id), (400, member.id), (597, third)] {
        desk.add_threads(count, &elsewhere, by).await;
    }
    sqlx::query(shut).execute(&desk.app.pool).await.unwrap();
    assert_eq!(start().await.0, 200);
    let (status, said) = start().await;
    assert_eq!(
        (status, &said["code"]),
        (409, &json!("too_many_private_threads"))
    );
}
