// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the audit log, listed or told live, keeps to itself.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::ids::MessageId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::hidden::closed_channel;
use super::member_edit::MODERATOR;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, now_ms, number};

const GUILD_MODERATION: u64 = 1 << 2;
const READER: i64 = MODERATOR | Permissions::VIEW_MODERATION_HISTORY.bits();

async fn log(world: &World) -> Vec<Value> {
    let path = format!("/guilds/{}/audit-logs?limit=100", world.guild);
    let log = world.get(&path).await;
    log["audit_log_entries"].as_array().unwrap().clone()
}

/// The entries told in the next few seconds, without the server's number.
async fn told(live: &mut Live) -> Vec<Value> {
    let mut told = Vec::new();
    let quiet = Duration::from_millis(2500);
    while let Ok(Some(frame)) = tokio::time::timeout(quiet, live.frame()).await {
        if frame["t"] == "GUILD_AUDIT_LOG_ENTRY_CREATE" {
            let mut entry = frame["d"].clone();
            entry.as_object_mut().unwrap().remove("guild_id");
            told.push(entry);
        }
    }
    told
}

#[tokio::test]
async fn a_deleted_persons_name_leaves_the_log() {
    let world = World::with("audit-deleted-name", READER).await;
    let nick = json!({"nick": "Realname Person"});
    world.ok("PATCH", &world.member_path(), nick).await;
    let member = world.app.member.id;
    world.app.store.delete_account(member).await.unwrap();
    let path = format!("/guilds/{}/audit-logs", world.guild);
    let log = world.get(&path).await;
    assert!(!log.to_string().contains("Realname"), "{log}");
    let native = world
        .native(
            &world.app.admin.token,
            "GET",
            "/reports/history",
            Value::Null,
        )
        .await;
    assert!(!native.to_string().contains("Realname"), "{native}");
}

#[tokio::test]
async fn live_entries_name_no_more_of_a_hidden_channel_than_the_list() {
    let rights = Permissions::VIEW_MODERATION_HISTORY.union(Permissions::MANAGE_SERVER);
    let world = World::with("audit-live-hidden", rights.bits()).await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    let hidden = closed_channel(&world).await;
    let id = Uuid::now_v7();
    let admin = world.app.admin.token.clone();
    let at = format!("/channels/{hidden}/messages");
    let said = json!({"id": id, "content": "psst"});
    world.native(&admin, "POST", &at, said).await;
    let store = &world.app.store;
    let member = world.app.member.id;
    store.delete_message(MessageId(id), member).await.unwrap();
    let path = format!("/channels/{hidden}");
    let renamed = json!({"name": "secret-name"});
    world.native(&admin, "PATCH", &path, renamed).await;
    let route = format!("{} to {hidden}", world.general_uuid);
    sqlx::query(
        "INSERT INTO moderation_audit_log (actor_id, subject_id, action, reason, created_at)
         VALUES (?, ?, 'voice_move', ?, ?)",
    )
    .bind(world.app.admin.id)
    .bind(member)
    .bind(&route)
    .bind(now_ms())
    .execute(&world.app.pool)
    .await
    .unwrap();
    // Only the owner sees the channel, and pinning one's own message is in no log.
    sqlx::query(
        "INSERT INTO moderation_audit_log
         (actor_id, subject_id, action, reason, created_at, channel_id, message_id)
         VALUES (?, ?, 'message_pin_changed', 'pinned', ?, ?, ?)",
    )
    .bind(world.app.admin.id)
    .bind(member)
    .bind(now_ms())
    .bind(Uuid::parse_str(&hidden).unwrap())
    .bind(id)
    .execute(&world.app.pool)
    .await
    .unwrap();

    let mut told = told(&mut live).await;
    told.sort_by_key(|one| std::cmp::Reverse(one["id"].as_str().unwrap().parse::<u64>().unwrap()));
    let mut listed = log(&world).await;
    listed.retain(|one| told.iter().any(|t| t["id"] == one["id"]));
    assert!(told.len() >= 5, "{told:?}");
    assert_eq!(told, listed);
    let all = json!(told).to_string();
    for word in ["staff", "secret-name", "psst"] {
        assert!(!all.contains(word), "{word}: {all}");
    }
    let of = |act: u64| {
        let found = told.iter().find(|one| one["action_type"] == act);
        found.unwrap_or_else(|| panic!("no {act} in {all}")).clone()
    };
    let moved = of(26);
    assert_eq!(moved["options"]["channel_id"], "0");
    assert_eq!(moved["target_id"], Value::Null);
    assert_eq!(
        of(74)["options"],
        json!({"channel_id": "0", "message_id": "0"})
    );
    assert_eq!(of(11)["target_id"], json!(number(&hidden)));
}

#[tokio::test]
async fn rights_taken_away_end_the_live_entries() {
    let world = World::with("audit-rights-gone", READER).await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    let path = format!("/bots/{}/permissions", world.bot_uuid);
    let admin = world.app.admin.token.clone();
    let plain = json!({"permissions": PLAIN});
    world.native(&admin, "PATCH", &path, plain).await;
    let nick = format!("/members/{}/nickname", world.app.member.id);
    let rob = json!({"nickname": "Rob"});
    world.native(&admin, "PUT", &nick, rob).await;
    assert_eq!(told(&mut live).await, [] as [Value; 0]);
}

/// The server's own changes need View Audit Log as much as Manage Server.
#[tokio::test]
async fn manage_server_alone_is_told_nothing() {
    let rights = PLAIN | Permissions::MANAGE_SERVER.bits();
    let world = World::with("audit-manage-only", rights).await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    world.app.create_role("Reds", 0).await;
    assert_eq!(told(&mut live).await, [] as [Value; 0]);
}
