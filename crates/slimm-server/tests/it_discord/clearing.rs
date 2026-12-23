// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a moderator takes away: other people's reactions, and many messages at once.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::socket::{EVERYTHING, Live};
use super::support::app::call;
use super::world::{PLAIN, World, make_bot, number};

const YES: &str = "%F0%9F%91%8D";
const NO: &str = "%F0%9F%91%8E";

/// A message with a thumb up from two people and a thumb down from one.
async fn voted(world: &World) -> (String, String) {
    let sent = world.person_says(&world.app.admin.token, "vote").await;
    let native = sent["id"].as_str().unwrap().to_owned();
    for (token, emoji) in [
        (&world.app.admin.token, YES),
        (&world.app.member.token, YES),
        (&world.app.member.token, NO),
    ] {
        let path = format!("/messages/{native}/reactions/{emoji}");
        world.native(token, "PUT", &path, Value::Null).await;
    }
    let id = number(&native);
    (format!("/channels/{}/messages/{id}", world.general), native)
}

async fn counts(world: &World, path: &str) -> Vec<(String, u64)> {
    let shown = world.get(path).await;
    let all = shown["reactions"].as_array().cloned().unwrap_or_default();
    all.iter()
        .map(|one| {
            let name = one["emoji"]["name"].as_str().unwrap().to_owned();
            (name, one["count"].as_u64().unwrap())
        })
        .collect()
}

fn up(count: u64) -> (String, u64) {
    ("\u{1f44d}".to_owned(), count)
}

fn down(count: u64) -> (String, u64) {
    ("\u{1f44e}".to_owned(), count)
}

#[tokio::test]
async fn one_persons_reaction_is_taken_away() {
    let world = World::start("clear-one").await;
    let (path, _) = voted(&world).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let who = world.member_number();
    let one = format!("{path}/reactions/{YES}/{who}");
    world.ok("DELETE", &one, Value::Null).await;
    let told = live.next("MESSAGE_REACTION_REMOVE").await;
    assert_eq!(told["user_id"], json!(who));
    assert_eq!(counts(&world, &path).await, [up(1), down(1)]);
    // Once more changes nothing, and tells nobody.
    world.ok("DELETE", &one, Value::Null).await;
    assert_eq!(live.until_quiet().await, [] as [String; 0]);

    world
        .ok("PUT", &format!("{path}/reactions/{YES}/@me"), Value::Null)
        .await;
    let own = format!("{path}/reactions/{YES}/{}", world.bot_id);
    world.ok("DELETE", &own, Value::Null).await;
    assert_eq!(counts(&world, &path).await, [up(1), down(1)]);
    let nobody = format!("{path}/reactions/{YES}/123");
    world
        .refused(("DELETE", &nobody), Value::Null, 404, 10013)
        .await;
}

#[tokio::test]
async fn an_emoji_or_every_reaction_is_cleared() {
    let world = World::start("clear-all").await;
    let (path, _) = voted(&world).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    world
        .ok("DELETE", &format!("{path}/reactions/{YES}"), Value::Null)
        .await;
    let told = live.next("MESSAGE_REACTION_REMOVE_EMOJI").await;
    assert_eq!(told["emoji"], json!({"id": null, "name": "\u{1f44d}"}));
    assert_eq!(counts(&world, &path).await, [down(1)]);

    let all = format!("{path}/reactions");
    world.ok("DELETE", &all, Value::Null).await;
    let told = live.next("MESSAGE_REACTION_REMOVE_ALL").await;
    let place = json!({
        "channel_id": world.general,
        "guild_id": world.guild,
        "message_id": path.rsplit('/').next().unwrap(),
    });
    assert_eq!(told, place);
    assert_eq!(counts(&world, &path).await, []);
    world.ok("DELETE", &all, Value::Null).await;
    assert_eq!(live.until_quiet().await, [] as [String; 0]);
}

/// Taking back one's own needs no right; what others left needs Manage Messages.
#[tokio::test]
async fn only_a_moderator_clears_what_others_left() {
    let world = World::start("clear-rights").await;
    let (path, native) = voted(&world).await;
    let rights = PLAIN & !Permissions::MANAGE_MESSAGES.bits();
    let (plain, _) = make_bot(&world.app, "plain", rights).await;
    let who = world.member_number();
    for what in [String::new(), format!("/{YES}"), format!("/{YES}/{who}")] {
        let path = format!("{path}/reactions{what}");
        let reply = world.call_as(&plain, "DELETE", &path, Value::Null).await;
        assert_eq!(reply.body["code"], 50013, "{path}");
    }
    assert_eq!(counts(&world, &path).await, [up(2), down(1)]);

    // The native route behind it says the same to a person, and hides what they cannot see.
    let at = format!("/messages/{native}/reactions");
    let router = &world.app.router;
    let member = Some(world.app.member.token.as_str());
    let (status, _) = call(router, "DELETE", &at, member, None).await;
    assert_eq!(status.as_u16(), 403);
    super::hidden::hide(&world, &world.general_uuid).await;
    let (status, _) = call(router, "DELETE", &at, member, None).await;
    assert_eq!(status.as_u16(), 404);
}

#[tokio::test]
async fn many_deleted_messages_are_told_once() {
    let world = World::start("bulk-told").await;
    let mut ids = Vec::new();
    for text in ["a", "b", "c"] {
        let said = world.person_says(&world.app.member.token, text).await;
        ids.push(number(said["id"].as_str().unwrap()));
    }
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/channels/{}/messages/bulk-delete", world.general);
    world
        .ok("POST", &path, json!({"messages": &ids[..2]}))
        .await;
    let told = live.next("MESSAGE_DELETE_BULK").await;
    let mut gone: Vec<&str> = told["ids"]
        .as_array()
        .unwrap()
        .iter()
        .map(|id| id.as_str().unwrap())
        .collect();
    gone.sort_unstable();
    assert_eq!(gone, ids[..2]);
    assert_eq!(
        (&told["channel_id"], &told["guild_id"]),
        (&json!(world.general), &json!(world.guild))
    );
    assert_eq!(live.until_quiet().await, [] as [String; 0]);

    let last = format!("/channels/{}/messages/{}", world.general, ids[2]);
    world.ok("DELETE", &last, Value::Null).await;
    assert_eq!(live.next("MESSAGE_DELETE").await["id"], json!(ids[2]));
}
