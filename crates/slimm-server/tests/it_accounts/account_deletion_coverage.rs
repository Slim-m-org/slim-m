// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every column that points at a user has to have been thought about when an
//! account is deleted.
//!
//! This exists because four of them had not been. `saved_messages` was the
//! one that prompted the audit - its `ON DELETE CASCADE` reads like it covers
//! account deletion and does not, because deleting an account here is a
//! tombstone `UPDATE` setting `deleted_at`, never a row removal, so no
//! cascade ever fires. `poll_votes`, `user_blocks`,
//! `channel_notification_prefs` and `message_forwards.origin_author_id` were
//! all sitting in the same blind spot, and nothing would have said so.
//!
//! Deliberately schema-driven rather than source-reading. It asks the
//! migrated database which columns reference `users`, so a new table joins
//! this list the day it is created and fails until somebody records what
//! should happen to it. A test that grepped `account_deletion.rs` instead
//! could be satisfied by a comment, and would never notice a table nobody
//! had written a line about at all.
//!
//! It does not check that the decision is *carried out* - the behavioural
//! tests do that, one per case, in `account_anonymization.rs` and
//! `saved_messages.rs`. This checks only that a decision exists, which is
//! the part that was actually missing.

use slimm_server::config::Config;
use slimm_server::db;
use sqlx::{AssertSqlSafe, Row};

use crate::support;

mod decisions;

use decisions::{DECISIONS, OnDelete};

/// Every `(table, column)` in the migrated schema that holds a user id.
async fn user_references() -> Vec<(String, String)> {
    crate::user_columns::user_columns("slimm-deletion-coverage").await
}

#[tokio::test]
async fn every_user_reference_has_a_recorded_decision() {
    let found = user_references().await;
    let decided: Vec<(String, String)> = DECISIONS
        .iter()
        .map(|(t, c, _)| ((*t).to_owned(), (*c).to_owned()))
        .collect();

    let undecided: Vec<_> = found.iter().filter(|r| !decided.contains(r)).collect();
    assert!(
        undecided.is_empty(),
        "these columns point at a user and nothing says what happens to them \
         when that account is deleted: {undecided:?}\n\
         Add an entry to DECISIONS saying Purge, Anonymize, Keep or \
         CascadesFrom, and make account_deletion.rs do it. A foreign key is \
         not enough on its own: deleting an account is a tombstone UPDATE, so \
         ON DELETE CASCADE never fires."
    );
}

#[tokio::test]
async fn no_decision_names_a_column_that_no_longer_exists() {
    let found = user_references().await;
    let stale: Vec<_> = DECISIONS
        .iter()
        .filter(|(t, c, _)| !found.contains(&((*t).to_owned(), (*c).to_owned())))
        .map(|(t, c, _)| format!("{t}.{c}"))
        .collect();

    assert!(
        stale.is_empty(),
        "these decisions name columns the schema no longer has, so they are \
         recording a choice about nothing: {stale:?}"
    );
}

/// The first value a `CHECK (<column> IN ('a', 'b'))` allows, read out of the
/// table's own definition, so an enum-like column gets a value it accepts.
fn first_allowed_value(definition: &str, column: &str) -> Option<String> {
    let definition = definition.split_whitespace().collect::<Vec<_>>().join(" ");
    let needle = format!("{column} IN (");
    let after = &definition[definition.find(&needle)? + needle.len()..];
    let open = after.find('\'')? + 1;
    let close = open + after[open..].find('\'')?;
    Some(after[open..close].to_owned())
}

/// Seeds one row whose `column` is `user`, filling every other required
/// column with a value of its declared type. Foreign keys are off on this
/// connection, so the row needs no real parents: all that matters is that a
/// row pointing at the user exists before the account goes.
async fn seed_reference(
    conn: &mut sqlx::SqliteConnection,
    table: &str,
    column: &str,
    user: &[u8],
) -> Result<(), sqlx::Error> {
    let info = sqlx::query(AssertSqlSafe(format!("PRAGMA table_info({table})")))
        .fetch_all(&mut *conn)
        .await?;
    let definition: String =
        sqlx::query_scalar("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?")
            .bind(table)
            .fetch_one(&mut *conn)
            .await?;
    // Only a lone integer key is a rowid SQLite fills in; part of a composite key is not.
    let key_columns = info.iter().filter(|c| c.get::<i64, _>("pk") > 0).count();
    let mut names = Vec::new();
    let mut values: Vec<Vec<u8>> = Vec::new();
    let mut literals = Vec::new();
    for col in info {
        let name: String = col.get("name");
        let declared: String = col.get::<String, _>("type").to_uppercase();
        let integer_key =
            key_columns == 1 && col.get::<i64, _>("pk") > 0 && declared.contains("INT");
        // A WITHOUT ROWID key reads as nullable in table_info, yet refuses a NULL.
        let required = (col.get::<i64, _>("notnull") == 1 || col.get::<i64, _>("pk") > 0)
            && col.get::<Option<String>, _>("dflt_value").is_none();
        if name == column {
            names.push(name);
            literals.push("?".to_owned());
            values.push(user.to_vec());
        } else if required && !integer_key {
            names.push(name.clone());
            if declared.contains("BLOB") {
                literals.push("?".to_owned());
                let id = uuid::Uuid::now_v7();
                let is_hash = definition.contains(&format!("length({name}) = 32"));
                values.push(id.as_bytes().repeat(1 + usize::from(is_hash)));
            } else if declared.contains("INT") || declared.contains("REAL") {
                literals.push("1".to_owned());
            } else if let Some(allowed) = first_allowed_value(&definition, &name) {
                literals.push(format!("'{allowed}'"));
            } else {
                literals.push(format!("'{}'", uuid::Uuid::now_v7().simple()));
            }
        }
    }
    let sql = format!(
        "INSERT INTO {table} ({}) VALUES ({})",
        names.join(", "),
        literals.join(", ")
    );
    let mut insert = sqlx::query(AssertSqlSafe(sql));
    for value in &values {
        insert = insert.bind(value.as_slice());
    }
    insert.execute(&mut *conn).await.map(|_| ())
}

/// How many rows of `table` still name `user` in `column`.
async fn references(pool: &sqlx::SqlitePool, table: &str, column: &str, user: &[u8]) -> i64 {
    sqlx::query_scalar(AssertSqlSafe(format!(
        "SELECT count(*) FROM {table} WHERE {column} = ?"
    )))
    .bind(user)
    .fetch_one(pool)
    .await
    .expect("count")
}

/// A recorded decision is a promise, and this is the test that it is kept.
///
/// `user_totp_factors`, `totp_recovery_codes` and `totp_challenges` all said
/// `Purge` here from the day they were added, and `delete_account` deleted
/// none of them: the secret outlived the account. The two tests above could
/// not see that, because they check a decision exists and stop there.
#[tokio::test]
async fn every_purge_and_anonymize_decision_is_carried_out() {
    use sqlx::ConnectOptions;
    use std::str::FromStr;

    let (path, _guard) = support::TestDbGuard::new("slimm-deletion-carried-out");
    let config = Config {
        port: 0,
        database_path: path.clone(),
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    let store = slimm_server::store::Store::new(pool.clone());
    // Somebody has to be left, or deleting the only account takes a different path.
    let stays = store
        .create_user("stays", "Stays")
        .await
        .expect("bystander");
    store
        .bootstrap_deployment(stays.id)
        .await
        .expect("an administrator stays");
    let leaver = store.create_user("leaver", "Leaver").await.expect("leaver");
    let user = leaver.id.0.as_bytes().to_vec();

    let mut seeder = sqlx::sqlite::SqliteConnectOptions::from_str(&format!("sqlite://{path}"))
        .expect("seeder options")
        .foreign_keys(false)
        .connect()
        .await
        .expect("seeder connection");

    let mut checked = Vec::new();
    let mut unseeded = Vec::new();
    for (table, column, decision) in DECISIONS {
        if !matches!(decision, OnDelete::Purge | OnDelete::Anonymize) {
            continue;
        }
        match seed_reference(&mut seeder, table, column, &user).await {
            Ok(()) => checked.push((*table, *column)),
            Err(err) => unseeded.push(format!("{table}.{column}: {err}")),
        }
    }
    drop(seeder);
    assert!(
        unseeded.is_empty(),
        "these references could not be given a row to test with, so a table is \
         going unchecked; teach seed_reference the constraint that refused it: {unseeded:#?}"
    );

    // A seed that did not land would make every check below pass on nothing.
    for (table, column) in &checked {
        let seeded = references(&pool, table, column, &user).await;
        assert!(seeded > 0, "{table}.{column} has no row to check");
    }

    store.delete_account(leaver.id).await.expect("delete");

    let mut survivors = Vec::new();
    for (table, column) in &checked {
        if references(&pool, table, column, &user).await > 0 {
            survivors.push(format!("{table}.{column}"));
        }
    }
    assert!(
        survivors.is_empty(),
        "these still point at the account after it was deleted, although \
         DECISIONS says each is purged or anonymized: {survivors:?}"
    );
}

/// A published theme outlives its author, so neither the display name column
/// nor the `author` field inside the stored document may keep naming them.
#[tokio::test]
async fn a_deleted_authors_themes_name_nobody() {
    let (path, _guard) = support::TestDbGuard::new("slimm-deletion-theme-author");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    let store = slimm_server::store::Store::new(pool.clone());
    let stays = store.create_user("stays", "Stays").await.expect("stays");
    store
        .bootstrap_deployment(stays.id)
        .await
        .expect("an administrator stays");
    let leaver = store.create_user("leaver", "Leaver").await.expect("leaver");
    let doc = r#"{"format":"slimm-theme","name":"Dusk","author":"Leaver"}"#;
    let theme = store
        .publish_space_theme(leaver.id, "Leaver", "Dusk", doc, None)
        .await
        .expect("publish")
        .expect("room in the store");

    store.delete_account(leaver.id).await.expect("delete");

    let kept = store
        .space_theme(theme.id)
        .await
        .expect("read")
        .expect("the theme stays");
    assert_eq!(kept.author_id, None);
    assert_eq!(kept.author_name, "");
    let kept_doc: serde_json::Value = serde_json::from_str(&kept.doc).expect("doc is json");
    assert!(
        kept_doc.get("author").is_none(),
        "doc still names: {}",
        kept.doc
    );
    assert_eq!(kept_doc["name"], "Dusk");
}
