// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a connected bot stops hearing: when its token goes, when it is removed, and when a
//! channel goes out of its sight.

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
