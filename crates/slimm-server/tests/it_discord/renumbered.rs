// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The numbers that do change: the server's at its first copy, and a person's who claims theirs.

use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_server::http::AppState;
use slimm_server::hub::{Hub, Renumbered};
use slimm_server::store::Store;
use uuid::Uuid;

use super::socket::{EVERYTHING, Live, listen};
use super::support::app::{TestApp, builder, register_account};
use super::world::{PLAIN, World, number};

/// A world, and the state that a copy of a server would act on.
async fn world(name: &str) -> (World, AppState) {
    let hub = Hub::new();
    let app = TestApp::start_with(name, |state| state.hub(hub.clone())).await;
    let state = builder(app.store.clone()).hub(hub).build();
    (World::in_app(app, PLAIN).await, state)
}

async fn write_down(world: &World, kind: Kind, number: &str, id: Uuid) {
    let sql = "INSERT INTO discord_id_overrides (kind, snowflake, id) VALUES (?, ?, ?)";
    sqlx::query(sql)
        .bind(kind as i64)
        .bind(number.parse::<i64>().unwrap())
        .bind(id)
        .execute(&world.app.pool)
        .await
        .unwrap();
}

async fn starts_left(world: &World) -> u64 {
    let said = world.get("/gateway/bot").await;
    let left = said["session_start_limit"]["remaining"].as_u64();
    left.unwrap()
}

#[tokio::test]
async fn a_new_server_number_starts_every_session_anew() {
    let (world, state) = world("renumbered-server").await;
    let everyone = world.app.store.everyone_role_id().await.unwrap().unwrap();
    let rule = format!(
        "/channels/{}/overwrites/role/{everyone}",
        world.general_uuid
    );
    let admin = &world.app.admin.token;
    let body = json!({"allow": 0, "deny": 1 << 16});
    world.native(admin, "PUT", &rule, body).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let left = starts_left(&world).await;
    let new = "175928847299117063";
    write_down(&world, Kind::Guild, new, everyone).await;
    state.discord_renumbered(Renumbered::Server);
    live.op(7).await;
    assert_eq!(live.frame().await, None);

    let mut back = Live::open(listen(&world).await, "").await;
    let (session, seen) = live.cut();
    let resume = json!({"token": world.bot, "session_id": session, "seq": seen});
    back.send(json!({"op": 6, "d": resume})).await;
    assert_eq!(back.op(9).await["d"], false);
    back.identify(&world.bot, EVERYTHING).await;
    assert_eq!(back.ready["guilds"][0]["id"], new);
    let guild = back.next("GUILD_CREATE").await;
    let rules = guild["channels"].to_string();
    assert!(rules.contains(new), "{rules}");
    assert!(!rules.contains(&world.guild), "{rules}");
    let server = world.get(&format!("/guilds/{new}")).await;
    assert_eq!(server["id"], new);
    let old = format!("/guilds/{}", world.guild);
    world.refused(("GET", &old), Value::Null, 404, 10004).await;
    assert_eq!(starts_left(&world).await, left, "that start is given back");
}

#[tokio::test]
async fn a_claimed_number_goes_to_the_person_and_away_from_the_copy() {
    let (world, state) = world("renumbered-person").await;
    let store = &world.app.store;
    let copy = register_account(store, "copy").await.id.0;
    let member = world.app.member.id.0;
    let mut live = Live::start(&world, EVERYTHING).await;
    let token = &world.app.member.token;
    world.person_says(token, "before").await;
    let before = live.next("MESSAGE_CREATE").await["author"]["id"].clone();
    assert_eq!(before, world.member_number());

    let mut tx = world.app.pool.begin().await.unwrap();
    let theirs = Snowflake::parse(&number(&copy.to_string())).unwrap();
    let passed = Store::pass_discord_number(&mut tx, theirs, copy, member).await;
    tx.commit().await.unwrap();
    assert!(passed.unwrap());
    state.discord_renumbered(Renumbered::Person);

    world.person_says(token, "after").await;
    let after = live.next("MESSAGE_CREATE").await["author"]["id"].clone();
    assert_eq!(after, theirs.to_string(), "the session goes on for now");
    let named = store.discord_object(Kind::User, theirs).await.unwrap();
    assert_eq!(named, Some(member));
    let given_up = Snowflake::parse(before.as_str().unwrap()).unwrap();
    let named = store.discord_object(Kind::User, given_up).await.unwrap();
    assert_eq!(named, None);
    let copys = store.discord_number(Kind::User, copy).await.unwrap();
    assert!(copys != theirs && copys != given_up);

    // Somebody else they claim later brings a number that was written down.
    let other = register_account(store, "other").await.id.0;
    write_down(&world, Kind::User, "175928847299117064", other).await;
    let mut conn = world.app.pool.acquire().await.unwrap();
    let second = Snowflake(175928847299117064);
    let passed = Store::pass_discord_number(&mut conn, second, other, member).await;
    assert!(passed.unwrap());
    drop(conn);
    store.forget_discord_numbers();
    let now = store.discord_number(Kind::User, member).await.unwrap();
    assert_eq!(now, second);
}

/// One copied account, claimed by one member, given up, and claimed by another.
#[tokio::test]
async fn a_number_follows_the_last_claim() {
    let (world, _) = world("renumbered-twice").await;
    let store = &world.app.store;
    let [copy, second, stranger] = ["copy", "second", "stranger"];
    let copy = register_account(store, copy).await.id.0;
    let second = register_account(store, second).await.id.0;
    let stranger = register_account(store, stranger).await.id.0;
    let first = world.app.member.id.0;
    let by_rule = |id: Uuid| Snowflake::from_uuid(id).unwrap();
    let discords = by_rule(copy);
    // Back to the copy at last, which is what undoing a claim does.
    for (to, others) in [
        (first, [second, copy]),
        (second, [first, copy]),
        (copy, [first, second]),
    ] {
        let mut conn = world.app.pool.acquire().await.unwrap();
        let passed = Store::pass_discord_number(&mut conn, discords, copy, to).await;
        drop(conn);
        assert!(passed.unwrap());
        store.forget_discord_numbers();
        let named = store.discord_object(Kind::User, discords).await.unwrap();
        assert_eq!(named, Some(to));
        assert_eq!(
            store.discord_number(Kind::User, to).await.unwrap(),
            discords
        );
        for other in others {
            let theirs = store.discord_number(Kind::User, other).await.unwrap();
            assert_ne!(theirs, discords);
            assert!(other == copy || theirs == by_rule(other), "their own again");
        }
    }
    // The number of somebody who has nothing to do with the copy is not to be had.
    let mut conn = world.app.pool.acquire().await.unwrap();
    let passed = Store::pass_discord_number(&mut conn, by_rule(stranger), copy, first).await;
    drop(conn);
    assert!(!passed.unwrap());
    store.forget_discord_numbers();
    let theirs = store.discord_number(Kind::User, stranger).await.unwrap();
    assert_eq!(theirs, by_rule(stranger));
}

/// A copied forum post hangs off a line that was made here, and keeps its own number.
#[tokio::test]
async fn a_thread_with_a_number_written_down_goes_by_that() {
    let (world, _) = world("renumbered-thread").await;
    let member = world.app.member.token.clone();
    let mut threads = Vec::new();
    for text in ["plain", "copied"] {
        let first = world.person_says(&member, text).await;
        let first = first["id"].as_str().unwrap().to_owned();
        let open = format!("/channels/{}/messages/{first}/thread", world.general_uuid);
        let thread = world.native(&member, "POST", &open, Value::Null).await;
        let thread = Uuid::parse_str(thread["id"].as_str().unwrap()).unwrap();
        threads.push((thread, number(&first)));
    }
    let own = "175928847299117065";
    write_down(&world, Kind::Channel, own, threads[1].0).await;
    let store = Store::new(world.app.pool.clone());
    for (thread, expected) in [(threads[0].0, threads[0].1.as_str()), (threads[1].0, own)] {
        let said = store.discord_channel_number(thread).await.unwrap();
        assert_eq!(said.to_string(), expected);
    }
    let path = format!("/channels/{own}");
    assert_eq!(world.get(&path).await["id"], own);
}
