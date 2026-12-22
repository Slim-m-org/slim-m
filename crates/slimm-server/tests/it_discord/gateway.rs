// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The live connection.

use std::time::Duration;

use serde_json::{Value, json};

use super::description::is_a;
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::call;
use super::world::{World, make_bot, number};

const GUILDS: u64 = 1;
const GUILD_MESSAGES: u64 = 1 << 9;

#[tokio::test]
async fn a_connection_starts_with_ready_and_the_server() {
    let world = World::start("ready").await;
    let mut live = Live::open(listen(&world).await, "").await;
    live.identify(&world.bot, EVERYTHING).await;
    let ready = live.ready.clone();
    assert_eq!(
        (&ready["user"]["id"], &ready["v"]),
        (&json!(world.bot_id), &json!(10))
    );
    assert_eq!(
        ready["guilds"],
        json!([{"id": world.guild, "unavailable": true}])
    );
    assert!(
        ready["resume_gateway_url"]
            .as_str()
            .unwrap()
            .starts_with("ws")
    );
    let guild = live.next("GUILD_CREATE").await;
    assert_eq!(guild["owner_id"], number(&world.app.admin.id.to_string()));
    assert!(guild["channels"].to_string().contains(&world.general));
    is_a("GuildResponse", &{
        let mut plain = guild.clone();
        let extra = [
            "channels",
            "threads",
            "members",
            "presences",
            "voice_states",
            "joined_at",
            "large",
            "unavailable",
            "member_count",
            "stage_instances",
            "guild_scheduled_events",
            "soundboard_sounds",
        ];
        plain
            .as_object_mut()
            .unwrap()
            .retain(|name, _| !extra.contains(&name.as_str()));
        plain
    });
    live.send(json!({"op": 1, "d": live.seen})).await;
    live.op(11).await;
}

#[tokio::test]
async fn messages_reactions_and_typing_arrive_as_they_happen() {
    let world = World::start("events").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let member = &world.app.member.token;
    let said = world.person_says(member, "hello").await;
    let made = live.next("MESSAGE_CREATE").await;
    assert_eq!(
        (&made["content"], &made["guild_id"]),
        (&json!("hello"), &json!(world.guild))
    );
    assert_eq!(made["member"]["roles"], json!([]));
    let mut plain = made.clone();
    for extra in ["guild_id", "member"] {
        plain.as_object_mut().unwrap().remove(extra);
    }
    is_a("MessageResponse", &plain);
    let id = said["id"].as_str().unwrap();
    let path = format!("/channels/{}/messages/{id}", world.general_uuid);
    world
        .native(member, "PATCH", &path, json!({"content": "hi"}))
        .await;
    let changed = live.next("MESSAGE_UPDATE").await;
    assert_eq!(
        (&changed["id"], &changed["content"]),
        (&made["id"], &json!("hi"))
    );
    world
        .native(
            member,
            "PUT",
            &format!("/messages/{id}/reactions/%E2%9C%85"),
            Value::Null,
        )
        .await;
    let reaction = live.next("MESSAGE_REACTION_ADD").await;
    assert_eq!(
        (&reaction["user_id"], &reaction["emoji"]["name"]),
        (&json!(world.member_number()), &json!("\u{2705}"))
    );
    world.native(member, "DELETE", &path, Value::Null).await;
    assert_eq!(live.next("MESSAGE_DELETE").await["id"], made["id"]);
}

#[tokio::test]
async fn channels_roles_and_people_arrive_as_they_change() {
    let world = World::start("places").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let channel = world.app.create_channel("new-place").await;
    let made = live.next("CHANNEL_CREATE").await;
    assert_eq!(
        (&made["id"], &made["name"]),
        (&json!(number(&channel)), &json!("new-place"))
    );
    let role = world.app.create_role("Fans", 0).await;
    assert_eq!(live.next("GUILD_ROLE_CREATE").await["role"]["name"], "Fans");
    let path = format!("/members/{}/roles/{role}", world.app.member.id);
    world
        .native(&world.app.admin.token, "PUT", &path, Value::Null)
        .await;
    let member = live.next("GUILD_MEMBER_UPDATE").await;
    assert_eq!(member["roles"], json!([number(&role)]));
    world
        .native(
            &world.app.admin.token,
            "DELETE",
            &format!("/channels/{channel}"),
            Value::Null,
        )
        .await;
    assert_eq!(live.next("CHANNEL_DELETE").await["id"], made["id"]);
}

#[tokio::test]
async fn only_what_was_asked_for_is_sent_and_text_only_with_its_intent() {
    let world = World::start("intents").await;
    let mut quiet = Live::start(&world, GUILDS).await;
    let mut blind = Live::start(&world, GUILDS | GUILD_MESSAGES).await;
    let member = &world.app.member.token;
    world.person_says(member, "private matter").await;
    world.person_says(member, "hey @helper").await;
    assert_eq!(quiet.until_quiet().await, [] as [String; 0]);
    let first = blind.next("MESSAGE_CREATE").await;
    assert_eq!(
        (&first["content"], &first["embeds"]),
        (&json!(""), &json!([]))
    );
    let to_it = blind.next("MESSAGE_CREATE").await;
    assert_eq!(to_it["content"], format!("hey <@{}>", world.bot_id));

    let mut old = Live::open_at(listen(&world).await, 8, "").await;
    old.identify(&world.bot, GUILDS | GUILD_MESSAGES).await;
    world.person_says(member, "as it used to be").await;
    let text = &old.next("MESSAGE_CREATE").await["content"];
    assert_eq!(text, "as it used to be");
}

#[tokio::test]
async fn a_lost_connection_resumes_where_it_was() {
    let world = World::start("resume").await;
    let live = Live::start(&world, EVERYTHING).await;
    let addr = listen(&world).await;
    let (session, seen) = live.cut();
    world
        .person_says(&world.app.member.token, "while you were away")
        .await;
    let mut back = Live::open(addr, "").await;
    back.seen = seen;
    back.send(json!({"op": 6, "d": {"token": world.bot, "session_id": session, "seq": seen}}))
        .await;
    assert_eq!(
        back.next("MESSAGE_CREATE").await["content"],
        "while you were away"
    );
    back.next("RESUMED").await;

    let mut lost = Live::open(addr, "").await;
    lost.send(json!({"op": 6, "d": {"token": world.bot, "session_id": "nope", "seq": 1}}))
        .await;
    assert_eq!(lost.op(9).await["d"], false);
}

#[tokio::test]
async fn another_bot_cannot_take_over_a_session() {
    let world = World::start("steal").await;
    let live = Live::start(&world, EVERYTHING).await;
    let (other, _) = make_bot(&world.app, "second", super::world::PLAIN).await;
    let mut thief = Live::open(listen(&world).await, "").await;
    thief
        .send(json!({"op": 6, "d": {"token": other, "session_id": live.session, "seq": live.seen}}))
        .await;
    assert_eq!(thief.op(9).await["d"], false);
}

#[tokio::test]
async fn a_wrong_token_closes_the_connection() {
    let world = World::start("bad-token").await;
    let mut live = Live::open(listen(&world).await, "").await;
    let who = json!({"token": "nope", "intents": 0, "properties": {}});
    live.send(json!({"op": 2, "d": who})).await;
    while live.frame().await.is_some() {}
    assert_eq!(live.closed, Some(4004));
}

#[tokio::test]
async fn a_zlib_stream_unpacks_across_frames() {
    let world = World::start("zlib").await;
    let mut live = Live::open(listen(&world).await, "&compress=zlib-stream").await;
    live.identify(&world.bot, EVERYTHING).await;
    live.next("GUILD_CREATE").await;
    world.person_says(&world.app.member.token, "packed").await;
    assert_eq!(live.next("MESSAGE_CREATE").await["content"], "packed");
}

#[tokio::test]
async fn people_are_sent_in_chunks_when_asked_for() {
    let world = World::start("chunks").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let all =
        json!({"guild_id": world.guild, "query": "", "limit": 0, "nonce": "n1", "presences": true});
    live.send(json!({"op": 8, "d": all})).await;
    let chunk = live.next("GUILD_MEMBERS_CHUNK").await;
    assert_eq!(
        (chunk["members"].as_array().unwrap().len(), &chunk["nonce"]),
        (3, &json!("n1"))
    );
    assert_eq!(
        (&chunk["chunk_index"], &chunk["chunk_count"]),
        (&json!(0), &json!(1))
    );
    let some = json!({"guild_id": world.guild, "user_ids": [world.member_number(), "1"]});
    live.send(json!({"op": 8, "d": some})).await;
    let chunk = live.next("GUILD_MEMBERS_CHUNK").await;
    assert_eq!(
        (
            &chunk["members"][0]["user"]["username"],
            &chunk["not_found"]
        ),
        (&json!("member"), &json!(["1"]))
    );
}

#[tokio::test]
async fn the_server_pings_so_a_quiet_connection_stays_open() {
    let world = World::start("ping").await;
    let mut live = Live::start(&world, GUILDS).await;
    assert!(live.pinged(Duration::from_secs(32)).await);
}

#[tokio::test]
async fn people_coming_and_going_are_told() {
    let world = World::start("joins").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let admin = &world.app.admin.token;
    let invite = world.native(admin, "POST", "/invites", json!({})).await;
    let body = json!({"username": "newcomer", "display_name": "New", "password": "long enough 1",
        "device_name": "t", "invite_code": invite["code"]});
    let (status, joined) = call(
        &world.app.router,
        "POST",
        "/auth/register",
        None,
        Some(body),
    )
    .await;
    assert!(status.is_success(), "{joined}");
    let came = live.next("GUILD_MEMBER_ADD").await;
    assert_eq!(
        (&came["user"]["username"], &came["guild_id"]),
        (&json!("newcomer"), &json!(world.guild))
    );
    let path = format!("/members/{}/removal", joined["user_id"].as_str().unwrap());
    world.native(admin, "PUT", &path, Value::Null).await;
    assert_eq!(
        live.next("GUILD_MEMBER_REMOVE").await["user"]["id"],
        came["user"]["id"]
    );
}
