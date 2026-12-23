// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making, changing, moving and deleting channels and categories.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

/// What a ticket bot is invited with.
pub const KEEPER: i64 =
    PLAIN | Permissions::MANAGE_CHANNELS.bits() | Permissions::MANAGE_ROLES.bits();

impl World {
    pub fn channels(&self) -> String {
        format!("/guilds/{}/channels", self.guild)
    }

    /// The path of the everyone role.
    async fn everyone(&self) -> String {
        let roles = self.native(&self.app.admin.token, "GET", "/roles", Value::Null);
        let roles = roles.await;
        let mut roles = roles.as_array().unwrap().iter();
        let everyone = roles.find(|role| role["is_everyone"] == true).unwrap();
        everyone["id"].as_str().unwrap().to_owned()
    }

    /// A bot whose own role says nothing holds these by the everyone role, which a channel
    /// can take away again.
    pub async fn give_everyone(&self, permissions: i64) {
        let path = format!("/roles/{}", self.everyone().await);
        let body = json!({"permissions": permissions});
        self.native(&self.app.admin.token, "PATCH", &path, body)
            .await;
    }

    /// Undoes [`hide`].
    pub async fn unhide(&self, channel: &str) {
        let everyone = self.everyone().await;
        let path = format!("/channels/{channel}/overwrites/role/{everyone}");
        self.native(&self.app.admin.token, "DELETE", &path, Value::Null)
            .await;
    }

    pub async fn make_channel(&self, body: Value) -> Value {
        self.ok("POST", &self.channels(), body).await
    }
}

pub fn at(channel: &Value) -> String {
    format!("/channels/{}", channel["id"].as_str().unwrap())
}

/// The names in one category, in their order.
pub async fn order(world: &World, parent: &Value) -> Vec<String> {
    let listed = world.get(&world.channels()).await;
    let mut inside: Vec<&Value> = listed.as_array().unwrap().iter().collect();
    inside.retain(|one| one["parent_id"] == *parent && one["type"] != 4);
    inside.sort_by_key(|one| one["position"].as_i64());
    let names = inside.iter().map(|one| one["name"].as_str().unwrap());
    names.map(str::to_owned).collect()
}

#[tokio::test]
async fn a_channel_is_made_as_discord_makes_it() {
    let world = World::with("channel-make", KEEPER).await;
    let category = world
        .make_channel(json!({"name": "Support Tickets", "type": 4}))
        .await;
    assert_eq!(
        (&category["name"], &category["type"]),
        (&json!("Support Tickets"), &json!(4))
    );
    // Nothing is in it yet, and the bot that made it still sees it.
    assert_eq!(world.get(&at(&category)).await["id"], category["id"]);

    let topic = "User ID: 5\nGuild ID: 6";
    let asked = json!({
        "name": "Ticket 0001", "topic": topic, "nsfw": true, "rate_limit_per_user": 5.7,
        "parent_id": category["id"], "bitrate": 96000, "default_auto_archive_duration": 60,
    });
    let text = world.make_channel(asked).await;
    assert_eq!(text["name"], "ticket-0001");
    assert_eq!(text["topic"], topic);
    assert_eq!(
        (&text["nsfw"], &text["rate_limit_per_user"]),
        (&json!(true), &json!(5))
    );
    assert_eq!(
        (&text["type"], &text["parent_id"]),
        (&json!(0), &category["id"])
    );
    assert_eq!(world.get(&at(&text)).await["topic"], topic);

    let asked = json!({"name": "Join  to Create", "type": 2, "user_limit": 4, "position": 0});
    let voice = world.make_channel(asked).await;
    assert_eq!(
        (&voice["name"], &voice["type"]),
        (&json!("Join to Create"), &json!(2))
    );
    assert_eq!(voice["user_limit"], 4);
}

#[tokio::test]
async fn what_cannot_be_made_is_refused_with_the_field() {
    let world = World::with("channel-refuse", KEEPER).await;
    let path = world.channels();
    for (field, asked) in [
        ("name", json!({})),
        ("name", json!({"name": ""})),
        ("name", json!({"name": "\u{200B}"})),
        ("name", json!({"name": "x".repeat(101)})),
        ("type", json!({"name": "x", "type": 13})),
        ("topic", json!({"name": "x", "topic": "x".repeat(1025)})),
        (
            "rate_limit_per_user",
            json!({"name": "x", "rate_limit_per_user": 21601}),
        ),
        (
            "user_limit",
            json!({"name": "x", "type": 2, "user_limit": -1}),
        ),
        (
            "parent_id",
            json!({"name": "x", "parent_id": world.general}),
        ),
    ] {
        let said = world.refused(("POST", &path), asked, 400, 50035).await;
        assert!(
            said["errors"][field]["_errors"][0].is_object(),
            "{field}: {said}"
        );
    }
    let other = "/guilds/175928847299117063/channels";
    world
        .refused(("POST", other), json!({"name": "x"}), 404, 10004)
        .await;
}

#[tokio::test]
async fn a_bot_without_the_right_changes_no_channel() {
    let world = World::with("channel-no-right", PLAIN).await;
    let general = format!("/channels/{}", world.general);
    let mut asked = vec![
        ("POST", world.channels(), json!({"name": "x"})),
        ("POST", world.channels(), json!({"name": "x", "type": 4})),
        (
            "PATCH",
            world.channels(),
            json!([{"id": world.general, "position": 3}]),
        ),
        ("DELETE", general.clone(), Value::Null),
    ];
    for change in [
        json!({"name": "x"}),
        json!({"topic": "a\nb"}),
        json!({"nsfw": true}),
        json!({"position": 9}),
        json!({"permission_overwrites": []}),
        // Left out here, so no native route is asked.
        json!({"bitrate": 64000}),
    ] {
        asked.push(("PATCH", general.clone(), change));
    }
    let overwrite = format!("{general}/permissions/{}", world.guild);
    asked.push(("PUT", overwrite.clone(), json!({"type": 0, "deny": "1024"})));
    asked.push(("DELETE", overwrite, Value::Null));
    let before = world.get(&general).await;
    for (method, path, body) in asked {
        world.refused((method, &path), body, 403, 50013).await;
    }
    assert_eq!(world.get(&general).await, before);
}

#[tokio::test]
async fn a_hidden_channel_is_changed_by_no_bot() {
    let world = World::with("channel-hidden", 0).await;
    // The right is there, the sight of the one channel is not.
    world.give_everyone(KEEPER).await;
    let staff = world.app.create_channel("staff").await;
    hide(&world, &staff).await;
    let hidden = number(&staff);
    for id in [hidden.as_str(), "175928847299117063"] {
        let path = format!("/channels/{id}");
        let overwrite = format!("{path}/permissions/{}", world.guild);
        let bulk = json!([{"id": id, "position": 0}]);
        for (method, path, body) in [
            ("PATCH", path.clone(), json!({"name": "x"})),
            ("DELETE", path, Value::Null),
            (
                "PUT",
                overwrite.clone(),
                json!({"type": 0, "allow": "1024"}),
            ),
            ("DELETE", overwrite, Value::Null),
            ("PATCH", world.channels(), bulk),
        ] {
            world.refused((method, &path), body, 403, 50001).await;
        }
        let inside = json!({"name": "x", "parent_id": id});
        world
            .refused(("POST", &world.channels()), inside, 400, 50035)
            .await;
    }
}

#[tokio::test]
async fn a_channel_is_changed_in_part() {
    let world = World::with("channel-change", KEEPER).await;
    let made = world
        .make_channel(json!({"name": "log", "topic": "one\ntwo", "nsfw": true}))
        .await;
    let path = at(&made);
    let change = json!({"name": "New Log", "bitrate": 9, "available_tags": []});
    let changed = world.ok("PATCH", &path, change).await;
    assert_eq!(
        (&changed["name"], &changed["topic"]),
        (&json!("new-log"), &json!("one\ntwo"))
    );
    let changed = world
        .ok("PATCH", &path, json!({"nsfw": false, "topic": null}))
        .await;
    assert_eq!(
        (&changed["nsfw"], &changed["topic"]),
        (&json!(false), &Value::Null)
    );
    let changed = world
        .ok("PATCH", &path, json!({"topic": "a\nb", "type": 0}))
        .await;
    assert_eq!(changed["topic"], "a\nb");
    // Somebody changes it natively, and the bot is not told its own old text.
    let native = format!("/channels/{}", world.native_of(&made).await);
    let admin = &world.app.admin.token;
    world
        .native(admin, "PATCH", &native, json!({"topic": "theirs"}))
        .await;
    assert_eq!(world.get(&path).await["topic"], "theirs");
    let kind = json!({"type": 5});
    world.refused(("PATCH", &path), kind, 400, 50035).await;
}

impl World {
    /// The native id of a channel the owner is listed, by its name.
    pub async fn native_of(&self, channel: &Value) -> String {
        let id = channel["id"].as_str().unwrap();
        let admin = &self.app.admin.token;
        let all = self.native(admin, "GET", "/channels", Value::Null).await;
        let mut all = all.as_array().unwrap().iter();
        let found = all.find(|one| number(one["id"].as_str().unwrap()) == id);
        found.expect("a channel")["id"].as_str().unwrap().to_owned()
    }
}

#[tokio::test]
async fn channels_take_the_places_they_are_given() {
    let world = World::with("channel-order", KEEPER).await;
    let category = world.make_channel(json!({"name": "c", "type": 4})).await;
    let mut made = Vec::new();
    for (name, kind) in [("a", 0), ("V", 2), ("b", 0), ("d", 0)] {
        let asked = json!({"name": name, "type": kind, "parent_id": category["id"]});
        made.push(world.make_channel(asked).await["id"].clone());
    }
    let parent = &category["id"];
    assert_eq!(order(&world, parent).await, ["a", "V", "b", "d"]);
    // What discord.js sends for `setPosition(0)`: every channel of the kind.
    let all = json!([{"id": made[3], "position": 0}, {"id": made[0], "position": 1},
        {"id": made[2], "position": 2}]);
    let done = world.call("PATCH", &world.channels(), all).await;
    assert_eq!(done.status, 204, "{}", done.body);
    assert_eq!(order(&world, parent).await, ["d", "V", "a", "b"]);
    let up = json!({"position": 0});
    world
        .ok(
            "PATCH",
            &format!("/channels/{}", made[2].as_str().unwrap()),
            up,
        )
        .await;
    assert_eq!(order(&world, parent).await, ["b", "V", "d", "a"]);

    // Out of the category and into another, taking over who may see it.
    let shut = json!([{"id": world.guild, "type": 0, "deny": "1024"},
        {"id": world.bot_id, "type": 1, "allow": "1024"}]);
    let closed = json!({"name": "closed", "type": 4, "permission_overwrites": shut});
    let closed = world.make_channel(closed).await;
    let into = json!({"parent_id": closed["id"], "lock_permissions": true});
    let moved = world
        .ok(
            "PATCH",
            &format!("/channels/{}", made[0].as_str().unwrap()),
            into,
        )
        .await;
    assert_eq!(moved["parent_id"], closed["id"]);
    assert_eq!(
        moved["permission_overwrites"],
        closed["permission_overwrites"]
    );
    let out = json!({"parent_id": null});
    let moved = world
        .ok(
            "PATCH",
            &format!("/channels/{}", made[0].as_str().unwrap()),
            out,
        )
        .await;
    assert_eq!(moved["parent_id"], Value::Null);
}

#[tokio::test]
async fn categories_change_places_and_leave_their_channels_behind() {
    let world = World::with("category-order", KEEPER).await;
    let mut made = Vec::new();
    for name in ["one", "two", "three"] {
        made.push(world.make_channel(json!({"name": name, "type": 4})).await);
    }
    let moved = world
        .ok(
            "PATCH",
            &at(&made[2]),
            json!({"position": 0, "name": "First"}),
        )
        .await;
    assert_eq!(
        (&moved["name"], &moved["position"]),
        (&json!("First"), &json!(0))
    );
    let inside = json!({"name": "in", "parent_id": made[2]["id"]});
    let inside = world.make_channel(inside).await;
    assert_eq!(
        world.ok("DELETE", &at(&made[2]), Value::Null).await["name"],
        "First"
    );
    assert_eq!(world.get(&at(&inside)).await["parent_id"], Value::Null);
}

#[tokio::test]
async fn a_deleted_channel_is_given_back_once_and_the_last_one_stays() {
    let world = World::with("channel-delete", KEEPER).await;
    let made = world.make_channel(json!({"name": "gone"})).await;
    assert_eq!(
        world.ok("DELETE", &at(&made), Value::Null).await["name"],
        "gone"
    );
    world
        .refused(("DELETE", &at(&made)), Value::Null, 404, 10003)
        .await;
    let rest = world.get(&world.channels()).await;
    let rest = rest.as_array().unwrap();
    let mut answer = Value::Null;
    for one in rest {
        answer = world.call("DELETE", &at(one), Value::Null).await.body;
    }
    assert_eq!(answer["code"], 50074, "{answer}");
}

#[tokio::test]
async fn channels_come_and_go_live() {
    let world = World::with("channel-live", KEEPER).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let category = world
        .make_channel(json!({"name": "Tickets", "type": 4}))
        .await;
    assert_eq!(live.next("CHANNEL_CREATE").await["id"], category["id"]);
    let asked = json!({"name": "t", "topic": "a\nb", "parent_id": category["id"]});
    let made = world.make_channel(asked).await;
    let told = live.next("CHANNEL_CREATE").await;
    assert_eq!((&told["id"], &told["topic"]), (&made["id"], &json!("a\nb")));
    // A change slim-m itself has no place for is told as well.
    world.ok("PATCH", &at(&made), json!({"nsfw": true})).await;
    assert_eq!(live.next("CHANNEL_UPDATE").await["nsfw"], true);
    world
        .ok("PATCH", &at(&made), json!({"topic": "a\nc"}))
        .await;
    assert_eq!(live.next("CHANNEL_UPDATE").await["topic"], "a\nc");
    let deny = json!({"type": 0, "deny": "2048"});
    let path = format!("{}/permissions/{}", at(&category), world.guild);
    assert_eq!(world.call("PUT", &path, deny).await.status, 204);
    let told = live.next("CHANNEL_UPDATE").await;
    let deny = told["permission_overwrites"][0]["deny"].as_str().unwrap();
    assert_eq!(deny.parse::<u64>().unwrap() & 2048, 2048);
    world.ok("DELETE", &at(&made), Value::Null).await;
    assert_eq!(live.next("CHANNEL_DELETE").await["id"], made["id"]);
    world.ok("DELETE", &at(&category), Value::Null).await;
    assert_eq!(live.next("CHANNEL_DELETE").await["id"], category["id"]);
}

#[tokio::test]
async fn a_list_of_places_is_bounded_and_read_only_for_a_manager() {
    let world = World::with("order-bounds", KEEPER).await;
    let channels = world.channels();
    let one = |n: usize| json!({"id": n.to_string(), "position": 0});
    let twice = json!([{"id": world.general}, {"id": world.general, "position": 0}]);
    world.refused(("PATCH", &channels), twice, 400, 50035).await;
    let long: Value = (1..=1001).map(one).collect();
    world.refused(("PATCH", &channels), long, 400, 50035).await;
    let unknown = json!([one(1)]);
    world
        .refused(("PATCH", &channels), unknown.clone(), 403, 50001)
        .await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let asked = world.call_as(&other, "PATCH", &channels, unknown).await;
    assert_eq!(asked.body["code"], 50013, "not even whether it is there");
}

/// Some libraries read these without asking whether they are there.
#[tokio::test]
async fn what_is_not_set_is_named_the_way_discord_names_it() {
    let world = World::with("channel-keys", KEEPER).await;
    let text = world.make_channel(json!({"name": "a"})).await;
    let voice = world.make_channel(json!({"name": "b", "type": 2})).await;
    let category = world.make_channel(json!({"name": "c", "type": 4})).await;
    let has = |one: &Value, key: &str| one.as_object().unwrap().get(key).cloned();
    let shown = [&text, &voice, &category]
        .map(|one| ["topic", "nsfw", "rtc_region"].map(|key| has(one, key)));
    let (null, no) = (Some(Value::Null), Some(json!(false)));
    assert_eq!(shown[0], [null.clone(), no.clone(), None]);
    assert_eq!(shown[1], [None, no, null]);
    assert_eq!(shown[2], [None, None, None]);
}
