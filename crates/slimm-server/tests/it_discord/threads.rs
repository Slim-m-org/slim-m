// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Threads that hang off a message, and forum posts.

use serde_json::{Value, json};

use super::channel_edit::{KEEPER, at};
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, number};

impl World {
    fn general_threads(&self) -> String {
        format!("/channels/{}/threads", self.general)
    }

    /// A thread on a new message of the bot's.
    pub async fn thread_on_message(&self, name: &str) -> (Value, Value) {
        let message = self.say(json!({"content": "starter"})).await;
        let path = format!(
            "/channels/{}/messages/{}/threads",
            self.general,
            message["id"].as_str().unwrap()
        );
        let thread = self.ok("POST", &path, json!({"name": name})).await;
        (message, thread)
    }

    pub async fn member_writes_in(&self, thread: &Value) -> axum::http::StatusCode {
        let id = self.native_thread(thread).await;
        let path = format!("/channels/{id}/messages");
        let body = json!({"id": uuid::Uuid::now_v7(), "content": "hello"});
        let member = &self.app.member.token;
        self.app.call("POST", &path, member, Some(body)).await.0
    }

    pub async fn native_thread(&self, thread: &Value) -> String {
        let number = thread["id"].as_str().unwrap().parse().unwrap();
        let kind = slimm_discord::ids::Kind::Message;
        let number = slimm_discord::ids::Snowflake(number);
        let store = &self.app.store;
        let message = store.discord_object(kind, number).await.unwrap().unwrap();
        let thread = store.thread_of_message(message).await.unwrap();
        thread.unwrap().to_string()
    }
}

fn names(list: &Value) -> Vec<&str> {
    let threads = list["threads"].as_array().unwrap().iter();
    threads.map(|one| one["name"].as_str().unwrap()).collect()
}

#[tokio::test]
async fn a_thread_starts_on_a_message() {
    let world = World::start("thread-start").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let (message, thread) = world.thread_on_message("Case #12: Spam").await;
    assert_eq!(thread["id"], message["id"], "they share their number");
    assert_eq!(
        (&thread["name"], &thread["type"], &thread["parent_id"]),
        (&json!("Case #12: Spam"), &json!(11), &json!(world.general))
    );
    assert_eq!(thread["owner_id"], world.bot_id);
    assert_eq!(thread["member"]["user_id"], world.bot_id);
    let told = live.next("THREAD_CREATE").await;
    assert_eq!(
        (&told["id"], &told["name"], &told["newly_created"]),
        (&thread["id"], &thread["name"], &json!(true))
    );
    let path = format!(
        "/channels/{}/messages/{}/threads",
        world.general,
        message["id"].as_str().unwrap()
    );
    let again = json!({"name": "again"});
    world.refused(("POST", &path), again, 400, 160004).await;
    assert_eq!(world.get(&at(&thread)).await["name"], "Case #12: Spam");
    // The first message is found by the thread's address too.
    let id = message["id"].as_str().unwrap();
    let starter = world.get(&format!("/channels/{id}/messages/{id}")).await;
    assert_eq!(starter["content"], "starter");
    let inside = json!({"name": "deeper"});
    let inner = world
        .ok(
            "POST",
            &format!("{}/messages", at(&thread)),
            json!({"content": "x"}),
        )
        .await;
    let path = format!(
        "/channels/{id}/messages/{}/threads",
        inner["id"].as_str().unwrap()
    );
    world.refused(("POST", &path), inside, 400, 50024).await;
}

#[tokio::test]
async fn a_thread_starts_without_a_message() {
    let world = World::start("thread-bare").await;
    let asked = json!({"name": "Discussion @everyone", "type": 11, "auto_archive_duration": 60});
    let thread = world.ok("POST", &world.general_threads(), asked).await;
    assert_eq!(
        (&thread["type"], &thread["name"]),
        (&json!(11), &json!("Discussion @everyone"))
    );
    assert_eq!(thread["thread_metadata"]["auto_archive_duration"], 60);
    let path = format!("/channels/{}/messages?limit=1", world.general);
    let said = world.get(&path).await;
    assert_eq!(said[0]["id"], thread["id"]);
    assert_eq!(said[0]["mention_everyone"], false);
    for (field, asked) in [
        ("name", json!({"type": 11})),
        ("name", json!({"type": 11, "name": "x".repeat(101)})),
        ("type", json!({"type": 0, "name": "x"})),
        (
            "auto_archive_duration",
            json!({"type": 11, "name": "x", "auto_archive_duration": 5}),
        ),
    ] {
        let path = world.general_threads();
        let said = world.refused(("POST", &path), asked, 400, 50035).await;
        assert!(said["errors"][field]["_errors"][0].is_object(), "{said}");
    }
}

#[tokio::test]
async fn a_forum_post_is_a_message_with_a_thread() {
    let world = World::with("thread-forum", KEEPER).await;
    let forum = world
        .make_channel(json!({"name": "help", "type": 15}))
        .await;
    let path = format!("{}/threads", at(&forum));
    let mut live = Live::start(&world, EVERYTHING).await;
    let asked = json!({"name": "It does not start", "applied_tags": [],
        "message": {"content": "Since **today**", "embeds": [{"title": "Log"}]}});
    let post = world.ok("POST", &path, asked).await;
    assert_eq!(
        (&post["type"], &post["name"], &post["parent_id"]),
        (&json!(11), &json!("It does not start"), &forum["id"])
    );
    assert_eq!(post["message"]["content"], "Since **today**");
    assert_eq!(live.next("THREAD_CREATE").await["id"], post["id"]);
    // People read the title above the text.
    let id = post["id"].as_str().unwrap();
    let starter = world.get(&format!("/channels/{id}/messages/{id}")).await;
    assert_eq!(starter["content"], "Since **today**");
    let native = format!("/channels/{}/messages", world.native_of(&forum).await);
    let seen = world.member_reads(&native).await;
    let text = seen[0]["content"].as_str().unwrap();
    assert!(text.starts_with("**It does not start**\n"), "{text}");
    let wrong = world.refused(("POST", &path), json!({"name": "x"}), 400, 50035);
    assert!(wrong.await["errors"]["message"].is_object());
    let empty = json!({"name": "x", "message": {}});
    world.refused(("POST", &path), empty, 400, 50006).await;
}

#[tokio::test]
async fn a_thread_is_put_away_and_comes_back() {
    let world = World::with("thread-archive", KEEPER).await;
    let (_, thread) = world.thread_on_message("one").await;
    let path = at(&thread);
    let mut live = Live::start(&world, EVERYTHING).await;
    let gone = world.ok("PATCH", &path, json!({"archived": true})).await;
    assert_eq!(gone["thread_metadata"]["archived"], true);
    let told = live.next("THREAD_UPDATE").await;
    assert_eq!(told["thread_metadata"]["archived"], true);

    let active = format!("/guilds/{}/threads/active", world.guild);
    assert_eq!(names(&world.get(&active).await), [""; 0]);
    let archived = format!("{}/archived/public", world.general_threads());
    let list = world.get(&archived).await;
    assert_eq!(names(&list), ["one"]);
    assert_eq!(list["members"][0]["user_id"], world.bot_id);
    let since = gone["thread_metadata"]["archive_timestamp"]
        .as_str()
        .unwrap();
    let before = format!("{archived}?before={}&limit=10", since.replace('+', "%2B"));
    assert_eq!(names(&world.get(&before).await), [""; 0]);
    let odd = format!("{archived}?before=yesterday");
    world.refused(("GET", &odd), Value::Null, 400, 50035).await;

    let renamed = json!({"name": "two"});
    world.refused(("PATCH", &path), renamed, 400, 50083).await;
    let own = format!("{path}/thread-members/@me");
    world
        .refused(("DELETE", &own), Value::Null, 400, 50083)
        .await;
    let start = Live::start(&world, EVERYTHING).await;
    drop(start);

    // A word in it takes it out again, and the bots are told.
    tokio::time::sleep(std::time::Duration::from_millis(3)).await;
    assert_eq!(world.member_writes_in(&thread).await, 200);
    let told = live.next("THREAD_UPDATE").await;
    assert_eq!(told["thread_metadata"]["archived"], false);
    assert_eq!(names(&world.get(&active).await), ["one"]);
    let both = json!({"archived": false, "name": "two"});
    assert_eq!(world.ok("PATCH", &path, both).await["name"], "two");
}

#[tokio::test]
async fn a_locked_thread_is_shut_to_members() {
    let world = World::with("thread-lock", KEEPER).await;
    let (_, thread) = world.thread_on_message("one").await;
    let path = at(&thread);
    assert_eq!(world.member_writes_in(&thread).await, 200);
    let shut = world.ok("PATCH", &path, json!({"locked": true})).await;
    assert_eq!(shut["thread_metadata"]["locked"], true);
    assert_eq!(world.member_writes_in(&thread).await, 403);
    world.ok("PATCH", &path, json!({"locked": false})).await;
    assert_eq!(world.member_writes_in(&thread).await, 200);
    let mut live = Live::start(&world, EVERYTHING).await;
    world.ok("DELETE", &path, Value::Null).await;
    let told = live.next("THREAD_DELETE").await;
    let whole = json!({"id": thread["id"], "guild_id": world.guild,
        "parent_id": world.general, "type": 11});
    assert_eq!(told, whole);
    world.refused(("GET", &path), Value::Null, 404, 10003).await;
}

#[tokio::test]
async fn a_bot_without_the_right_changes_only_its_own_thread() {
    let world = World::start("thread-rights").await;
    let (_, own) = world.thread_on_message("mine").await;
    let change = json!({"name": "still mine"});
    let changed = world.ok("PATCH", &at(&own), change).await;
    assert_eq!(changed["name"], "still mine");
    for change in [json!({"locked": true}), json!({"rate_limit_per_user": 5})] {
        world
            .refused(("PATCH", &at(&own)), change, 403, 50013)
            .await;
    }
    // Somebody else's, on their own message.
    let member = &world.app.member.token;
    let said = world.person_says(member, "mine").await;
    let id = said["id"].as_str().unwrap();
    let path = format!("/channels/{}/messages/{id}/thread", world.general_uuid);
    world.native(member, "POST", &path, Value::Null).await;
    let theirs = format!("/channels/{}", number(id));
    for change in [
        json!({"name": "x"}),
        json!({"archived": true}),
        json!({"locked": true}),
    ] {
        world.refused(("PATCH", &theirs), change, 403, 50013).await;
    }
    world
        .refused(("DELETE", &theirs), Value::Null, 403, 50013)
        .await;
    let private = format!("{}/archived/private", world.general_threads());
    world
        .refused(("GET", &private), Value::Null, 403, 50013)
        .await;
}

#[tokio::test]
async fn people_come_and_go() {
    let world = World::with("thread-people", KEEPER).await;
    let (_, thread) = world.thread_on_message("one").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("{}/thread-members", at(&thread));
    let member = format!("{path}/{}", world.member_number());
    world
        .refused(("GET", &member), Value::Null, 404, 10007)
        .await;
    world.ok("PUT", &member, Value::Null).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(
        (
            &told["id"],
            &told["member_count"],
            &told["added_members"][0]["user_id"]
        ),
        (&thread["id"], &json!(2), &json!(world.member_number()))
    );
    assert_eq!(
        told["added_members"][0]["member"]["user"]["id"],
        world.member_number()
    );
    let one = world.get(&format!("{member}?with_member=true")).await;
    assert_eq!(one["member"]["user"]["id"], world.member_number());
    assert_eq!(world.get(&path).await.as_array().unwrap().len(), 2);
    world.ok("DELETE", &member, Value::Null).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(told["removed_member_ids"], json!([world.member_number()]));
    world
        .ok("DELETE", &format!("{path}/%40me"), Value::Null)
        .await;
    assert_eq!(world.get(&path).await, json!([]));
    world
        .refused(("GET", &format!("{path}/@me")), Value::Null, 404, 10007)
        .await;
}

#[tokio::test]
async fn a_thread_out_of_sight_does_not_exist() {
    let world = World::with("thread-hidden", 0).await;
    world.give_everyone(KEEPER).await;
    let staff = world.app.create_channel("staff").await;
    let admin = &world.app.admin.token;
    let message = uuid::Uuid::now_v7().to_string();
    let path = format!("/channels/{staff}/messages");
    let body = json!({"id": message, "content": "secret"});
    world.native(admin, "POST", &path, body).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    hide(&world, &staff).await;
    live.next("CHANNEL_DELETE").await;
    let path = format!("{path}/{message}/thread");
    let thread = world.native(admin, "POST", &path, Value::Null).await;
    let id = number(&message);
    let own = thread["id"].as_str().unwrap();
    for path in [
        format!("/channels/{id}/thread-members/@me"),
        format!("/channels/{id}/thread-members/{}", world.member_number()),
    ] {
        world.refused(("PUT", &path), Value::Null, 403, 50001).await;
        world
            .refused(("DELETE", &path), Value::Null, 403, 50001)
            .await;
    }
    for path in ["", "/thread-members"] {
        let path = format!("/channels/{id}{path}");
        world.refused(("GET", &path), Value::Null, 403, 50001).await;
    }
    for path in ["threads", "messages/5/threads"] {
        let path = format!("/channels/{}/{path}", number(&staff));
        let asked = json!({"name": "x"});
        world.refused(("POST", &path), asked, 403, 50001).await;
    }
    let path = format!("/channels/{id}");
    let change = json!({"archived": true});
    world.refused(("PATCH", &path), change, 403, 50001).await;
    // Nothing of what happens in it is told.
    let member = format!("/channels/{own}/thread-members/{}", world.app.admin.id);
    world.native(admin, "PUT", &member, Value::Null).await;
    let lock = format!("/channels/{own}/thread-lock");
    world
        .native(admin, "PUT", &lock, json!({"locked": true}))
        .await;
    world.say(json!({"content": "end"})).await;
    let frame = live.frame().await.unwrap();
    assert_eq!(frame["t"], "MESSAGE_CREATE", "{frame}");
}

#[tokio::test]
async fn a_channel_comes_into_sight_with_its_threads() {
    let world = World::with("thread-sync", 0).await;
    world.give_everyone(PLAIN).await;
    let staff = world.app.create_channel("staff").await;
    let admin = &world.app.admin.token;
    hide(&world, &staff).await;
    let message = uuid::Uuid::now_v7().to_string();
    let path = format!("/channels/{staff}/messages");
    let body = json!({"id": message, "content": "secret"});
    world.native(admin, "POST", &path, body).await;
    let path = format!("{path}/{message}/thread");
    world.native(admin, "POST", &path, Value::Null).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    world.unhide(&staff).await;
    live.next("CHANNEL_CREATE").await;
    let told = live.next("THREAD_LIST_SYNC").await;
    assert_eq!(told["channel_ids"], json!([number(&staff)]));
    assert_eq!(told["threads"][0]["id"], number(&message));
    assert_eq!(told["threads"][0]["name"], "Thread");
}
