// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads, which only some are let into.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::channel_edit::{KEEPER, at};
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

impl World {
    pub async fn private_thread(&self, name: &str) -> Value {
        let path = format!("/channels/{}/threads", self.general);
        let asked = json!({"name": name, "type": 12, "invitable": false});
        self.ok("POST", &path, asked).await
    }

    /// Whether the member finds a channel of this name, and writes in it.
    pub async fn member_gets_to(&self, name: &str) -> (bool, bool) {
        let all = self.member_reads("/channels").await;
        let mut all = all.as_array().unwrap().iter();
        let Some(found) = all.find(|one| one["name"] == name) else {
            return (false, false);
        };
        let path = format!("/channels/{}/messages", found["id"].as_str().unwrap());
        let body = json!({"id": uuid::Uuid::now_v7(), "content": "hello"});
        let member = &self.app.member.token;
        let sent = self.app.call("POST", &path, member, Some(body)).await.0;
        (true, sent.is_success())
    }
}

#[tokio::test]
async fn only_who_is_let_in_sees_a_private_thread() {
    let world = World::with("private-thread", KEEPER).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let thread = world.private_thread("Ticket of Mia").await;
    assert_eq!(
        (&thread["type"], &thread["name"], &thread["parent_id"]),
        (&json!(12), &json!("Ticket of Mia"), &json!(world.general))
    );
    assert_eq!(thread["owner_id"], world.bot_id);
    assert_eq!(thread["member"]["user_id"], world.bot_id);
    assert_eq!(thread["thread_metadata"]["invitable"], false);
    let told = live.next("THREAD_CREATE").await;
    assert_eq!((&told["id"], &told["type"]), (&thread["id"], &json!(12)));
    assert_eq!(told["newly_created"], true);
    assert_eq!(world.member_gets_to("Ticket of Mia").await, (false, false));

    let path = at(&thread);
    let member = format!("{path}/thread-members/{}", world.member_number());
    world.ok("PUT", &member, Value::Null).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(told["added_members"][0]["user_id"], world.member_number());
    assert_eq!(world.member_gets_to("Ticket of Mia").await, (true, true));
    let people = world.get(&format!("{path}/thread-members")).await;
    assert_eq!(people.as_array().unwrap().len(), 2);
    let sent = json!({"content": "How can we help?"});
    let sent = world.ok("POST", &format!("{path}/messages"), sent).await;
    assert_eq!(sent["channel_id"], thread["id"]);

    let shut = world.ok("PATCH", &path, json!({"locked": true})).await;
    assert_eq!(shut["thread_metadata"]["locked"], true);
    assert_eq!(world.member_gets_to("Ticket of Mia").await, (true, false));
    world.ok("PATCH", &path, json!({"locked": false})).await;
    world.ok("DELETE", &member, Value::Null).await;
    assert_eq!(world.member_gets_to("Ticket of Mia").await, (false, false));
    world.ok("DELETE", &member, Value::Null).await;
    let owner = number(&world.app.admin.id.to_string());
    let never_in = format!("{path}/thread-members/{owner}");
    world
        .refused(("DELETE", &never_in), Value::Null, 404, 10007)
        .await;
}

#[tokio::test]
async fn a_lock_is_refused_to_a_bot_whose_right_goes_while_it_waits() {
    let world = World::with("private-judged", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let path = at(&thread);
    let mut held = world.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let demoted = async {
        tokio::time::sleep(std::time::Duration::from_millis(400)).await;
        let gone = sqlx::query("DELETE FROM member_roles").execute(&mut *held);
        gone.await.unwrap();
        held.commit().await.unwrap();
    };
    let lock = world.call("PATCH", &path, json!({"locked": true}));
    let (said, ()) = tokio::join!(lock, demoted);
    assert_eq!(said.status, 403, "{}", said.body);
    let locks = sqlx::query_scalar("SELECT COUNT(*) FROM thread_locks");
    let locks: i64 = locks.fetch_one(&world.app.pool).await.unwrap();
    assert_eq!(locks, 0);
}

#[tokio::test]
async fn a_private_thread_is_listed_among_threads_only() {
    let world = World::with("private-lists", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let channels = world.get(&world.channels()).await;
    let mut listed = channels.as_array().unwrap().iter();
    assert!(!listed.any(|one| one["id"] == thread["id"]));
    let active = format!("/guilds/{}/threads/active", world.guild);
    let active = world.get(&active).await;
    assert_eq!(active["threads"][0]["id"], thread["id"]);
    assert_eq!(active["members"][0]["user_id"], world.bot_id);
    let change = json!({"archived": true, "locked": true, "name": "Closed"});
    let gone = world.ok("PATCH", &at(&thread), change).await;
    assert_eq!(gone["name"], "Closed");
    let general = format!("/channels/{}", world.general);
    for (path, count) in [
        ("threads/archived/private", 1),
        ("users/@me/threads/archived/private", 1),
        ("threads/archived/public", 0),
    ] {
        let list = world.get(&format!("{general}/{path}")).await;
        assert_eq!(list["threads"].as_array().unwrap().len(), count, "{path}");
    }
    // It has no overwrites of its own, as there.
    let overwrite = format!("{}/permissions/{}", at(&thread), world.guild);
    let open = json!({"type": 0, "allow": "1024"});
    world.refused(("PUT", &overwrite), open, 400, 50024).await;
    world.ok("DELETE", &at(&thread), Value::Null).await;
    world
        .refused(("GET", &at(&thread)), Value::Null, 404, 10003)
        .await;
}

/// Start threads there; what a bot is shown has to say what it may do.
const CREATE_PRIVATE_THREADS: u64 = 1 << 36;

async fn may_start(world: &World) -> bool {
    let guilds = world.get("/users/@me/guilds").await;
    let rights = guilds[0]["permissions"].as_str().unwrap();
    rights.parse::<u64>().unwrap() & CREATE_PRIVATE_THREADS != 0
}

#[tokio::test]
async fn a_bot_that_may_write_starts_a_private_thread_and_names_it() {
    let world = World::with("private-writes", PLAIN).await;
    assert!(may_start(&world).await);
    let thread = world.private_thread("Ticket of Mia").await;
    assert_eq!(thread["type"], 12);
    let named = json!({"name": "Ticket 7"});
    let named = world.ok("PATCH", &at(&thread), named).await;
    assert_eq!(named["name"], "Ticket 7");
    for more in [
        json!({"locked": true}),
        json!({"archived": true, "locked": true}),
        json!({"invitable": true}),
        json!({"rate_limit_per_user": 5}),
        json!({"name": "x", "auto_archive_duration": 60}),
    ] {
        world
            .refused(("PATCH", &at(&thread)), more, 403, 50013)
            .await;
    }
    for archived in [true, false, true] {
        let change = json!({"archived": archived});
        let shown = world.ok("PATCH", &at(&thread), change).await;
        assert_eq!(shown["thread_metadata"]["archived"], archived);
    }
    assert_eq!(world.get(&at(&thread)).await["name"], "Ticket 7");
    // Its own is all that it may delete.
    world.ok("DELETE", &at(&thread), Value::Null).await;
    let theirs = format!("/channels/{}", world.members_thread().await);
    world
        .refused(("DELETE", &theirs), Value::Null, 403, 50013)
        .await;
}

/// Nothing asks for a second connection to read with while it holds one, also not in the turn.
#[tokio::test]
async fn a_thread_is_edited_with_one_connection_left() {
    let world = World::with("private-one-left", PLAIN).await;
    let thread = world.private_thread("Ticket").await;
    let mut taken = Vec::new();
    for _ in 1..world.app.store.pool_stats().max {
        taken.push(world.app.store.begin_read().await.unwrap());
    }
    let edit = json!({"name": "Ticket 7", "archived": true});
    let from = std::time::Instant::now();
    let named = world.ok("PATCH", &at(&thread), edit).await;
    assert_eq!(named["name"], "Ticket 7");
    assert!(from.elapsed().as_secs() < 3, "{:?}", from.elapsed());
}

/// Who manages threads has the last word over whoever started one.
#[tokio::test]
async fn a_locked_private_thread_is_not_reopened_by_its_maker() {
    let world = World::with("private-locked-maker", PLAIN).await;
    let thread = world.private_thread("Ticket").await;
    let (keeper, _) = make_bot(&world.app, "keeper", KEEPER).await;
    let shut = json!({"archived": true, "locked": true});
    let done = world.call_as(&keeper, "PATCH", &at(&thread), shut).await;
    assert_eq!(done.status, 200, "{}", done.body);
    for change in [json!({"archived": false}), json!({"name": "x"})] {
        world
            .refused(("PATCH", &at(&thread)), change, 403, 50013)
            .await;
    }
    let shown = world.get(&at(&thread)).await["thread_metadata"].clone();
    assert_eq!(
        (&shown["archived"], &shown["locked"]),
        (&json!(true), &json!(true))
    );
}

#[tokio::test]
async fn a_bot_that_may_not_write_starts_no_private_thread() {
    let rights = Permissions::VIEW_CHANNEL.bits() | Permissions::MANAGE_CHANNELS.bits();
    let world = World::with("private-no-right", rights).await;
    world.give_everyone(Permissions::VIEW_CHANNEL.bits()).await;
    assert!(!may_start(&world).await);
    let path = format!("/channels/{}/threads", world.general);
    let before = world.get(&world.channels()).await;
    for asked in [json!({"name": "x"}), json!({"name": "x", "type": 12})] {
        world.refused(("POST", &path), asked, 403, 50013).await;
    }
    assert_eq!(world.get(&world.channels()).await, before);
}

/// Every channel and thread event up to and including one that `last` names.
async fn told(live: &mut Live, last: (&str, &Value)) -> Vec<(String, Value)> {
    let mut told = Vec::new();
    loop {
        let frame = live.frame().await.unwrap();
        let name = frame["t"].as_str().unwrap_or_default().to_owned();
        if !name.starts_with("CHANNEL_") && !name.starts_with("THREAD_") {
            continue;
        }
        let is_last = name == last.0 && frame["d"]["id"] == *last.1;
        told.push((name, frame["d"].clone()));
        if is_last {
            return told;
        }
    }
}

#[tokio::test]
async fn a_bot_that_loses_the_parent_loses_the_thread() {
    let world = World::with("private-parent", 0).await;
    world.give_everyone(KEEPER).await;
    let staff = world.app.create_channel("staff").await;
    let path = format!("/channels/{}/threads", number(&staff));
    let thread = world.ok("POST", &path, json!({"name": "Ticket"})).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    hide(&world, &staff).await;
    let told = told(&mut live, ("CHANNEL_DELETE", &json!(number(&staff)))).await;
    // It goes along without a word, as there.
    assert!(!told.iter().any(|(name, _)| name == "THREAD_DELETE"));
    world
        .refused(("GET", &at(&thread)), Value::Null, 403, 50001)
        .await;
    let active = format!("/guilds/{}/threads/active", world.guild);
    assert_eq!(world.get(&active).await["threads"], json!([]));
    let channels = world.get(&world.channels()).await;
    assert!(
        !channels
            .to_string()
            .contains(thread["id"].as_str().unwrap())
    );
}

#[tokio::test]
async fn a_private_thread_goes_with_its_parent() {
    let world = World::with("private-goes", KEEPER).await;
    let desk = world.make_channel(json!({"name": "desk"})).await;
    let path = format!("{}/threads", at(&desk));
    let thread = world.ok("POST", &path, json!({"name": "Ticket"})).await;
    world.ok("DELETE", &at(&desk), Value::Null).await;
    world
        .refused(("GET", &at(&thread)), Value::Null, 404, 10003)
        .await;
}

#[tokio::test]
async fn only_a_member_or_a_manager_among_bots_hears_of_it() {
    let world = World::with("private-other-bot", KEEPER).await;
    let (other, _) = make_bot(&world.app, "other", 0).await;
    let thread = world.private_thread("Ticket").await;
    let asked = world
        .call_as(&other, "GET", &at(&thread), Value::Null)
        .await;
    assert_eq!(asked.body["code"], 50001);
    let active = format!("/guilds/{}/threads/active", world.guild);
    let asked = world.call_as(&other, "GET", &active, Value::Null).await;
    assert_eq!(asked.body["threads"], json!([]));
}

#[tokio::test]
async fn nobody_is_let_in_who_does_not_see_the_parent() {
    let world = World::with("private-outsider", KEEPER).await;
    let staff = world.make_channel(json!({
        "name": "staff",
        "permission_overwrites": [
            {"id": world.guild, "type": 0, "deny": "1024"},
            {"id": world.bot_id, "type": 1, "allow": "1024"},
        ],
    }));
    let staff = staff.await;
    let path = format!("{}/threads", at(&staff));
    let thread = world.ok("POST", &path, json!({"name": "Ticket"})).await;
    let member = format!("{}/thread-members/{}", at(&thread), world.member_number());
    world
        .refused(("PUT", &member), Value::Null, 403, 50001)
        .await;
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
}

/// The numbers of the text channels made here, in their order; the first one has a category.
async fn order(world: &World) -> Vec<Value> {
    let all = world.get(&world.channels()).await;
    let all = all.as_array().unwrap().iter();
    let made = |one: &&Value| one["type"] == 0 && one["id"] != *world.general;
    let mut text: Vec<_> = all.filter(made).collect();
    text.sort_by_key(|one| one["position"].as_i64());
    text.into_iter().map(|one| one["id"].clone()).collect()
}

#[tokio::test]
async fn channels_are_moved_and_made_beside_a_private_thread() {
    let world = World::with("private-order", KEEPER).await;
    let one = world.make_channel(json!({"name": "one"})).await;
    let two = world.make_channel(json!({"name": "two"})).await;
    let three = world.make_channel(json!({"name": "three"})).await;
    let thread = world.private_thread("Ticket").await;
    let asked = json!([{"id": two["id"], "position": 0}, {"id": one["id"], "position": 1},
        {"id": three["id"], "position": 2}]);
    world.ok("PATCH", &world.channels(), asked).await;
    let (one, two, three) = (&one["id"], &two["id"], &three["id"]);
    assert_eq!(order(&world).await, [two, one, three].map(Value::clone));
    let to = json!({"position": 2});
    world
        .ok("PATCH", &format!("/channels/{}", two.as_str().unwrap()), to)
        .await;
    assert_eq!(order(&world).await, [one, three, two].map(Value::clone));
    let first = json!({"name": "first", "position": 0});
    let first = &world.make_channel(first).await["id"];
    assert_eq!(order(&world).await[0], *first);
    let category = json!({"name": "desk", "type": 4});
    let category = &world.make_channel(category).await["id"];
    let into = json!({"parent_id": category});
    let path = format!("/channels/{}", world.general);
    assert_eq!(world.ok("PATCH", &path, into).await["parent_id"], *category);
    assert_eq!(world.get(&at(&thread)).await["parent_id"], *world.general);
}

#[tokio::test]
async fn many_channels_made_at_once_all_get_a_place() {
    let world = World::with("order-at-once", KEEPER).await;
    let path = world.channels();
    let made = (0..12).map(|n| {
        let asked = json!({"name": format!("c{n}"), "position": 0});
        world.call("POST", &path, asked)
    });
    for made in futures_util::future::join_all(made).await {
        assert_eq!(made.status, 201, "{}", made.body);
    }
    assert_eq!(order(&world).await.len(), 12);
}

#[tokio::test]
async fn a_channel_that_cannot_get_its_place_is_not_left_behind() {
    let world = World::with("order-undone", KEEPER).await;
    world.make_channel(json!({"name": "desk", "type": 4})).await;
    let before = world.get(&world.channels()).await;
    for table in ["channels", "channel_categories"] {
        let trigger = format!(
            "CREATE TRIGGER no_{table} BEFORE UPDATE OF position ON {table}
             BEGIN SELECT RAISE(ABORT, 'not now'); END"
        );
        let trigger = sqlx::query(sqlx::AssertSqlSafe(trigger));
        trigger.execute(&world.app.pool).await.unwrap();
    }
    for kind in [0, 4] {
        let asked = json!({"name": "half", "type": kind, "position": 0});
        let request = axum::http::Request::post(format!("/api/v10{}", world.channels()))
            .header("authorization", format!("Bot {}", world.bot))
            .header("content-type", "application/json")
            .body(asked.to_string().into());
        assert_eq!(world.raw(request.unwrap()).await.status, 500);
    }
    assert_eq!(world.get(&world.channels()).await, before);
}
