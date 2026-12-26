// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Migration 0400 on a Space that is in the middle of a copy from Discord.

use sqlx::migrate::Migrator;

use crate::support;

const VERSION: i64 = 400;

async fn migrate(pool: &sqlx::SqlitePool, through: i64) {
    let mut some = Migrator::new(std::path::Path::new("./migrations"))
        .await
        .unwrap();
    some.migrations = some
        .iter()
        .filter(|one| one.version <= through)
        .cloned()
        .collect();
    some.run(pool).await.unwrap();
}

#[tokio::test]
async fn a_copy_from_discord_goes_on_as_it_was() {
    let (pool, _guard) = support::migration_db::empty_pool("slack-migration").await;
    migrate(&pool, VERSION - 1).await;
    sqlx::raw_sql(
        "INSERT INTO users (id, username, display_name, created_at) VALUES
             (x'01', 'vouched', 'V', 1), (x'02', 'linked', 'L', 1), (x'03', 'copied', 'C', 1);
         INSERT INTO imported_people (user_id, snowflake, display_name) VALUES (x'03', 77, 'C');
         INSERT INTO discord_vouched (snowflake, user_id, created_at) VALUES (11, x'01', 5), (12, x'02', 6);
         INSERT INTO linked_accounts (user_id, provider, external_id, username, linked_at)
             VALUES (x'02', 'discord', '99', 'l', 1);
         INSERT INTO discord_imports (id, state, phase, created_at, updated_at)
             VALUES (x'0a', 'running', 'history', 1, 1);",
    )
    .execute(&pool)
    .await
    .unwrap();
    let people = "SELECT hex(user_id), external_id FROM discord_people ORDER BY user_id";
    let before: Vec<(String, String)> = sqlx::query_as(people).fetch_all(&pool).await.unwrap();
    assert_eq!(before.len(), 2);

    migrate(&pool, VERSION).await;

    let after: Vec<(String, String)> = sqlx::query_as(people).fetch_all(&pool).await.unwrap();
    assert_eq!(after, before);
    let kept: Vec<(i64, i64, String)> =
        sqlx::query_as("SELECT snowflake, created_at, origin FROM discord_vouched ORDER BY 1")
            .fetch_all(&pool)
            .await
            .unwrap();
    let discord = "discord".to_owned();
    assert_eq!(kept, [(11, 5, discord.clone()), (12, 6, discord.clone())]);
    let copy: (String, String, String) = sqlx::query_as(
        "SELECT i.state, i.origin, p.origin FROM discord_imports i, imported_people p",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(copy, ("running".to_owned(), discord.clone(), discord));
}
