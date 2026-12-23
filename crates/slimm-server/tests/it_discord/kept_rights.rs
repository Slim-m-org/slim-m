// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Manage Webhooks and Manage Threads, which a bot holds because somebody approved them for it.

use serde_json::{Value, json};
use slimm_discord::gateway::intent;
use slimm_discord::permissions::{MANAGE_THREADS, MANAGE_WEBHOOKS};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{Store, ThreadPatch};

use super::channel_edit::at;
use super::hidden::{deny, hide};
use super::interactions::stage_in;
use super::socket::{EVERYTHING, Live};
use super::webhooks::{make, native_webhook};
use super::world::{PLAIN, World, make_bot, number};

const BOTH: u64 = MANAGE_WEBHOOKS | MANAGE_THREADS;

/// What a large role holds that would carry both rights for a person.
pub const LARGE: i64 =
    PLAIN | Permissions::MANAGE_SERVER.bits() | Permissions::MANAGE_CHANNELS.bits();

impl World {
    pub async fn approve(&self, permissions: i64, rights: Value) -> Value {
        let path = format!("/bots/{}/permissions", self.bot_uuid);
        let body = json!({"permissions": permissions, "discord_rights": rights});
        self.native(&self.app.admin.token, "PATCH", &path, body)
            .await
    }

    /// Both rights as the bot's guild list says, and as a library works them out from the roles.
    pub async fn shown(&self) -> u64 {
        let guilds = self.get("/users/@me/guilds").await;
        let said: u64 = guilds[0]["permissions"].as_str().unwrap().parse().unwrap();
        let path = format!("/guilds/{}/members/{}", self.guild, self.bot_id);
        let own = self.get(&path).await["roles"].clone();
        let roles = self.get(&format!("/guilds/{}/roles", self.guild)).await;
        let mine = roles.as_array().unwrap().iter().filter(|role| {
            role["id"] == *self.guild || own.as_array().unwrap().contains(&role["id"])
        });
        let bits = mine.map(|role| role["permissions"].as_str().unwrap().parse::<u64>());
        let worked_out = bits.fold(0, |all, one| all | one.unwrap());
        if worked_out & slimm_discord::permissions::ADMINISTRATOR == 0 {
            assert_eq!(said & BOTH, worked_out & BOTH);
        }
        said & BOTH
    }

    /// A thread somebody else started on their own message, by its number.
    pub async fn members_thread(&self) -> String {
        let member = &self.app.member.token;
        let said = self.person_says(member, "mine").await;
        let id = said["id"].as_str().unwrap();
        let path = format!("/channels/{}/messages/{id}/thread", self.general_uuid);
        self.native(member, "POST", &path, Value::Null).await;
        number(id)
    }

    async fn writes_in(&self, thread: &Value, status: u16) {
        let path = format!("{}/messages", at(thread));
        let said = self.call("POST", &path, json!({"content": "x"})).await;
        assert_eq!(said.status, status, "{}", said.body);
    }

    async fn webhooks_are_refused(&self) {
        let (id, _) = native_webhook(self).await;
        for (method, path, body) in [
            (
                "GET",
                format!("/channels/{}/webhooks", self.general),
                Value::Null,
            ),
            (
                "POST",
                format!("/channels/{}/webhooks", self.general),
                json!({"name": "x"}),
            ),
            (
                "GET",
                format!("/guilds/{}/webhooks", self.guild),
                Value::Null,
            ),
            ("GET", format!("/webhooks/{id}"), Value::Null),
            ("PATCH", format!("/webhooks/{id}"), json!({"name": "x"})),
            ("DELETE", format!("/webhooks/{id}"), Value::Null),
        ] {
            self.refused((method, &path), body, 403, 50013).await;
        }
    }

    async fn threads_are_refused(&self) {
        let theirs = format!("/channels/{}", self.members_thread().await);
        for change in [
            json!({"name": "x"}),
            json!({"archived": true}),
            json!({"locked": true}),
        ] {
            self.refused(("PATCH", &theirs), change, 403, 50013).await;
        }
        self.refused(("DELETE", &theirs), Value::Null, 403, 50013)
            .await;
    }
}

#[tokio::test]
async fn a_bot_with_neither_is_refused() {
    let world = World::start("kept-none").await;
    assert_eq!(world.shown().await, 0);
    world.webhooks_are_refused().await;
    world.threads_are_refused().await;
}

/// They add to what a bot may do and take nothing away.
#[tokio::test]
async fn the_right_that_covers_one_here_is_as_good() {
    let world = World::with("kept-covered", LARGE).await;
    let path = "/bots?include_removed=false";
    let bots = world.native(&world.app.admin.token, "GET", path, Value::Null);
    assert_eq!(bots.await[0]["discord_rights"], json!([]));
    assert_eq!(world.shown().await, BOTH);
    make(&world, "Log").await;
    let theirs = format!("/channels/{}", world.members_thread().await);
    let changed = world.ok("PATCH", &theirs, json!({"locked": true})).await;
    world.writes_in(&changed, 200).await;
    world.ok("DELETE", &theirs, Value::Null).await;
    // Only threads are looked at channel by channel.
    deny(&world, &world.general_uuid, Permissions::MANAGE_CHANNELS).await;
    make(&world, "Second").await;
}

#[tokio::test]
async fn an_administrator_holds_both_as_on_discord() {
    let world = World::start("kept-admin").await;
    sqlx::query("UPDATE roles SET permissions = ? WHERE managed_bot_id IS NOT NULL")
        .bind(Permissions::ADMINISTRATOR.bits())
        .execute(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(world.shown().await, BOTH);
    make(&world, "Log").await;
    let theirs = format!("/channels/{}", world.members_thread().await);
    world.ok("DELETE", &theirs, Value::Null).await;
}

#[tokio::test]
async fn a_bot_approved_for_webhooks_manages_them_where_it_sees() {
    let world = World::start("kept-hooks").await;
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    assert_eq!(world.shown().await, MANAGE_WEBHOOKS);
    let (theirs, token) = native_webhook(&world).await;
    let own = make(&world, "Log").await;
    assert!(own["token"].is_string());

    let path = format!("/channels/{}/webhooks", world.general);
    let all = world.get(&path).await;
    assert_eq!(all.as_array().unwrap().len(), 2);
    assert!(!all.to_string().contains(&token), "{all}");
    let path = format!("/webhooks/{theirs}");
    let one = world.ok("PATCH", &path, json!({"name": "New"})).await;
    assert_eq!(one["name"], "New");
    assert!(
        one.get("token").is_none() && one.get("url").is_none(),
        "{one}"
    );
    world.ok("DELETE", &path, Value::Null).await;

    let staff = world.app.create_channel("staff").await;
    let body = json!({"channel_id": staff, "label": "secret"});
    let admin = &world.app.admin.token;
    world.native(admin, "POST", "/webhooks", body).await;
    hide(&world, &staff).await;
    let path = format!("/guilds/{}/webhooks", world.guild);
    assert_eq!(world.get(&path).await, json!([own]));
    let path = format!("/channels/{}/webhooks", number(&staff));
    world
        .refused(("POST", &path), json!({"name": "x"}), 403, 50001)
        .await;
    world.threads_are_refused().await;
}

/// The app's own API knows nothing of these rights, whoever asks.
#[tokio::test]
async fn the_rights_count_for_nothing_natively() {
    let world = World::start("kept-native").await;
    let both = json!(["manage_webhooks", "manage_threads"]);
    world.approve(PLAIN, both).await;
    let thread = world.members_thread().await;
    let thread = world.native_thread(&json!({"id": thread})).await;
    let hook = json!({"channel_id": world.general_uuid, "label": "x"});
    for (method, path, body) in [
        ("GET", "/webhooks".to_owned(), None),
        ("POST", "/webhooks".to_owned(), Some(hook)),
        (
            "PUT",
            format!("/channels/{thread}/thread-lock"),
            Some(json!({"locked": true})),
        ),
        ("DELETE", format!("/channels/{thread}"), None),
    ] {
        let (status, said) = world.app.call(method, &path, &world.bot, body).await;
        assert_eq!(status, 403, "{method} {path} {said}");
    }
}

#[tokio::test]
async fn a_bot_approved_for_threads_manages_the_public_ones() {
    let world = World::start("kept-threads").await;
    world.approve(PLAIN, json!(["manage_threads"])).await;
    assert_eq!(world.shown().await, MANAGE_THREADS);
    let theirs = format!("/channels/{}", world.members_thread().await);
    let change = json!({"name": "Solved", "locked": true});
    let changed = world.ok("PATCH", &theirs, change).await;
    assert_eq!(changed["name"], "Solved");
    assert_eq!(changed["thread_metadata"]["locked"], true);
    assert_eq!(world.member_writes_in(&changed).await, 403);
    world.writes_in(&changed, 200).await;
    // Taking somebody out is part of it.
    let member = format!("{}/thread-members", at(&changed));
    let theirs_in = format!("{member}/{}", world.member_number());
    world.ok("DELETE", &theirs_in, Value::Null).await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let path = format!("{}/messages", at(&changed));
    let said = world.call_as(&other, "POST", &path, json!({"content": "x"}));
    assert_eq!(said.await.status, 403);
    let put_away = json!({"archived": true});
    let changed = world.ok("PATCH", &theirs, put_away).await;
    assert_eq!(changed["thread_metadata"]["archived"], true);
    world.ok("DELETE", &theirs, Value::Null).await;
    world
        .refused(("GET", &theirs), Value::Null, 404, 10003)
        .await;
    // A channel is no thread, and webhooks are another right.
    let general = format!("/channels/{}", world.general);
    world
        .refused(("DELETE", &general), Value::Null, 403, 50013)
        .await;
    world.webhooks_are_refused().await;
}

#[tokio::test]
async fn a_channel_that_denies_manage_channels_denies_its_threads() {
    let world = World::start("kept-denied").await;
    world.approve(PLAIN, json!(["manage_threads"])).await;
    deny(&world, &world.general_uuid, Permissions::MANAGE_CHANNELS).await;
    world.threads_are_refused().await;
    // A library works out the same from the overwrite.
    let channel = world.get(&format!("/channels/{}", world.general)).await;
    let rows = channel["permission_overwrites"].as_array().unwrap();
    let row = rows.iter().find(|row| row["id"] == *world.guild).unwrap();
    let denied: u64 = row["deny"].as_str().unwrap().parse().unwrap();
    assert_eq!(denied & MANAGE_THREADS, MANAGE_THREADS);
}

#[tokio::test]
async fn a_private_thread_stays_out_of_sight_of_a_bot_that_manages_threads() {
    let world = World::start("kept-private").await;
    world.approve(PLAIN, json!(["manage_threads"])).await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let path = format!("/channels/{}/threads", world.general);
    let body = json!({"name": "secret", "type": 12});
    let made = world.call_as(&other, "POST", &path, body).await.body;
    for (method, body) in [
        ("GET", Value::Null),
        ("PATCH", json!({"locked": true})),
        ("DELETE", Value::Null),
    ] {
        world.refused((method, &at(&made)), body, 403, 50001).await;
    }
    // Let in, it is a member like any other.
    let member = format!("{}/thread-members/{}", at(&made), world.bot_id);
    let let_in = world.call_as(&other, "PUT", &member, Value::Null).await;
    assert_eq!(let_in.status, 204);
    world.get(&at(&made)).await;
    let lock = json!({"locked": true});
    world.refused(("PATCH", &at(&made)), lock, 403, 50013).await;
    let admin = &world.app.admin.token;
    let all = world.native(admin, "GET", "/channels", Value::Null).await;
    let all = all.as_array().unwrap();
    let native = all.iter().find(|one| one["name"] == "secret").unwrap();
    let path = format!("/channels/{}/thread-lock", native["id"].as_str().unwrap());
    let shut = json!({"locked": true});
    world.native(admin, "PUT", &path, shut).await;
    world.writes_in(&made, 403).await;
}

/// A private thread of the owner's that this bot is let into.
async fn private_with(world: &World, bot: UserId) -> ChannelId {
    let id = uuid::Uuid::now_v7().to_string();
    let admin = &world.app.admin.token;
    let path = format!("/channels/{}/private-threads", world.general_uuid);
    let new = json!({"id": id, "name": "Ticket"});
    world.native(admin, "POST", &path, new).await;
    let path = format!("/channels/{id}/thread-members/{bot}");
    world.native(admin, "PUT", &path, json!({})).await;
    ChannelId(id.parse().unwrap())
}

async fn lock(store: &Store, thread: ChannelId) {
    let shut = ThreadPatch {
        locked: Some(true),
        ..ThreadPatch::default()
    };
    let turn = store.turn().await.unwrap();
    let shut = store.edit_thread(turn, thread, shut).await;
    assert_eq!(shut.unwrap(), Ok(true));
}

/// One bot after the other, by each way the store works out rights.
#[tokio::test]
async fn every_way_to_ask_agrees_who_writes_in_a_locked_thread() {
    let world = World::start("kept-agree").await;
    let plain = make_bot(&world.app, "plain", PLAIN).await.1;
    let thread = json!({"id": world.members_thread().await});
    let thread = ChannelId(world.native_thread(&thread).await.parse().unwrap());
    let store = &world.app.store;
    lock(store, thread).await;
    let ids = [
        world.bot_uuid.clone(),
        plain,
        world.app.member.id.to_string(),
    ];
    let ids = ids.map(|id| UserId(id.parse().unwrap()));
    let writers = async || {
        let send = Permissions::SEND_MESSAGES;
        let by_many = store.holders_among(thread, &ids, send).await.unwrap();
        for id in ids {
            let one = store.permissions_in_channel(id, thread).await.unwrap();
            let many = store.permissions_in_channels(id, &[thread]).await.unwrap();
            assert_eq!(one, many[&thread]);
            assert_eq!(one.contains(send), by_many.contains(&id));
        }
        by_many
    };
    assert_eq!(writers().await, []);
    world.approve(PLAIN, json!(["manage_threads"])).await;
    assert_eq!(writers().await, [ids[0]]);
    // A private one stays shut for the approved bot, also as its member.
    let secret = private_with(&world, ids[0]).await;
    lock(store, secret).await;
    let send = Permissions::SEND_MESSAGES;
    let by_many = store.holders_among(secret, &ids, send).await.unwrap();
    assert_eq!(by_many, []);
    let many = store.permissions_in_channels(ids[0], &[secret]).await;
    let held = many.unwrap()[&secret];
    assert!(held.contains(Permissions::VIEW_CHANNEL) && !held.contains(send));
    deny(&world, &world.general_uuid, Permissions::MANAGE_CHANNELS).await;
    assert_eq!(writers().await, []);
}

#[tokio::test]
async fn a_new_token_keeps_them_and_a_bot_put_out_loses_them() {
    let world = World::start("kept-life").await;
    let admin = world.app.admin.token.clone();
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    let bot = format!("/bots/{}", world.bot_uuid);
    let token = format!("{bot}/token");
    let again = world.native(&admin, "POST", &token, Value::Null).await;
    assert_eq!(again["bot"]["discord_rights"], json!(["manage_webhooks"]));
    // An app that does not know them leaves them alone.
    let path = format!("{bot}/permissions");
    let plain = json!({"permissions": PLAIN});
    let done = world.native(&admin, "PATCH", &path, plain).await;
    assert_eq!(done["discord_rights"], json!(["manage_webhooks"]));

    let off = format!("{bot}/revoke");
    world.native(&admin, "POST", &off, Value::Null).await;
    let again = world.native(&admin, "POST", &token, Value::Null).await;
    assert_eq!(again["bot"]["discord_rights"], json!([]));

    world.approve(PLAIN, json!(["manage_threads"])).await;
    let out = format!("/members/{}/removal", world.bot_uuid);
    world.native(&admin, "PUT", &out, json!({})).await;
    // Let in again, it has its old token and none of these.
    world.native(&admin, "DELETE", &out, Value::Null).await;
    let bots = world.native(&admin, "GET", "/bots", Value::Null).await;
    let mut bots = bots.as_array().unwrap().iter();
    let own = bots.find(|one| one["user_id"] == *world.bot_uuid).unwrap();
    assert!(own["token_name"].is_string(), "{own}");
    assert_eq!(own["discord_rights"], json!([]));
}

#[tokio::test]
async fn a_bot_without_a_role_of_its_own_still_shows_them() {
    let world = World::start("kept-bare").await;
    world
        .approve(0, json!(["manage_webhooks", "manage_threads"]))
        .await;
    assert_eq!(world.shown().await, BOTH);
    // Then the role that all bots share is the one that changes for whoever is connected.
    let mut live = Live::start(&world, EVERYTHING).await;
    world.approve(0, json!(["manage_threads"])).await;
    let told = live.next("GUILD_ROLE_UPDATE").await;
    let bits: u64 = told["role"]["permissions"]
        .as_str()
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(bits & BOTH, MANAGE_THREADS);
}

#[tokio::test]
async fn a_command_says_that_the_bot_holds_them() {
    let world = World::start("kept-command").await;
    world.approve(PLAIN, json!(["manage_threads"])).await;
    let command = json!({"name": "close", "description": "Closes a ticket"});
    let mut stage = stage_in(world, command).await;
    let run = stage.run(json!([]), None).await;
    let ours: u64 = run["app_permissions"].as_str().unwrap().parse().unwrap();
    assert_eq!(ours & BOTH, MANAGE_THREADS);
}

#[tokio::test]
async fn only_a_bot_that_manages_webhooks_hears_of_them() {
    let world = World::start("kept-live").await;
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    let all = EVERYTHING | intent::GUILD_WEBHOOKS;
    let mut live = Live::start(&world, all).await;
    make(&world, "Log").await;
    live.next("WEBHOOKS_UPDATE").await;
    let staff = world.app.create_channel("staff").await;
    hide(&world, &staff).await;
    live.until_quiet().await;
    let body = json!({"channel_id": staff, "label": "secret"});
    let admin = &world.app.admin.token;
    world.native(admin, "POST", "/webhooks", body).await;
    let heard = live.until_quiet().await;
    assert!(!heard.contains(&"WEBHOOKS_UPDATE".to_owned()), "{heard:?}");
    world.approve(PLAIN, json!([])).await;
    native_webhook(&world).await;
    let heard = live.until_quiet().await;
    assert!(!heard.contains(&"WEBHOOKS_UPDATE".to_owned()), "{heard:?}");
}
