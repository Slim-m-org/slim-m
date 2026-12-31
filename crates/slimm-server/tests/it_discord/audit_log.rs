// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Both native audit logs, read as Discord's and told as they grow.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use slimm_server::ids::MessageId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::channel_edit::at;
use super::emoji::still;
use super::hidden::closed_channel;
use super::member_edit::MODERATOR;
use super::socket::{EVERYTHING, Live};
use super::support::sounds::wav;
use super::webhooks::{make, native_webhook};
use super::world::{PLAIN, World, make_bot, now_ms, number};

const GUILD_MODERATION: u64 = 1 << 2;
const READER: i64 = MODERATOR | Permissions::VIEW_MODERATION_HISTORY.bits();
const MANAGER: i64 = READER | Permissions::MANAGE_SERVER.bits();

impl World {
    async fn log(&self, query: &str) -> Vec<Value> {
        let path = format!("/guilds/{}/audit-logs{query}", self.guild);
        let log = self.get(&path).await;
        log["audit_log_entries"].as_array().unwrap().clone()
    }

    fn owner_number(&self) -> String {
        number(&self.app.admin.id.to_string())
    }

    pub(super) async fn owner_does(&self, method: &str, path: &str, body: Value) -> Value {
        self.native(&self.app.admin.token, method, path, body).await
    }
}

#[tokio::test]
async fn an_entry_says_who_did_what_to_whom_and_why() {
    let world = World::with("audit-entry", READER).await;
    let who = world.member_number();
    let ban = format!("/guilds/{}/bans/{who}", world.guild);
    world.call_because(("PUT", &ban), json!({}), "Spam").await;
    world.ok("DELETE", &ban, Value::Null).await;
    let kick = world.member_path();
    world
        .call_because(("DELETE", &kick), Value::Null, "Once more")
        .await;

    let path = format!("/guilds/{}/audit-logs?action_type=22", world.guild);
    let log = world.get(&path).await;
    let entries = log["audit_log_entries"].as_array().unwrap();
    assert_eq!(entries.len(), 1);
    let entry = &entries[0];
    assert_eq!(
        (&entry["user_id"], &entry["target_id"], &entry["reason"]),
        (&json!(world.bot_id), &json!(who), &json!("Spam"))
    );
    let users: Vec<&Value> = log["users"].as_array().unwrap().iter().collect();
    for id in [&world.bot_id, &who] {
        assert!(users.iter().any(|user| user["id"] == json!(id)), "{log}");
    }
    let acts: Vec<u64> = world
        .log("?limit=3")
        .await
        .iter()
        .map(|entry| entry["action_type"].as_u64().unwrap())
        .collect();
    assert_eq!(acts, [20, 23, 22]);
}

#[tokio::test]
async fn pages_go_both_ways_through_both_logs() {
    let world = World::with("audit-pages", MANAGER).await;
    for name in ["One", "Two"] {
        world.app.create_role(name, 0).await;
        world
            .ok("PATCH", &world.member_path(), json!({"nick": name}))
            .await;
    }
    let all = world.log("").await;
    let ids: Vec<&str> = all.iter().map(|e| e["id"].as_str().unwrap()).collect();
    let numbers: Vec<u64> = ids.iter().map(|id| id.parse().unwrap()).collect();
    assert!(numbers.is_sorted_by(|a, b| a > b), "{ids:?}");
    assert!(ids.len() >= 4, "{all:?}");
    for at in 0..ids.len() {
        let before = world.log(&format!("?before={}", ids[at])).await;
        assert_eq!(before, all[at + 1..], "before {at}");
        let after = world.log(&format!("?after={}", ids[at])).await;
        let mut newer = all[..at].to_vec();
        newer.reverse();
        assert_eq!(after, newer, "after {at}");
    }
    let first = world.log("?after=0&limit=1").await;
    assert_eq!(first[0], all[all.len() - 1]);
    for limit in ["0", "101"] {
        let path = format!("/guilds/{}/audit-logs?limit={limit}", world.guild);
        world.refused(("GET", &path), Value::Null, 400, 50035).await;
    }
}

#[tokio::test]
async fn it_can_be_asked_for_one_actor_target_or_act() {
    let world = World::with("audit-filter", MANAGER).await;
    let who = world.member_number();
    world
        .ok("PATCH", &world.member_path(), json!({"nick": "Bob"}))
        .await;
    let member = world.app.member.id;
    let by_owner = json!({"nickname": "Rob"});
    world
        .owner_does("PUT", &format!("/members/{member}/nickname"), by_owner)
        .await;
    let role = world.app.create_role("Reds", 0).await;
    let path = format!("/members/{member}/roles/{role}");
    world.owner_does("PUT", &path, Value::Null).await;

    let nicks = |entries: &[Value]| -> Vec<Value> {
        let all = entries.iter();
        all.map(|entry| entry["changes"][0]["new_value"].clone())
            .collect()
    };
    let owner = world.owner_number();
    let named = world.log("?action_type=24").await;
    assert_eq!(nicks(&named), [json!("Rob"), json!("Bob")]);
    let owners = world.log(&format!("?action_type=24&user_id={owner}")).await;
    assert_eq!(nicks(&owners), [json!("Rob")]);
    assert_eq!(world.log(&format!("?target_id={who}")).await.len(), 3);
    assert_eq!(
        world
            .log(&format!("?target_id={}", number(&role)))
            .await
            .len(),
        1
    );
    assert_eq!(world.log("?user_id=1").await, [] as [Value; 0]);
    assert_eq!(world.log("?target_id=1").await, [] as [Value; 0]);
    assert_eq!(world.log("?action_type=121").await, [] as [Value; 0]);

    let given = &world.log("?action_type=25").await[0];
    assert_eq!(given["target_id"], json!(who));
    assert_eq!(
        given["changes"],
        json!([{"key": "$add", "new_value": [{"id": number(&role), "name": "Reds"}]}])
    );
}

#[tokio::test]
async fn deleted_messages_and_pins_say_where_and_how_many() {
    let world = World::with("audit-messages", READER).await;
    let mut said = Vec::new();
    for text in ["a", "b", "c"] {
        let sent = world.person_says(&world.app.member.token, text).await;
        said.push(number(sent["id"].as_str().unwrap()));
    }
    let messages = format!("/channels/{}/messages", world.general);
    let pin = format!("{messages}/pins/{}", said[0]);
    world.ok("PUT", &pin, Value::Null).await;
    world.ok("DELETE", &pin, Value::Null).await;
    world
        .ok("DELETE", &format!("{messages}/{}", said[0]), Value::Null)
        .await;
    let both = json!({"messages": said[1..]});
    world
        .ok("POST", &format!("{messages}/bulk-delete"), both)
        .await;

    let deleted = world.log("?action_type=72").await;
    let count = |n: &str| json!({"channel_id": world.general, "count": n});
    assert_eq!(deleted[0]["options"], count("2"));
    assert_eq!(deleted[1]["options"], count("1"));
    assert_eq!(deleted[0]["target_id"], json!(world.member_number()));
    let place = json!({"channel_id": world.general, "message_id": said[0]});
    for act in ["74", "75"] {
        let pins = world.log(&format!("?action_type={act}")).await;
        assert_eq!((pins.len(), &pins[0]["options"]), (1, &place), "{act}");
    }
}

/// Each needs its own right, and a channel the bot does not see stays unnamed.
#[tokio::test]
async fn a_bot_reads_only_what_its_rights_reach() {
    let world = World::with("audit-rights", READER).await;
    let path = format!("/guilds/{}/audit-logs", world.guild);
    let server = MODERATOR | Permissions::MANAGE_SERVER.bits();
    let (without, _) = make_bot(&world.app, "without", server).await;
    let refused = world.call_as(&without, "GET", &path, Value::Null).await;
    assert_eq!(refused.body["code"], 50013);

    world.app.create_role("Reds", 0).await;
    assert_eq!(world.log("?action_type=30").await, [] as [Value; 0]);
    let (manager, _) = make_bot(&world.app, "manager", MANAGER).await;
    let created = format!("{path}?action_type=30");
    let reply = world.call_as(&manager, "GET", &created, Value::Null).await;
    assert_eq!(
        reply.body["audit_log_entries"][0]["changes"][0]["new_value"],
        "Reds"
    );
}

/// An exact colour and the nearest one beside it are one field to a bot.
#[tokio::test]
async fn a_role_change_names_the_colour_once() {
    let world = World::with("audit-colour", MANAGER).await;
    let role = world.app.create_role("Reds", 0).await;
    let body = json!({"color": 3, "color_rgb": 0x12_3456, "hoist": true});
    world
        .owner_does("PATCH", &format!("/roles/{role}"), body)
        .await;
    let changed = &world.log("?action_type=31").await[0];
    let mut keys: Vec<_> = changed["changes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|change| change["key"].as_str().unwrap())
        .collect();
    keys.sort_unstable();
    assert_eq!(keys, ["color", "hoist"]);
}

/// The act is told, as natively, and neither the channel's name nor where a message was.
#[tokio::test]
async fn an_unseen_channel_stays_unnamed() {
    let rights = Permissions::VIEW_MODERATION_HISTORY.union(Permissions::MANAGE_SERVER);
    let world = World::with("audit-hidden", rights.bits()).await;
    let hidden = closed_channel(&world).await;
    let id = Uuid::now_v7();
    let at = format!("/channels/{hidden}/messages");
    let said = json!({"id": id, "content": "psst"});
    world.owner_does("POST", &at, said).await;
    let member = world.app.member.id;
    let deleted = world.app.store.delete_message(MessageId(id), member);
    deleted.await.unwrap();
    let gone = &world.log("?action_type=72").await[0];
    assert_eq!(gone["options"], json!({"channel_id": "0", "count": "1"}));
    let made = &world.log("?action_type=10").await[0];
    assert_eq!(
        (&made["target_id"], &made["changes"]),
        (&json!(number(&hidden)), &Value::Null)
    );
    let shut = &world.log("?action_type=14").await[0];
    assert_eq!(shut["options"], json!({"id": "0", "type": "0"}));
}

#[tokio::test]
async fn a_bot_is_told_of_every_new_entry_it_may_read() {
    let world = World::with("audit-live", READER).await;
    world
        .ok("PATCH", &world.member_path(), json!({"nick": "Old"}))
        .await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    world.app.create_role("Unseen", 0).await;
    world
        .ok("PATCH", &world.member_path(), json!({"nick": "New"}))
        .await;
    let told = live.next("GUILD_AUDIT_LOG_ENTRY_CREATE").await;
    assert_eq!(told["guild_id"], json!(world.guild));
    let mut entry = told.clone();
    entry.as_object_mut().unwrap().remove("guild_id");
    assert_eq!(entry, world.log("?limit=1").await[0]);
    assert_eq!(entry["changes"][0]["new_value"], "New");

    let deaf = World::with("audit-unasked", READER).await;
    let mut live = Live::start(&deaf, EVERYTHING & !GUILD_MODERATION).await;
    deaf.ok("PATCH", &deaf.member_path(), json!({"nick": "New"}))
        .await;
    tokio::time::sleep(std::time::Duration::from_millis(1500)).await;
    let names = live.until_quiet().await;
    assert!(
        !names.iter().any(|name| name.contains("AUDIT")),
        "{names:?}"
    );
}

/// Managing the server does not let anybody into a private thread, so its name stays out.
#[tokio::test]
async fn a_private_threads_name_is_only_for_who_sees_it() {
    let world = World::with("audit-thread", MANAGER).await;
    let id = Uuid::now_v7().to_string();
    let under = &world.general_uuid;
    let new = json!({"id": id, "name": "Ticket of Mia"});
    let path = format!("/channels/{under}/private-threads");
    world.owner_does("POST", &path, new).await;
    let path = format!("/channels/{id}/thread-lock");
    world
        .owner_does("PUT", &path, json!({"locked": true}))
        .await;

    let made = &world.log("?action_type=110").await[0];
    let shut = &world.log("?action_type=111").await[0];
    for entry in [made, shut] {
        assert_eq!(
            (&entry["target_id"], &entry["changes"]),
            (&json!(number(&id)), &Value::Null)
        );
    }
    let keeper = MANAGER | Permissions::MANAGE_CHANNELS.bits();
    let (keeper, _) = make_bot(&world.app, "keeper", keeper).await;
    let path = format!("/guilds/{}/audit-logs?action_type=110", world.guild);
    let log = world.call_as(&keeper, "GET", &path, Value::Null).await.body;
    let changes = log["audit_log_entries"][0]["changes"].as_array().unwrap();
    let name = changes.iter().find(|change| change["key"] == "name");
    assert_eq!(name.unwrap()["new_value"], "Ticket of Mia", "{log}");
}

/// Its messages and entries keep the number too, since a bot looks them up by it.
#[tokio::test]
async fn a_webhook_is_found_in_the_log_by_its_number_also_when_it_is_gone() {
    let world = World::with("audit-webhook", MANAGER).await;
    let made = make(&world, "Log").await;
    let id = made["id"].as_str().unwrap();
    let post = format!(
        "/webhooks/{id}/{}?wait=true",
        made["token"].as_str().unwrap()
    );
    let sent = world
        .bare("POST", &post, json!({"content": "hello"}))
        .await
        .body;
    make(&world, "Other").await;

    let path = format!("/guilds/{}/audit-logs?target_id={id}", world.guild);
    let log = world.get(&path).await;
    let kinds = |log: &Value| -> Vec<Value> {
        let all = log["audit_log_entries"].as_array().unwrap().iter();
        all.inspect(|entry| assert_eq!(entry["target_id"], json!(id)))
            .map(|entry| entry["action_type"].clone())
            .collect()
    };
    assert_eq!(kinds(&log), [50]);
    let named = log["webhooks"].as_array().unwrap();
    assert_eq!((named.len(), &named[0]["id"]), (1, &made["id"]));
    assert_eq!((named[0].get("token"), named[0].get("url")), (None, None));

    let hook = format!("/webhooks/{id}");
    let picture = json!({"avatar": super::guild::PICTURE});
    world.ok("PATCH", &hook, picture).await;
    let log = world.get(&format!("{path}&action_type=51")).await;
    assert_eq!(kinds(&log), [51]);
    assert_eq!(log["webhooks"][0]["id"], made["id"], "{log}");

    world
        .ok("DELETE", &format!("/webhooks/{id}"), Value::Null)
        .await;
    let log = world.get(&path).await;
    assert_eq!(
        (kinds(&log), &log["webhooks"]),
        (vec![json!(52), json!(51), json!(50)], &json!([]))
    );
    let read = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    assert_eq!(world.get(&read).await["webhook_id"], json!(id));
}

#[tokio::test]
async fn a_reader_who_does_not_manage_the_server_is_not_given_its_webhooks() {
    let world = World::with("audit-no-webhooks", READER).await;
    native_webhook(&world).await;
    let path = format!("/guilds/{}/audit-logs?action_type=50", world.guild);
    let log = world.get(&path).await;
    assert_eq!(log["audit_log_entries"].as_array().unwrap().len(), 1);
    assert_eq!(log["webhooks"], json!([]));
}

#[tokio::test]
async fn emoji_and_sounds_are_in_the_log() {
    let world = World::with("audit-shelves", MANAGER).await;
    let shelf = format!("/guilds/{}/soundboard-sounds", world.guild);
    let sound = format!("data:audio/wav;base64,{}", STANDARD.encode(wav(1600)));
    let asked = json!({"name": "Horn", "sound": sound});
    let made = world.call("POST", &shelf, asked).await.body;
    let id = made["sound_id"].as_str().unwrap();
    let path = format!("{shelf}/{id}");
    world.ok("PATCH", &path, json!({"name": "Bell"})).await;
    let about = world.log(&format!("?target_id={id}")).await;
    let kinds: Vec<&Value> = about.iter().map(|entry| &entry["action_type"]).collect();
    assert_eq!(kinds, [&json!(131), &json!(130)]);
    world.ok("DELETE", &path, Value::Null).await;
    let deleted = &world.log("?action_type=132").await[0];
    assert_eq!(deleted["target_id"], json!(id));

    let shelf = format!("/guilds/{}/emojis", world.guild);
    let made = world.call("POST", &shelf, still("blob")).await.body;
    let path = format!("{shelf}/{}", made["id"].as_str().unwrap());
    world.ok("PATCH", &path, json!({"name": "drop"})).await;
    let renamed = &world.log("?action_type=61").await[0];
    assert_eq!(renamed["target_id"], made["id"]);
    let change = &renamed["changes"][0];
    assert_eq!(
        (&change["key"], &change["new_value"]),
        (&json!("name"), &json!("drop"))
    );
}

/// Row ids start over in a log that is emptied, also while the other has more than one look's worth.
#[tokio::test]
async fn an_emptied_log_is_told_again_while_the_other_has_much_waiting() {
    let world = World::with("audit-emptied", MANAGER).await;
    let (pool, admin) = (&world.app.pool, world.app.admin.id);
    world.app.create_channel("template").await;
    let member = world.app.member.id;
    let nick = |row: i64| {
        let sql = "INSERT INTO moderation_audit_log
            (id, actor_id, subject_id, action, reason, created_at)
            VALUES (?, ?, ?, 'nickname_set', ?, ?)";
        let query = sqlx::query(sql).bind(row).bind(admin).bind(member);
        query.bind(format!("nick {row}")).bind(now_ms())
    };
    nick(700).execute(pool).await.unwrap();
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;

    let mut change = pool.begin().await.unwrap();
    let empty = sqlx::query("DELETE FROM moderation_audit_log");
    empty.execute(&mut *change).await.unwrap();
    let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1100)
        INSERT INTO admin_audit_log (actor_id, action, target_id, detail, created_at)
        SELECT actor_id, action, target_id, detail, created_at
        FROM n, (SELECT * FROM admin_audit_log ORDER BY id DESC LIMIT 1)";
    sqlx::query(many).execute(&mut *change).await.unwrap();
    change.commit().await.unwrap();
    live.next("GUILD_AUDIT_LOG_ENTRY_CREATE").await;
    nick(5).execute(pool).await.unwrap();
    let told = async {
        loop {
            let entry = live.next("GUILD_AUDIT_LOG_ENTRY_CREATE").await;
            if entry["action_type"] == 24 {
                break entry["changes"][0]["new_value"].clone();
            }
        }
    };
    let within = std::time::Duration::from_secs(60);
    let told = tokio::time::timeout(within, told).await;
    assert_eq!(told.expect("the new row was passed over"), "nick 5");
}

#[tokio::test]
async fn a_public_thread_that_a_bot_names_or_puts_away_is_in_the_log() {
    let world = World::with("audit-thread-edit", MANAGER).await;
    let threads = json!(["manage_threads"]);
    world.approve(MANAGER, threads).await;
    let theirs = format!("/channels/{}", world.members_thread().await);
    world.ok("PATCH", &theirs, json!({"name": "Solved"})).await;
    world.ok("PATCH", &theirs, json!({"archived": true})).await;
    let log = world.log("?action_type=111").await;
    assert_eq!(log.len(), 2);
    assert_eq!(log[0]["user_id"], json!(world.bot_id));
    assert_eq!(log[1]["changes"][0]["new_value"], "Solved");

    let path = format!("/channels/{}/threads", world.general);
    let own = json!({"name": "own", "type": 11});
    let own = world.ok("POST", &path, own).await;
    world.ok("PATCH", &at(&own), json!({"name": "mine"})).await;
    assert_eq!(world.log("?action_type=111").await.len(), 2);

    // A private one is natively a channel, has the line of one and takes the right of one.
    let native = MANAGER | Permissions::MANAGE_CHANNELS.bits();
    world.approve(native, json!([])).await;
    let secret = json!({"name": "secret", "type": 12});
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let secret = world.call_as(&other, "POST", &path, secret).await.body;
    let member = format!("{}/thread-members/{}", at(&secret), world.bot_id);
    let let_in = world.call_as(&other, "PUT", &member, Value::Null).await;
    assert_eq!(let_in.status, 204);
    world
        .ok("PATCH", &at(&secret), json!({"name": "done"}))
        .await;
    let lines = "SELECT COUNT(*) FROM admin_audit_log WHERE action = 'channel.thread_edit'";
    let lines: i64 = sqlx::query_scalar(lines)
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(lines, 2, "the two of the public thread");
}
