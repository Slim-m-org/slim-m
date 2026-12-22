// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Interaction tokens: whose they are, what for, and for how long.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use serde_json::{Value, json};
use sha2::Sha256;
use uuid::Uuid;

use super::interactions::{Stage, button, stage};
use super::socket::{EVERYTHING, Live, listen};
use super::world::{PLAIN, make_bot, number};

const MINUTE: i64 = 60 * 1000;

/// A token this server would have made for something `by` ms earlier.
async fn older(stage: &Stage, token: &str, by: i64) -> String {
    let mut parts = URL_SAFE_NO_PAD.decode(token).unwrap();
    parts.truncate(40);
    let time = i64::from_be_bytes(parts[32..].try_into().unwrap()) - by;
    parts.splice(32.., time.to_be_bytes());
    let key = stage.world.app.store.discord_key().await.unwrap();
    let mut mac = Hmac::<Sha256>::new_from_slice(&key).unwrap();
    mac.update(b"interaction");
    mac.update(&parts);
    parts.extend(&mac.finalize().into_bytes()[..16]);
    URL_SAFE_NO_PAD.encode(parts)
}

#[tokio::test]
async fn a_token_speaks_for_no_other_bot_and_no_other_interaction() {
    let options = json!([{"type": 3, "name": "city", "description": "x", "autocomplete": true}]);
    let command = json!({"name": "weather", "description": "x", "options": options});
    let mut stage = stage("token-other", command).await;
    let member = stage.world.app.member.token.clone();
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    // A bot that never came near the Discord API, with one button in the channel.
    let (other, other_uuid) = make_bot(&stage.world.app, "other", PLAIN).await;
    let shown = Uuid::now_v7();
    let rows = json!([{"buttons": [{"label": "Go", "style": "primary", "custom_id": "go"}]}]);
    let body = json!({"id": shown, "content": "official notice", "components": rows});
    stage.world.native(&other, "POST", &path, body).await;

    let id = stage.command_uuid().await;
    let ask = format!(
        "/channels/{}/app-commands/{id}/suggestions",
        stage.world.general_uuid
    );
    let body = json!({"options": [{"name": "city", "type": 3, "value": "be", "focused": true}]});
    let (router, asker) = (stage.world.app.router.clone(), member.clone());
    let asking = tokio::spawn(async move {
        super::support::app::call(&router, "POST", &ask, Some(&asker), Some(body)).await
    });
    let question = stage.interaction().await;
    let token = question["token"].as_str().unwrap().to_owned();
    let none = json!({"type": 8, "data": {"choices": []}});
    stage.answer(&question, none).await;
    asking.await.unwrap();

    // Somebody presses the other bot's button under the id the token was made for.
    let said = URL_SAFE_NO_PAD.decode(&token).unwrap();
    let chosen = Uuid::from_slice(&said[..16]).unwrap();
    let press = format!("{path}/{shown}/interactions");
    let body = json!({"id": chosen, "custom_id": "go"});
    stage.world.native(&member, "POST", &press, body).await;

    let world = &stage.world;
    let numbers = [&world.bot_id, &number(&other_uuid)];
    for app in numbers {
        let hook = format!("/webhooks/{app}/{token}");
        let reply = world.call("POST", &hook, json!({"content": "hello"})).await;
        assert_eq!(reply.status, 404, "{}", reply.body);
    }
    let answer = format!(
        "/interactions/{}/{token}/callback",
        number(&chosen.to_string())
    );
    let edit = json!({"type": 7, "data": {"content": "changed"}});
    assert_eq!(world.call("POST", &answer, edit).await.status, 404);
    let listed = world.member_reads(&path).await;
    assert_eq!(listed.as_array().unwrap().len(), 1);
    assert_eq!(listed[0]["content"], "official notice");
}

#[tokio::test]
async fn the_address_has_to_name_the_bot_the_token_is_for() {
    let mut stage = stage("token-app", json!({"name": "x", "description": "x"})).await;
    let (_, other) = make_bot(&stage.world.app, "other", PLAIN).await;
    let sent = stage.run(json!([]), None).await;
    let data = json!({"type": 4, "data": {"content": "a"}});
    assert_eq!(stage.answer(&sent, data).await.status, 200);
    let token = sent["token"].as_str().unwrap();
    let wrong = format!("/webhooks/{}/{token}", number(&other));
    let world = &stage.world;
    world
        .refused(("POST", &wrong), json!({"content": "b"}), 404, 10015)
        .await;
    world
        .ok("POST", &stage.webhook(&sent), json!({"content": "b"}))
        .await;
}

#[tokio::test]
async fn a_token_is_good_for_a_quarter_of_an_hour() {
    let mut stage = stage("token-age", json!({"name": "x", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let data = json!({"type": 4, "data": {"content": "a"}});
    assert_eq!(stage.answer(&sent, data).await.status, 200);
    let fresh = sent["token"].as_str().unwrap();
    for (age, status) in [(14 * MINUTE, 200), (15 * MINUTE + 1, 404)] {
        let token = older(&stage, fresh, age).await;
        let made = i64::from_be_bytes(
            URL_SAFE_NO_PAD.decode(&token).unwrap()[32..40]
                .try_into()
                .unwrap(),
        );
        sqlx::query("UPDATE interactions SET created_at = ?")
            .bind(made)
            .execute(&stage.world.app.pool)
            .await
            .unwrap();
        let hook = format!("/webhooks/{}/{token}", stage.world.bot_id);
        let reply = stage
            .world
            .call("POST", &hook, json!({"content": "b"}))
            .await;
        assert_eq!(reply.status, status, "{age} {}", reply.body);
    }
}

#[tokio::test]
async fn a_token_ends_with_the_bots_own() {
    let mut stage = stage("token-revoked", json!({"name": "x", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let admin = stage.world.app.admin.token.clone();
    let revoke = format!("/bots/{}/revoke", stage.world.bot_uuid);
    let world = &stage.world;
    world.native(&admin, "POST", &revoke, Value::Null).await;
    let data = json!({"type": 4, "data": {"content": "a"}});
    let refused = stage.answer(&sent, data).await;
    assert_eq!(
        (refused.status.as_u16(), &refused.body["code"]),
        (401, &json!(50027))
    );
}

/// A connector acts for a person, within limits only the native API knows.
#[tokio::test]
async fn a_connector_is_let_in_nowhere() {
    let mut stage = stage("token-connector", json!({"name": "x", "description": "x"})).await;
    let shown = stage
        .world
        .say(json!({"content": "x", "components": [button("a")]}))
        .await;
    let sent = stage.press(&shown, "a", Value::Null).await;
    let world = &stage.world;
    sqlx::query("UPDATE users SET connector_principal = 1 WHERE id = ?")
        .bind(Uuid::parse_str(&world.bot_uuid).unwrap())
        .execute(&world.app.pool)
        .await
        .unwrap();
    let me = world.call("GET", "/users/@me", Value::Null).await;
    assert_eq!(me.status, 401);
    let answer = stage.answer(&sent, json!({"type": 6})).await;
    assert_eq!(answer.status, 401);
    let mut live = Live::open(listen(world).await, "").await;
    let who = json!({"token": world.bot, "intents": EVERYTHING, "properties": {}});
    live.send(json!({"op": 2, "d": who})).await;
    while live.frame().await.is_some() {}
    assert_eq!(live.closed, Some(4004));
}
