// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a connected bot stops hearing: when its token goes, when it is removed, and when a
//! channel goes out of its sight. And what one session of a bot does to its others.

use std::time::Duration;

use futures_util::future::join_all;
use serde_json::{Value, json};

use super::hidden::hide;
use super::socket::{EVERYTHING, Live, listen};
use super::world::{PLAIN, World, make_bot};

/// Every event until the server closes the connection.
async fn until_closed(live: &mut Live) -> Vec<Value> {
    let mut names = Vec::new();
    while let Some(frame) = live.frame().await {
        names.push(frame["t"].clone());
    }
    names
}

#[tokio::test]
async fn a_bot_whose_token_is_revoked_is_cut_off_and_cannot_come_back() {
    let world = World::start("cut-token").await;
    let admin = world.app.admin.token.clone();
    let mut live = Live::start(&world, EVERYTHING).await;
    let revoke = format!("/bots/{}/revoke", world.bot_uuid);
    world.native(&admin, "POST", &revoke, Value::Null).await;
    world.person_says(&world.app.member.token, "secret").await;
    let heard = until_closed(&mut live).await;
    assert_eq!(live.closed, Some(4004));
    assert!(!heard.contains(&json!("MESSAGE_CREATE")), "{heard:?}");
}

#[tokio::test]
async fn a_token_revoked_while_the_bot_was_away_resumes_nothing() {
    let world = World::start("cut-away").await;
    let addr = listen(&world).await;
    let (token, uuid) = make_bot(&world.app, "away", PLAIN).await;
    let mut live = Live::open(addr, "").await;
    live.identify(&token, EVERYTHING).await;
    live.next("GUILD_CREATE").await;
    let (session, seen) = live.cut();
    let revoke = format!("/bots/{uuid}/revoke");
    world
        .native(&world.app.admin.token, "POST", &revoke, Value::Null)
        .await;
    let mut back = Live::open(addr, "").await;
    let resume = json!({"token": token, "session_id": session, "seq": seen});
    back.send(json!({"op": 6, "d": resume})).await;
    assert_eq!(until_closed(&mut back).await, [] as [Value; 0]);
    assert_eq!(back.closed, Some(4004));
}

#[tokio::test]
async fn a_bot_removed_from_the_server_is_told_and_hears_no_more() {
    let world = World::start("cut-removed").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let removal = format!("/members/{}/removal", world.bot_uuid);
    world
        .native(&world.app.admin.token, "PUT", &removal, Value::Null)
        .await;
    world.person_says(&world.app.member.token, "secret").await;
    let heard = until_closed(&mut live).await;
    assert_eq!(live.closed, Some(4004));
    assert!(!heard.contains(&json!("MESSAGE_CREATE")), "{heard:?}");
    let me = world.call("GET", "/users/@me", Value::Null).await;
    assert_eq!(me.status, 401);
}

#[tokio::test]
async fn a_channel_that_goes_out_of_sight_is_gone_and_goes_quiet() {
    let world = World::with("cut-sight", 0).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    hide(&world, &world.general_uuid).await;
    world
        .person_says(&world.app.admin.token, "staff only")
        .await;
    assert_eq!(live.next("CHANNEL_DELETE").await["id"], world.general);
    let heard = live.until_quiet().await;
    assert!(!heard.contains(&"MESSAGE_CREATE".to_owned()), "{heard:?}");
}

/// A second connection of the same part goes on next to the first, as on Discord.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn connections_of_a_bot_that_start_at_once_all_go_on() {
    let world = World::start("start-at-once").await;
    let addr = listen(&world).await;
    for round in 0..5 {
        let (token, _) = make_bot(&world.app, &format!("twins{round}"), PLAIN).await;
        let mut all = join_all((0..8).map(|_| Live::open(addr, ""))).await;
        // It waits for READY, which a session that was ended before it had its connection never says.
        join_all(all.iter_mut().map(|one| one.identify(&token, EVERYTHING))).await;
    }
}

/// Whether the session can still be resumed.
async fn comes_back(world: &World, (session, seen): (String, u64)) -> bool {
    let mut back = Live::open(listen(world).await, "").await;
    back.seen = seen;
    let resume = json!({"token": world.bot, "session_id": session, "seq": seen});
    back.send(json!({"op": 6, "d": resume})).await;
    let said = back.frame().await.unwrap();
    assert!(said["op"] == 9 || said["t"] == "RESUMED", "{said}");
    said["op"] != 9
}

#[tokio::test]
async fn a_new_session_replaces_a_lost_one_of_its_own_part_only() {
    let world = World::start("replaced").await;
    let addr = listen(&world).await;
    let mut lost = Vec::new();
    for part in [0, 1] {
        let mut live = Live::open(addr, "").await;
        live.identify_as(&world.bot, 1, [part, 2]).await;
        live.until_quiet().await;
        lost.push(live.cut());
    }
    tokio::time::sleep(Duration::from_millis(300)).await;
    let mut new = Live::open(addr, "").await;
    new.identify_as(&world.bot, 1, [0, 2]).await;
    let [replaced, other] = lost.try_into().unwrap();
    assert!(!comes_back(&world, replaced).await);
    assert!(comes_back(&world, other).await);
}
