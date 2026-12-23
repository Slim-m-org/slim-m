// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What holds a webhook back: the rights of the bot it was made for, at both of its addresses,
//! and budgets of its own.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::Class;

use super::hidden::{deny, hide};
use super::limits::{leave, limited_with};
use super::support::app::call;
use super::webhooks::{MANAGES, address, make, native_webhook};
use super::world::{PLAIN, World};

const MANAGE_ONLY: i64 = Permissions::MANAGE_SERVER.bits();

/// The id the app knows the newest webhook by.
async fn native_id(world: &World) -> String {
    let admin = &world.app.admin.token;
    let all = world.native(admin, "GET", "/webhooks", Value::Null).await;
    all[0]["id"].as_str().unwrap().to_owned()
}

/// Posts at the app's own address and at Discord's: the two statuses.
async fn post_at_both(world: &World, native_id: &str, number: &str, token: &str) -> [u16; 2] {
    let body = json!({"content": "x"});
    let path = format!("/webhooks/{native_id}/{token}");
    let (native, _) = call(&world.app.router, "POST", &path, None, Some(body.clone())).await;
    let path = format!("/webhooks/{number}/{token}");
    let shaped = world.bare("POST", &path, body).await;
    [native.as_u16(), shaped.status.as_u16()]
}

/// The token of a new webhook of the bot, after `rotated_by` gave it another address.
async fn token_after(world: &World, hook: &Value, rotated_by: Option<&str>) -> String {
    let Some(who) = rotated_by else {
        return hook["token"].as_str().unwrap().to_owned();
    };
    let path = format!("/webhooks/{}/rotate", native_id(world).await);
    let new = world.native(who, "POST", &path, Value::Null).await;
    let path = new["delivery_path"].as_str().unwrap();
    path.rsplit_once('/').unwrap().1.to_owned()
}

#[tokio::test]
async fn a_bots_webhook_stops_at_both_addresses_when_the_bot_may_not_post() {
    for case in ["made", "rotated-by-bot", "rotated-by-admin"] {
        let world = World::with(&format!("hook-rights-{case}"), MANAGE_ONLY).await;
        let admin = &world.app.admin.token;
        let hook = make(&world, "Bridge").await;
        let rotated_by = match case {
            "made" => None,
            "rotated-by-bot" => Some(world.bot.as_str()),
            _ => Some(admin.as_str()),
        };
        let token = token_after(&world, &hook, rotated_by).await;
        let (id, number) = (native_id(&world).await, hook["id"].as_str().unwrap());
        let general = &world.general_uuid;
        let said = async || post_at_both(&world, &id, number, &token).await;
        assert_eq!(said().await, [204, 204], "{case}: while the bot may");
        let path = format!("/webhooks/{number}/{token}");
        let seen = world.bare("GET", &path, Value::Null).await;
        assert_eq!(seen.body["application_id"], world.bot_id.as_str());

        deny(&world, general, Permissions::SEND_MESSAGES).await;
        assert_eq!(said().await, [403, 403], "{case}: where it only reads");
        hide(&world, general).await;
        assert_eq!(said().await, [403, 403], "{case}: where it sees nothing");
        deny(&world, general, Permissions::NONE).await;
        assert_eq!(said().await, [204, 204], "{case}: when it may again");

        let bot = format!("/bots/{}", world.bot_uuid);
        let off = format!("{bot}/revoke");
        world.native(admin, "POST", &off, Value::Null).await;
        assert_eq!(said().await, [404, 404], "{case}: without a token");
        // The table of operations says so to whoever takes a bot's token away.
        let again = format!("{bot}/token");
        world.native(admin, "POST", &again, json!({})).await;
        assert_eq!(said().await, [204, 204], "{case}: with a new token");
    }
}

/// Nobody's rights count for one a person made, and so it was before bots had any.
/// The token manages the webhook while either right covers that, and posts without them.
#[tokio::test]
async fn a_right_kept_beside_the_role_covers_what_the_token_manages() {
    let world = World::start("webhook-kept-right").await;
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    let made = format!("/channels/{}/webhooks", world.general);
    let hook = world.ok("POST", &made, json!({"name": "news"})).await;
    let (id, token) = (&hook["id"], &hook["token"]);
    let path = format!(
        "/webhooks/{}/{}",
        id.as_str().unwrap(),
        token.as_str().unwrap()
    );
    let native = PLAIN | Permissions::MANAGE_SERVER.bits();
    for (turn, (held, kept, manages)) in [
        (PLAIN, json!(["manage_webhooks"]), true),
        (PLAIN, json!([]), false),
        (native, json!([]), true),
        (PLAIN, json!(["manage_threads"]), false),
        (native, json!(["manage_webhooks"]), true),
    ]
    .into_iter()
    .enumerate()
    {
        world.approve(held, kept).await;
        let name = json!({"name": format!("news {turn}")});
        let renamed = world.call("PATCH", &path, name).await;
        let expected = if manages { 200 } else { 403 };
        assert_eq!(renamed.status, expected, "{turn} {}", renamed.body);
        let post = format!("{path}?wait=true");
        world.ok("POST", &post, json!({"content": "x"})).await;
    }
    world.approve(PLAIN, json!([])).await;
    world
        .refused(("DELETE", &path), Value::Null, 403, 50013)
        .await;
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    world.ok("DELETE", &path, Value::Null).await;
}

#[tokio::test]
async fn a_persons_webhook_goes_on_whatever_channel_it_is_in() {
    let world = World::with("hook-person-stays", MANAGES).await;
    let (number, token) = native_webhook(&world).await;
    let id = native_id(&world).await;
    hide(&world, &world.general_uuid).await;
    let said = post_at_both(&world, &id, &number, &token).await;
    assert_eq!(said, [204, 204]);
}

#[tokio::test]
async fn a_webhook_spends_its_own_budget_and_not_its_bots() {
    let (world, limiter, bots) = limited_with("hook-budget", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let own = format!("webhook:{}", native_id(&world).await);
    let together = format!("webhooks-of:{}", world.bot_uuid);
    let path = format!("{}?wait=true", address(&hook));
    let say = async || world.bare("POST", &path, json!({"content": "x"})).await;
    let bot_says = format!("/channels/{}/messages", world.general);
    for (class, key) in [
        (Class::Write, &own),
        (Class::Write, &together),
        (Class::BotAnswer, &own),
    ] {
        leave(&limiter, class, key, 0.0);
        let over = say().await;
        assert_eq!(over.status, 429, "{class:?} {key}");
        assert!(over.body["retry_after"].as_f64().unwrap() > 0.0);
        world.ok("POST", &bot_says, json!({"content": "own"})).await;
        leave(&limiter, class, key, 9.0);
    }
    leave(&limiter, Class::Upload, &own, 0.0);
    let files = [("files[0]", "a.txt", "aaa")];
    let over = world.bare_form(("POST", &path), json!({}), &files).await;
    assert_eq!(over.status, 429, "{}", over.body);
    let sent = world.form(("POST", &bot_says), json!({}), &files).await;
    assert_eq!(sent.status, 200, "{}", sent.body);

    // And the other way round: a busy bot does not stop its webhook.
    for class in [Class::Write, Class::AuthedRead] {
        leave(&limiter, class, &bots, 0.0);
    }
    let sent = say().await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_ne!(sent.headers["x-ratelimit-remaining"], "0");
    let id = sent.body["id"].as_str().unwrap();
    let one = format!("{}/messages/{id}", address(&hook));
    assert_eq!(world.bare("GET", &one, Value::Null).await.status, 200);
}

/// Who tried too many tokens is not looked up any more, even with a good one.
#[tokio::test]
async fn an_address_that_guessed_too_often_is_turned_away_first() {
    let (world, limiter, _) = limited_with("hook-guesser", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    leave(&limiter, Class::BotRefusal, "ip:unknown", 0.0);
    let reply = world.bare("GET", &address(&hook), Value::Null).await;
    assert_eq!(reply.status, 429);
}

#[tokio::test]
async fn a_bot_fills_a_channel_up_to_discords_number_and_people_go_on() {
    let world = World::with("hook-cap", MANAGES).await;
    for n in 0..14 {
        make(&world, &format!("n{n}")).await;
    }
    native_webhook(&world).await;
    let path = format!("/channels/{}/webhooks", world.general);
    world
        .refused(("POST", &path), json!({"name": "x"}), 400, 30007)
        .await;
    native_webhook(&world).await;
    assert_eq!(world.get(&path).await.as_array().unwrap().len(), 16);
}
