// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Migration 0225 against real data: an existing `@everyone` role gains
//! CHANGE_NICKNAME without losing what it had, and other roles are left alone.

use std::path::Path;

use slimm_server::permissions::Permissions;
use sqlx::migrate::Migrator;

use crate::support;
const VERSION: i64 = 225;

async fn migrator() -> Migrator {
    Migrator::new(Path::new("./migrations"))
        .await
        .expect("resolve migrations")
}

#[tokio::test]
async fn an_existing_everyone_role_gains_change_nickname_and_other_roles_do_not() {
    let (pool, _guard) = support::migration_db::empty_pool("slimm-change-nickname-migration").await;
    let mut before = migrator().await;
    before.migrations = before
        .iter()
        .filter(|m| m.version < VERSION)
        .cloned()
        .collect();
    before.run(&pool).await.expect("migrate to 0224");
    let held = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    sqlx::query(
        "INSERT INTO roles (id, name, permissions, is_everyone, created_at) VALUES
         (x'01010101010101010101010101010101', '@everyone', ?1, 1, 1),
         (x'02020202020202020202020202020202', 'Mod', ?1, 0, 2)",
    )
    .bind(held.bits())
    .execute(&pool)
    .await
    .expect("seed roles");

    let mut through = migrator().await;
    through.migrations = through
        .iter()
        .filter(|m| m.version <= VERSION)
        .cloned()
        .collect();
    through.run(&pool).await.expect("apply 0225");

    let bits = |name: &'static str| {
        let pool = pool.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT permissions FROM roles WHERE name = ?1")
                .bind(name)
                .fetch_one(&pool)
                .await
                .expect("read role bits")
        }
    };
    assert_eq!(
        bits("@everyone").await,
        held.union(Permissions::CHANGE_NICKNAME).bits()
    );
    assert_eq!(bits("Mod").await, held.bits());
}

#[tokio::test]
async fn a_new_space_gives_everyone_change_nickname() {
    let (store, _guard) = support::overwrite_harness::new_store("slimm-change-nickname-new").await;
    let member = support::overwrite_harness::register(&store, "nia").await;
    let id = slimm_server::ids::UserId(member.1.parse().unwrap());
    let held = store.base_permissions(id).await.unwrap();
    assert!(held.contains(Permissions::CHANGE_NICKNAME));
}
