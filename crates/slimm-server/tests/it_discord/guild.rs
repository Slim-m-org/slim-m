// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading the server, its people and the bot itself.

use serde_json::{Value, json};
use uuid::Uuid;

use super::support::app::call;
use super::world::{World, number};

#[tokio::test]
async fn the_server_reads_as_a_guild_that_belongs_to_its_owner() {
    let world = World::start("guild").await;
    let guild = world
        .get(&format!("/guilds/{}?with_counts=true", world.guild))
        .await;
    assert_eq!(guild["owner_id"], number(&world.app.admin.id.to_string()));
    assert_ne!(guild["owner_id"], world.bot_id);
    let mut roles = guild["roles"].as_array().unwrap().iter();
    let everyone = roles.find(|role| role["id"] == world.guild).unwrap();
    assert_eq!(everyone["name"], "@everyone");

    let channels = world
        .get(&format!("/guilds/{}/channels", world.guild))
        .await;
    let listed = channels.as_array().unwrap();
    assert!(
        listed
            .iter()
            .any(|one| one["id"] == world.general && one["name"] == "general")
    );
    let one = world.get(&format!("/channels/{}", world.general)).await;
    assert_eq!(one["guild_id"], world.guild);
    world.get(&format!("/guilds/{}/roles", world.guild)).await;
    world
        .get(&format!("/guilds/{0}/roles/{0}", world.guild))
        .await;
    let role = world.app.create_role("Fans", 0).await;
    let counts = world
        .get(&format!("/guilds/{}/roles/member-counts", world.guild))
        .await;
    assert_eq!(counts[number(&role)], 0);
    world.get(&format!("/guilds/{}/emojis", world.guild)).await;
    world
        .get(&format!("/guilds/{}/threads/active", world.guild))
        .await;
}

#[tokio::test]
async fn people_are_listed_found_and_looked_up() {
    let world = World::start("people").await;
    let base = format!("/guilds/{}/members", world.guild);
    let mut seen = Vec::new();
    let mut after = "0".to_owned();
    loop {
        let page = world.get(&format!("{base}?limit=1&after={after}")).await;
        let Some(one) = page.get(0) else { break };
        after = one["user"]["id"].as_str().unwrap().to_owned();
        seen.push(after.clone());
    }
    assert_eq!(seen.len(), 3);
    let found = world
        .get(&format!("{base}/search?query=memb&limit=5"))
        .await;
    assert_eq!(found[0]["user"]["id"], world.member_number());
    let one = world
        .get(&format!("{base}/{}", world.member_number()))
        .await;
    assert_eq!(one["user"]["username"], "member");
    let user = world
        .get(&format!("/users/{}", world.member_number()))
        .await;
    assert_eq!(user["id"], world.member_number());
    world
        .refused(("GET", &format!("{base}/123")), Value::Null, 404, 10013)
        .await;
}

#[tokio::test]
async fn the_bot_knows_itself_and_its_application() {
    let world = World::start("self").await;
    let own = world.get("/users/@me").await;
    assert_eq!(
        (&own["id"], &own["bot"]),
        (&json!(world.bot_id), &json!(true))
    );
    let app = world.get("/applications/@me").await;
    assert_eq!(app["id"], world.bot_id);
    let gateway = world.get("/gateway/bot").await;
    assert_eq!(gateway["shards"], 1);
}

pub const PICTURE: &str = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

#[tokio::test]
async fn a_bot_changes_its_name_and_picture() {
    let world = World::start("rename").await;
    let change = json!({"username": "Dice Goblin", "avatar": PICTURE, "banner": PICTURE});
    let own = world.ok("PATCH", "/users/@me", change).await;
    assert_eq!(own["username"], "Dice Goblin");
    for (kind, field) in [("avatars", "avatar"), ("banners", "banner")] {
        let hash = own[field].as_str().unwrap();
        let picture = |hash: &str| format!("/cdn/{kind}/{}/{hash}.png", world.bot_id);
        let router = &world.app.router;
        let (status, _) = call(router, "GET", &picture(hash), None, None).await;
        assert_eq!(status.as_u16(), 200, "{field}");
        let guess = picture(&"0".repeat(hash.len()));
        let (status, _) = call(router, "GET", &guess, None, None).await;
        assert_eq!(status.as_u16(), 404, "{field}");
    }
    let seen = world
        .member_reads(&format!("/users/{}", world.bot_uuid))
        .await;
    assert_eq!(seen["display_name"], "Dice Goblin");
    let own = world
        .ok("PATCH", "/users/@me", json!({"avatar": null}))
        .await;
    assert_eq!(
        (&own["username"], &own["avatar"]),
        (&json!("Dice Goblin"), &Value::Null)
    );
    assert!(own["banner"].is_string(), "the other picture stays");
    let wrong = json!({"avatar": PICTURE, "banner": "data:text/plain,x"});
    let refused = ("PATCH", "/users/@me");
    world.refused(refused, wrong, 400, 50035).await;
    let own = world.get("/users/@me").await;
    assert_eq!(own["avatar"], Value::Null, "nothing of it was taken");
    let own = world
        .ok("PATCH", "/users/@me", json!({"banner": null}))
        .await;
    assert_eq!(own["banner"], Value::Null);
    world
        .refused(
            ("PATCH", "/users/@me"),
            json!({"username": "x"}),
            400,
            50035,
        )
        .await;
}

#[tokio::test]
async fn a_private_conversation_opens_once_and_carries_messages() {
    let world = World::start("dm").await;
    let to = json!({"recipient_id": world.member_number()});
    let first = world.ok("POST", "/users/@me/channels", to.clone()).await;
    // Old libraries write a number there, and Discord does not look at whose it is.
    let own = format!("/users/{}/channels", world.bot_id);
    assert_eq!(world.ok("POST", &own, to.clone()).await["id"], first["id"]);
    assert_eq!(world.get(&own).await, json!([]));
    let again = world.ok("POST", "/users/@me/channels", to).await;
    assert_eq!((&first["type"], &first["id"]), (&json!(1), &again["id"]));
    let path = format!("/channels/{}/messages", first["id"].as_str().unwrap());
    let sent = world.ok("POST", &path, json!({"content": "psst"})).await;
    assert!(sent.get("guild_id").is_none());
}

#[tokio::test]
async fn rights_are_added_up_for_a_member_and_a_role() {
    let world = World::start("rights").await;
    let rights = |of: Value| of["permissions"].as_str().unwrap().parse::<u64>().unwrap();
    let base = format!("/guilds/{}/permissions", world.guild);
    let roles = world.get(&format!("/guilds/{}/roles", world.guild)).await;
    let everyone = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|role| role["id"] == json!(world.guild))
        .unwrap();
    let path = format!("{base}/role/{}", world.guild);
    let of_everyone = rights(world.get(&path).await);
    assert_eq!(of_everyone, rights(everyone.clone()));

    let made = world
        .native(
            &world.app.admin.token,
            "POST",
            "/roles",
            json!({"id": Uuid::now_v7(), "name": "Bans", "permissions": 1 << 7}),
        )
        .await;
    let role = number(made["id"].as_str().unwrap());
    let of_role = rights(world.get(&format!("{base}/role/{role}")).await);
    assert_eq!(of_role, of_everyone | 1 << 2);

    let member = format!("{base}/member/{}", world.member_number());
    assert_eq!(rights(world.get(&member).await), of_everyone);
    let guild = world.get(&format!("/guilds/{}", world.guild)).await;
    let owner = guild["owner_id"].as_str().unwrap();
    let owner = rights(world.get(&format!("{base}/member/{owner}")).await);
    assert_eq!(
        owner & 1 << 3,
        1 << 3,
        "whoever administers holds everything"
    );
    assert_eq!(owner & of_everyone, of_everyone);
    world
        .refused(("GET", &format!("{base}/role/1")), Value::Null, 404, 10011)
        .await;

    let preview = world.get(&format!("/guilds/{}/preview", world.guild)).await;
    assert_eq!(preview["name"], guild["name"]);
}
