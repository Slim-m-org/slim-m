// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads, which only some are let into.

use serde_json::{Value, json};

use super::channel_edit::{KEEPER, at};
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

impl World {
    async fn private_thread(&self, name: &str) -> Value {
        let path = format!("/channels/{}/threads", self.general);
        let asked = json!({"name": name, "type": 12, "invitable": false});
        self.ok("POST", &path, asked).await
    }

    /// Whether the member finds a channel of this name, and writes in it.
    async fn member_gets_to(&self, name: &str) -> (bool, bool) {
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

#[tokio::test]
async fn a_bot_that_may_make_no_channels_makes_no_private_thread() {
    let world = World::with("private-no-right", PLAIN).await;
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
async fn a_mention_brings_somebody_into_a_private_thread() {
    let world = World::with("private-mention", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let sent = json!({"content": format!("<@{}> hello", world.member_number())});
    let path = format!("{}/messages", at(&thread));
    world.ok("POST", &path, sent).await;
    assert_eq!(world.member_gets_to("Ticket").await, (true, true));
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
