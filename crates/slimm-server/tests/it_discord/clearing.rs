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

/// Counts copied from Discord name nobody, so taking one person's away leaves them.
#[tokio::test]
async fn counts_copied_from_discord_are_cleared_too() {
    let world = World::start("clear-copied").await;
    let (path, native) = voted(&world).await;
    for (emoji, count) in [("\u{1f44d}", 5), ("\u{1f389}", 7)] {
        let sql = "INSERT INTO imported_reactions (message_id, emoji, count) VALUES (?, ?, ?)";
        sqlx::query(sql)
            .bind(native.parse::<uuid::Uuid>().unwrap())
            .bind(emoji)
            .bind(count)
            .execute(&world.app.pool)
            .await
            .unwrap();
    }
    let party = ("\u{1f389}".to_owned(), 7);
    let shown = counts(&world, &path).await;
    assert!(shown.contains(&up(7)) && shown.contains(&party));
    let one = format!("{path}/reactions/{YES}/{}", world.member_number());
    world.ok("DELETE", &one, Value::Null).await;
    assert!(counts(&world, &path).await.contains(&up(6)));

    let mut live = Live::start(&world, EVERYTHING).await;
    let copied = format!("{path}/reactions/%F0%9F%8E%89");
    world.ok("DELETE", &copied, Value::Null).await;
    live.next("MESSAGE_REACTION_REMOVE_EMOJI").await;
    assert!(!counts(&world, &path).await.contains(&party));
    let all = format!("{path}/reactions");
    world.ok("DELETE", &all, Value::Null).await;
    assert_eq!(counts(&world, &path).await, []);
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

    // Discord has no bulk event for a single message, and a person's client may send one so.
    let said = world.person_says(&world.app.member.token, "d").await;
    let native = said["id"].as_str().unwrap();
    live.next("MESSAGE_CREATE").await;
    let bulk = format!("/channels/{}/messages/bulk-delete", world.general_uuid);
    let body = json!({"message_ids": [native]});
    let admin = &world.app.admin.token;
    world.native(admin, "POST", &bulk, body).await;
    assert_eq!(
        live.next("MESSAGE_DELETE").await["id"],
        json!(number(native))
    );

    let last = format!("/channels/{}/messages/{}", world.general, ids[2]);
    world.ok("DELETE", &last, Value::Null).await;
    assert_eq!(live.next("MESSAGE_DELETE").await["id"], json!(ids[2]));
}

#[tokio::test]
async fn either_spelling_of_an_emoji_clears_it() {
    let world = World::start("clear-spelling").await;
    let sent = world.person_says(&world.app.admin.token, "x").await;
    let native = sent["id"].as_str().unwrap();
    let place = format!("/channels/{}/messages/{}", world.general, number(native));
    let (with, without) = ("%E2%9D%A4%EF%B8%8F", "%E2%9D%A4");
    for (put, take) in [(with, without), (without, with)] {
        let mine = format!("/messages/{native}/reactions/{put}");
        world
            .native(&world.app.member.token, "PUT", &mine, Value::Null)
            .await;
        world
            .ok("DELETE", &format!("{place}/reactions/{take}"), Value::Null)
            .await;
        assert_eq!(counts(&world, &place).await, [], "{take}");
    }
}

#[tokio::test]
async fn a_plain_bot_takes_its_own_reaction_back_by_its_id() {
    let world = World::start("clear-own").await;
    let (path, _) = voted(&world).await;
    let rights = PLAIN & !Permissions::MANAGE_MESSAGES.bits();
    let (plain, plain_id) = make_bot(&world.app, "plain", rights).await;
    let mine = format!("{path}/reactions/{YES}/@me");
    let done = world.call_as(&plain, "PUT", &mine, Value::Null).await;
    assert!(done.status.is_success(), "{}", done.body);
    let by_id = format!("{path}/reactions/{YES}/{}", number(&plain_id));
    let done = world.call_as(&plain, "DELETE", &by_id, Value::Null).await;
    assert_eq!(done.status.as_u16(), 204, "{}", done.body);
    assert_eq!(counts(&world, &path).await, [up(2), down(1)]);
}

#[tokio::test]
async fn nobody_clears_what_the_other_left_in_a_private_conversation() {
    let manager = PLAIN | Permissions::MANAGE_SERVER.bits();
    let world = World::with("clear-private", manager).await;
    let member = world.app.member.token.clone();
    let dm = format!("/dms/{}", world.app.admin.id);
    let dm = world.native(&member, "POST", &dm, json!({})).await;
    let channel = dm["channel_id"].as_str().or(dm["id"].as_str()).unwrap();
    let id = uuid::Uuid::now_v7();
    let at = format!("/channels/{channel}/messages");
    world
        .native(&member, "POST", &at, json!({"id": id, "content": "x"}))
        .await;
    let mine = format!("/messages/{id}/reactions/{YES}");
    world.native(&member, "PUT", &mine, Value::Null).await;
    let at = format!("/messages/{id}/reactions");
    let router = &world.app.router;
    for (who, wanted) in [
        (&world.app.admin.token, 403),
        (&member, 403),
        (&world.bot, 404),
    ] {
        let (status, _) = call(router, "DELETE", &at, Some(who), None).await;
        assert_eq!(status.as_u16(), wanted);
    }
}
