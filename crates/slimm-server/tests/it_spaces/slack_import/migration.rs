// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the migrations for Slack make of a Space that has copied before.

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

#[tokio::test]
async fn links_from_before_slack_stay_as_they_were() {
    let (pool, _guard) = support::migration_db::empty_pool("slack-link-migration").await;
    migrate(&pool, 419).await;
    let state = "s".repeat(43);
    sqlx::raw_sql(sqlx::AssertSqlSafe(format!(
        "INSERT INTO users (id, username, display_name, created_at) VALUES
             (x'01', 'vouched', 'V', 1), (x'02', 'linked', 'L', 1), (x'03', 'copied', 'C', 1);
         INSERT INTO imported_people (user_id, snowflake, display_name, origin, guilds)
             VALUES (x'03', 77, 'C', 'slack', '[5]');
         INSERT INTO discord_vouched (snowflake, user_id, created_at, origin)
             VALUES (11, x'01', 5, 'slack'), (12, x'02', 6, 'discord'), (13, x'02', 7, 'slack');
         INSERT INTO linked_accounts (user_id, provider, external_id, username, linked_at, share_activity)
             VALUES (x'02', 'discord', '99', 'l', 1, 0), (x'01', 'steam', '42', 'v', 2, 1);
         INSERT INTO link_states VALUES ('{state}', x'01', 'discord', 9);
         INSERT INTO link_handoffs (handoff_hash, user_id, provider, external_id, username, expires_at)
             VALUES ('{state}', x'01', 'steam', '42', 'v', 9);"
    )))
    .execute(&pool)
    .await
    .unwrap();
    let all = async || {
        let mut rows: Vec<(String, String, String, i64)> = Vec::new();
        for sql in [
            "SELECT 'person', hex(user_id), external_id, 0 FROM discord_people ORDER BY 2, 3",
            "SELECT provider, external_id, username, share_activity FROM linked_accounts ORDER BY 1",
            "SELECT provider, state, hex(user_id), expires_at FROM link_states",
            "SELECT provider, external_id, username, expires_at FROM link_handoffs",
        ] {
            rows.extend(sqlx::query_as(sql).fetch_all(&pool).await.unwrap());
        }
        rows
    };
    let before = all().await;
    assert_eq!(before.len(), 7, "{before:?}");

    migrate(&pool, 420).await;

    assert_eq!(all().await, before);
    let unknown = "SELECT workspace FROM imported_people";
    let workspace: Option<i64> = sqlx::query_scalar(unknown).fetch_one(&pool).await.unwrap();
    assert_eq!(workspace, None);
}
