// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One number for one message, whatever id its sender chose.

use serde_json::{Value, json};
use slimm_discord::ids::{EPOCH_MS, Kind, Snowflake};
use uuid::Uuid;

use super::socket::{EVERYTHING, Live, listen};
use super::world::{PLAIN, World, make_bot, now_ms, number};

/// A random id of version 4, which any client may send.
fn odd() -> Uuid {
    let now = Uuid::now_v7().as_u128();
    let mixed = now << 61 ^ now.wrapping_mul(0x9E37_79B9_7F4A_7C15);
    let plain = mixed & !(0xF << 76) & !(0b11 << 62);
    Uuid::from_u128(plain | 0x4 << 76 | 0b10 << 62 | 0xF0 << 120)
}

/// Two ids the rule gives one number.
fn twins(unix_ms: i64) -> (Uuid, Uuid) {
    let ms = u128::try_from(unix_ms).unwrap();
    let low = Uuid::now_v7().as_u128() & 0x3F_FFFF;
    let first = (ms << 80) | (0x7 << 76) | (0b10 << 62) | low;
    (Uuid::from_u128(first), Uuid::from_u128(first | 1 << 30))
}

struct Room {
    world: World,
    native: String,
    wire: String,
}

impl Room {
    async fn start(name: &str) -> Self {
        let world = World::start(name).await;
        Self {
            native: format!("/channels/{}/messages", world.general_uuid),
            wire: format!("/channels/{}/messages", world.general),
            world,
        }
    }

    async fn says(&self, id: Uuid, text: &str) {
        let member = &self.world.app.member.token;
        let body = json!({"id": id, "content": text});
        self.world.native(member, "POST", &self.native, body).await;
    }

    async fn unsays(&self, id: Uuid) {
        let member = &self.world.app.member.token;
        let path = format!("{}/{id}", self.native);
        self.world
            .native(member, "DELETE", &path, Value::Null)
            .await;
    }

    fn at(&self, message: &Value) -> String {
        format!("{}/{}", self.wire, message["id"].as_str().unwrap())
    }

    async fn left(&self) -> Vec<Value> {
        let left = self.world.member_reads(&self.native).await;
        let left = left.as_array().unwrap().iter();
        left.map(|one| one["content"].clone()).collect()
    }

    async fn exceptions(&self) -> i64 {
        sqlx::query_scalar("SELECT count(*) FROM discord_id_overrides WHERE kind = ?")
            .bind(Kind::Message as i64)
            .fetch_one(&self.world.app.pool)
            .await
            .unwrap()
    }
}

#[tokio::test]
async fn a_later_twin_does_not_take_a_messages_number() {
    let room = Room::start("numbers-twin").await;
    let mut live = Live::start(&room.world, EVERYTHING).await;
    let (low, high) = twins(now_ms());
    room.says(high, "first").await;
    let first = live.next("MESSAGE_CREATE").await;
    room.says(low, "second").await;
    let second = live.next("MESSAGE_CREATE").await;
    assert_eq!(first["id"], number(&high.to_string()));
    assert_ne!(first["id"], second["id"]);
    for one in [&first, &second] {
        let found = room.world.get(&room.at(one)).await;
        assert_eq!(found["content"], one["content"]);
    }
    room.world.ok("DELETE", &room.at(&first), Value::Null).await;
    assert_eq!(room.left().await, [json!("second")]);
}

/// Rows from before numbers were settled with the message.
#[tokio::test]
async fn twins_already_stored_are_told_apart_when_first_shown() {
    let room = Room::start("numbers-old").await;
    let (low, high) = twins(now_ms());
    room.says(high, "high").await;
    room.says(low, "low").await;
    sqlx::query("DELETE FROM discord_id_overrides WHERE kind = ?")
        .bind(Kind::Message as i64)
        .execute(&room.world.app.pool)
        .await
        .unwrap();
    let listed = room.world.get(&room.wire).await;
    let listed = listed.as_array().unwrap();
    assert_ne!(listed[0]["id"], listed[1]["id"]);
    for one in listed {
        let found = room.world.get(&room.at(one)).await;
        assert_eq!(found["content"], one["content"]);
    }
    assert_eq!(room.exceptions().await, 1);
}

#[tokio::test]
async fn an_odd_id_has_one_number_for_every_bot() {
    let room = Room::start("numbers-odd").await;
    let (second, _) = make_bot(&room.world.app, "second", PLAIN).await;
    let addr = listen(&room.world).await;
    let mut one = Live::start(&room.world, EVERYTHING).await;
    let mut two = Live::open(addr, "").await;
    two.identify(&second, EVERYTHING).await;
    two.next("GUILD_CREATE").await;
    for turn in 0..12 {
        room.says(odd(), &format!("{turn}")).await;
        let seen = one.next("MESSAGE_CREATE").await;
        assert_eq!(seen["id"], two.next("MESSAGE_CREATE").await["id"]);
        let found = room.world.get(&room.at(&seen)).await;
        assert_eq!(found["content"], format!("{turn}"));
    }
}

/// A bot reads a message's age from its number, and may only bulk delete young ones.
#[tokio::test]
async fn an_id_cannot_say_another_time_than_the_message_has() {
    let room = Room::start("numbers-time").await;
    let mut live = Live::start(&room.world, EVERYTHING).await;
    let day = 24 * 60 * 60 * 1000;
    for (off, kept) in [(-60 * day, false), (day, false), (-60 * 1000, true)] {
        let id = twins(now_ms() + off).0;
        room.says(id, "x").await;
        let seen = live.next("MESSAGE_CREATE").await["id"].clone();
        assert_eq!(seen == number(&id.to_string()), kept, "{off}");
        let ms = Snowflake::parse(seen.as_str().unwrap()).unwrap().unix_ms();
        assert!(ms.abs_diff(now_ms() as u64) < 2 * 60 * 1000, "{off}");
    }
}

/// A thread answers to its first message's number, so no message may have a channel's.
#[tokio::test]
async fn a_message_cannot_take_a_channels_number() {
    let room = Room::start("numbers-channel").await;
    let mut live = Live::start(&room.world, EVERYTHING).await;
    let channel = Uuid::parse_str(&room.world.general_uuid).unwrap();
    let twin = Uuid::from_u128(channel.as_u128() ^ 1 << 30);
    room.says(twin, "x").await;
    let seen = live.next("MESSAGE_CREATE").await;
    assert_ne!(seen["id"], room.world.general);
    assert_eq!(room.world.get(&room.at(&seen)).await["content"], "x");
}

#[tokio::test]
async fn a_number_given_once_is_never_given_away() {
    let room = Room::start("numbers-stay").await;
    let store = &room.world.app.store;
    let (id, other) = (odd(), odd());
    let now = now_ms() as u64 - EPOCH_MS;
    let at = |ms: u64| Snowflake(((now + ms) << 22) | 5);
    let set = |number, id| store.set_discord_override(Kind::Message, number, id);
    assert!(set(at(0), id).await.unwrap());
    assert!(set(at(0), id).await.unwrap(), "the same again is no change");
    assert!(!set(at(9), id).await.unwrap());
    assert!(!set(at(0), other).await.unwrap());
    let named = store.discord_object(Kind::Message, at(0)).await.unwrap();
    assert_eq!(named, Some(id));
    let own = store.discord_number(Kind::Message, id).await.unwrap();
    assert_eq!(own, at(0));
}

#[tokio::test]
async fn sessions_that_ask_at_once_hear_the_same_number() {
    let room = Room::start("numbers-race").await;
    let id = odd();
    let asking = (0..16).map(|_| {
        let store = room.world.app.store.clone();
        tokio::spawn(async move { store.discord_number(Kind::Message, id).await.unwrap() })
    });
    let heard = futures_util::future::join_all(asking).await;
    let first = *heard[0].as_ref().unwrap();
    assert!(heard.iter().all(|one| *one.as_ref().unwrap() == first));
    assert_eq!(room.exceptions().await, 1);
}

#[tokio::test]
async fn an_exception_goes_with_its_message() {
    let room = Room::start("numbers-sweep").await;
    let mut live = Live::start(&room.world, EVERYTHING).await;
    let ids: Vec<Uuid> = (0..4).map(|_| odd()).collect();
    for id in &ids {
        room.says(*id, "x").await;
        let seen = live.next("MESSAGE_CREATE").await["id"].clone();
        if *id != ids[3] {
            room.unsays(*id).await;
            assert_eq!(live.next("MESSAGE_DELETE").await["id"], seen);
        }
    }
    let store = &room.world.app.store;
    store.sweep_discord_numbers().await.unwrap();
    assert_eq!(room.exceptions().await, 4, "bots may still be told of them");
    sqlx::query("UPDATE messages SET deleted_at = deleted_at - 3600001")
        .execute(&room.world.app.pool)
        .await
        .unwrap();
    assert_eq!(store.sweep_discord_numbers().await.unwrap(), 3);
    assert_eq!(
        room.exceptions().await,
        1,
        "the one still there keeps its own"
    );
}
