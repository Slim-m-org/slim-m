// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names the server built from an account go with it: a bot's own role and a room's name,
//! in the role list and in the admin log. Names other people typed stay.

use crate::support;

use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;

async fn new_space(name: &str) -> (Store, sqlx::SqlitePool, UserId, support::TestDbGuard) {
    let (path, guard) = support::TestDbGuard::new(name);
    let config = slimm_server::config::Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate");
    let store = Store::new(pool.clone());
    let admin = store
        .create_account("root", "Root", "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    (store, pool, admin.id, guard)
}

async fn log(store: &Store, admin: UserId, action: &str, target: &str, name: &str) {
    let detail = serde_json::json!({ "name": name }).to_string();
    store
        .record_admin_change(admin, action, Some(target), &detail)
        .await
        .unwrap();
}

async fn details(pool: &sqlx::SqlitePool) -> Vec<String> {
    sqlx::query_scalar("SELECT detail FROM admin_audit_log ORDER BY id")
        .fetch_all(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_deleted_bots_role_goes_or_loses_its_name() {
    let (store, pool, admin, _guard) = new_space("slimm-anon-bot-role").await;
    let mut roles = Vec::new();
    for (username, name) in [("alone", "Alone"), ("shared", "Shared")] {
        let bot = store
            .create_bot(username, name, Permissions::MANAGE_MESSAGES, admin)
            .await
            .unwrap()
            .bot
            .user_id;
        let role = store.role_for_bot(bot).await.unwrap().unwrap().id;
        log(&store, admin, "role.update", &role.to_string(), "Typed").await;
        roles.push((bot, role));
    }
    let (alone, gone) = roles[0];
    let (shared, kept) = roles[1];
    store.assign_role(admin, kept).await.unwrap();

    let removed = store.delete_account(alone).await.unwrap();
    let renamed = store.delete_account(shared).await.unwrap();

    assert!(store.role(gone).await.unwrap().is_none());
    assert!(removed.bot_role.unwrap().1.is_none());
    let role = store.role(kept).await.unwrap().unwrap();
    assert_eq!((role.name.as_str(), role.managed_bot_id), ("Bot", None));
    assert_eq!(renamed.bot_role.unwrap().1.unwrap().name, "Bot");
    let typed = r#"{"name":"Typed"}"#;
    assert_eq!(details(&pool).await, [typed, typed]);
}

#[tokio::test]
async fn a_name_somebody_typed_for_a_bots_role_stays_when_the_bot_goes() {
    let (store, pool, admin, _guard) = new_space("slimm-anon-bot-role-typed").await;
    let bot = store
        .create_bot("kept", "Kept Bot", Permissions::MANAGE_MESSAGES, admin)
        .await
        .unwrap()
        .bot
        .user_id;
    let role = store.role_for_bot(bot).await.unwrap().unwrap().id;
    sqlx::query("UPDATE roles SET name = 'Helpers' WHERE id = ?")
        .bind(role)
        .execute(&pool)
        .await
        .unwrap();
    log(&store, admin, "role.update", &role.to_string(), "Helpers").await;
    store.assign_role(admin, role).await.unwrap();

    let deleted = store.delete_account(bot).await.unwrap();

    let now = store.role(role).await.unwrap().unwrap();
    assert_eq!((now.name.as_str(), now.managed_bot_id), ("Helpers", None));
    assert_eq!(deleted.bot_role.unwrap().1.unwrap().name, "Helpers");
    assert_eq!(details(&pool).await, [r#"{"name":"Helpers"}"#]);
}

#[tokio::test]
async fn the_admin_log_forgets_a_deleted_owners_room_name() {
    let (store, pool, admin, _guard) = new_space("slimm-anon-room-admin-log").await;
    let ben = store
        .create_account("ben", "Ben", "not-a-real-hash")
        .await
        .unwrap();
    let lobby = store.create_channel("lobby", "voice").await.unwrap();
    store
        .open_voice_room(&lobby, ben.id, "Ben's room")
        .await
        .unwrap();
    let room: slimm_server::ids::ChannelId =
        sqlx::query_scalar("SELECT id FROM channels WHERE room_owner_id = ?")
            .bind(ben.id)
            .fetch_one(&pool)
            .await
            .unwrap();
    log(
        &store,
        admin,
        "channel.update",
        &room.to_string(),
        "Ben's room",
    )
    .await;
    log(&store, admin, "channel.update", "another", "Ben's room").await;

    store.delete_account(ben.id).await.unwrap();

    assert_eq!(details(&pool).await, ["{}", r#"{"name":"Ben's room"}"#]);
}

#[tokio::test]
async fn the_migration_renames_unheld_roles_of_bots_already_deleted() {
    let (store, pool, admin, _guard) = new_space("slimm-anon-bot-role-backfill").await;
    let bot = store
        .create_bot("old", "Old Bot", Permissions::MANAGE_MESSAGES, admin)
        .await
        .unwrap()
        .bot
        .user_id;
    let role = store.role_for_bot(bot).await.unwrap().unwrap().id;
    log(&store, admin, "role.update", &role.to_string(), "Earlier").await;
    let renamed = store
        .create_bot("kept", "Kept Bot", Permissions::MANAGE_MESSAGES, admin)
        .await
        .unwrap()
        .bot
        .user_id;
    let by_hand = store.role_for_bot(renamed).await.unwrap().unwrap().id;
    sqlx::query("UPDATE roles SET name = 'Helpers' WHERE id = ?")
        .bind(by_hand)
        .execute(&pool)
        .await
        .unwrap();
    log(
        &store,
        admin,
        "role.update",
        &by_hand.to_string(),
        "Helpers",
    )
    .await;
    // What an earlier deletion left behind.
    for sql in [
        "UPDATE roles SET managed_bot_id = NULL WHERE managed_bot_id = ?",
        "DELETE FROM member_roles WHERE user_id = ?",
        "UPDATE users SET deleted_at = 1 WHERE id = ?",
    ] {
        for id in [bot, renamed] {
            sqlx::query(sql).bind(id).execute(&pool).await.unwrap();
        }
    }
    // One connection, so the migration sees the index gone.
    let mut conn = pool.acquire().await.unwrap();
    for sql in [
        "DROP INDEX admin_audit_log_named",
        include_str!("../../migrations/0249_deleted_bot_role_names.sql"),
    ] {
        sqlx::raw_sql(sql).execute(&mut *conn).await.unwrap();
    }
    drop(conn);

    assert_eq!(store.role(role).await.unwrap().unwrap().name, "Bot");
    let by_hand = store.role(by_hand).await.unwrap().unwrap();
    assert_eq!(by_hand.name, "Helpers");
    assert_eq!(details(&pool).await, ["{}", r#"{"name":"Helpers"}"#]);
}
