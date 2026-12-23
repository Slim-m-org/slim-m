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
/// What happens to a user-referencing column when that user's account goes.
#[derive(Debug, Clone, Copy, PartialEq)]
enum OnDelete {
    /// The row is removed: it is the person's own data and nobody else's.
    Purge,
    /// The row stays and the id is nulled: it is content other people can
    /// still see, and removing it would take their conversation with it.
    Anonymize,
    /// The row stays untouched, for a reason that has to be written down.
    Keep(&'static str),
    /// Nothing to do here: a cascade from a table that *is* purged already
    /// takes it, so naming it again would be dead code.
    CascadesFrom(&'static str),
}

const BLOCKER_OWNS: &str =
    "the blocker's own choice, which keeps hiding what the deleted account left behind";
const NOBODYS_ACCOUNT: &str =
    "the account of a deleted webhook, never a person's; its messages keep its number";
const KEPT_FOR_BLOCKERS: &str = "written by the deletion itself, only while a member still \
     blocks the account, and dropped with the last block";

const STAMP_ROW: &str =
    "swept 24 h after it is made; a reported row stays while its report is open";

/// The decision for every column in the schema that references `users`.
///
/// Adding a table with a user reference and not adding it here fails the
/// test below. That is the whole point: the failure is the prompt to decide,
/// and the entry is the record that somebody did.
const DECISIONS: &[(&str, &str, OnDelete)] = &[
    ("account_purges", "user_id", OnDelete::Purge),
    ("web_app_saves", "user_id", OnDelete::Purge),
    ("web_app_store", "user_id", OnDelete::Purge),
    (
        "module_data_purges",
        "user_id",
        OnDelete::Keep("pending until the modules' data is purged, then dropped by the sweep"),
    ),
    (
        "access_tokens",
        "user_id",
        OnDelete::CascadesFrom("devices"),
    ),
    ("app_surfaces", "created_by", OnDelete::Anonymize),
    (
        "blocked_author_canvas_objects",
        "author_id",
        OnDelete::Keep(KEPT_FOR_BLOCKERS),
    ),
    (
        "blocked_author_messages",
        "author_id",
        OnDelete::Keep(KEPT_FOR_BLOCKERS),
    ),
    (
        "message_repost_authors",
        "author_id",
        OnDelete::Keep(
            "an id with no profile, so a blocker's block keeps covering a bot's re-post of the account",
        ),
    ),
    ("attachments", "original_uploaded_by", OnDelete::Anonymize),
    ("attachment_uploaders", "uploaded_by", OnDelete::Purge),
    ("bot_command_registrations", "bot_user_id", OnDelete::Purge),
    ("bot_commands", "bot_user_id", OnDelete::Purge),
    ("bot_ui_entries", "bot_user_id", OnDelete::Purge),
    ("bot_tokens", "bot_user_id", OnDelete::Purge),
    ("discord_bot_rights", "user_id", OnDelete::Purge),
    ("bot_tokens", "created_by", OnDelete::Anonymize),
    ("call_records", "caller_id", OnDelete::Anonymize),
    ("call_transcript_lines", "speaker_id", OnDelete::Purge),
    ("call_transcript_marks", "author_id", OnDelete::Purge),
    ("call_transcripts", "started_by", OnDelete::Anonymize),
    ("canvas_audit_log", "actor_id", OnDelete::Anonymize),
    ("canvas_comment_mentions", "user_id", OnDelete::Purge),
    ("canvas_comments", "author_id", OnDelete::Anonymize),
    ("canvas_media_slots", "user_id", OnDelete::Purge),
    ("canvas_object_locks", "locked_by", OnDelete::Anonymize),
    ("canvas_objects", "author_id", OnDelete::Anonymize),
    ("canvas_ops", "actor_id", OnDelete::Anonymize),
    (
        "canvas_ops",
        "clear_author_id",
        OnDelete::Keep(
            "the scope of a past clear, swept with the op log; nulling it would \
             turn a clear of one person's strokes into a clear of the whole canvas \
             on replay, and the id names only the tombstone",
        ),
    ),
    ("canvas_tile_scenes", "ran_by", OnDelete::Anonymize),
    ("code_runs", "ran_by", OnDelete::Anonymize),
    ("category_mutes", "user_id", OnDelete::Purge),
    ("channel_notification_prefs", "user_id", OnDelete::Purge),
    ("channels", "room_owner_id", OnDelete::Anonymize),
    ("thread_members", "user_id", OnDelete::Purge),
    ("private_threads", "made_by", OnDelete::Anonymize),
    ("custom_emoji", "uploader_id", OnDelete::Anonymize),
    ("custom_emoji", "bot_id", OnDelete::Purge),
    ("soundboard_clips", "uploader_id", OnDelete::Anonymize),
    ("screen_stamps", "sender_id", OnDelete::Keep(STAMP_ROW)),
    ("screen_stamps", "target_id", OnDelete::Keep(STAMP_ROW)),
    ("data_exports", "user_id", OnDelete::Purge),
    ("debug_logs", "user_id", OnDelete::Purge),
    ("space_themes", "author_id", OnDelete::Anonymize),
    ("devices", "user_id", OnDelete::Purge),
    ("trial_accounts", "user_id", OnDelete::Purge),
    (
        "dm_channels",
        "user_a",
        OnDelete::Keep(
            "deleting the row drops the DM channel and cascades its messages, \
             destroying the other participant's own history - the opposite of \
             anonymizing content that stays visible",
        ),
    ),
    (
        "dm_channels",
        "user_b",
        OnDelete::Keep("the other half of the same pair; see user_a"),
    ),
    ("admin_audit_log", "actor_id", OnDelete::Anonymize),
    ("dm_hides", "user_id", OnDelete::Purge),
    ("group_dm_members", "user_id", OnDelete::Purge),
    ("group_dm_members", "added_by", OnDelete::Anonymize),
    ("interactions", "bot_id", OnDelete::Purge),
    ("interactions", "clicker_id", OnDelete::Purge),
    ("invite_redemptions", "user_id", OnDelete::Purge),
    (
        "installed_modules",
        "bot_user_id",
        OnDelete::Keep(
            "a module's own principal, not a person; scheduled runs skip a deleted principal, and its past posts stay attributed",
        ),
    ),
    ("invites", "created_by", OnDelete::Anonymize),
    ("member_roles", "user_id", OnDelete::Purge),
    ("member_nicknames", "set_by", OnDelete::Anonymize),
    ("member_nicknames", "user_id", OnDelete::Purge),
    ("member_timeouts", "issued_by", OnDelete::Anonymize),
    (
        "member_timeouts",
        "user_id",
        OnDelete::Keep(
            "a timeout lapses by arithmetic at read time and its subject is \
             gone; the row is moderation history about the deployment rather \
             than the person's own data",
        ),
    ),
    ("pending_members", "user_id", OnDelete::Purge),
    ("link_handoffs", "user_id", OnDelete::Purge),
    ("link_states", "user_id", OnDelete::Purge),
    ("linked_accounts", "user_id", OnDelete::Purge),
    ("message_forwards", "origin_author_id", OnDelete::Anonymize),
    ("message_command_causes", "user_id", OnDelete::Purge),
    ("message_mentions", "user_id", OnDelete::Purge),
    ("message_ops", "actor_id", OnDelete::Anonymize),
    ("messages", "author_id", OnDelete::Anonymize),
    ("moderation_audit_log", "actor_id", OnDelete::Anonymize),
    (
        "moderation_audit_log",
        "subject_id",
        OnDelete::Keep("an audit log of what was done, kept for accountability"),
    ),
    (
        "notification_schedule_allowed_channels",
        "user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_allowed_users",
        "user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_allowed_users",
        "allowed_user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_days",
        "user_id",
        OnDelete::CascadesFrom("notification_schedules"),
    ),
    ("notification_schedules", "user_id", OnDelete::Purge),
    ("password_reset_codes", "issued_by", OnDelete::Anonymize),
    ("password_reset_codes", "user_id", OnDelete::Purge),
    ("pinned_messages", "pinned_by", OnDelete::Anonymize),
    (
        "poll_rankings",
        "user_id",
        OnDelete::CascadesFrom("poll_votes"),
    ),
    ("poll_votes", "user_id", OnDelete::Purge),
    ("polls", "created_by", OnDelete::Anonymize),
    ("reactions", "user_id", OnDelete::Purge),
    ("read_states", "user_id", OnDelete::Purge),
    ("reports", "reporter_id", OnDelete::Anonymize),
    ("reports", "resolved_by", OnDelete::Anonymize),
    ("reports", "snapshot_author_id", OnDelete::Anonymize),
    ("login_throttle", "user_id", OnDelete::Purge),
    ("roles", "managed_bot_id", OnDelete::Anonymize),
    ("saved_messages", "user_id", OnDelete::Purge),
    ("sessions", "user_id", OnDelete::CascadesFrom("devices")),
    ("discord_commands", "bot_id", OnDelete::Purge),
    ("voice_silences", "set_by", OnDelete::Anonymize),
    ("voice_silences", "user_id", OnDelete::Purge),
    ("space_removals", "removed_by", OnDelete::Anonymize),
    (
        "space_removals",
        "user_id",
        OnDelete::Keep("the removal is about them and outlives the account"),
    ),
    (
        "space_settings",
        "welcome_author_id",
        OnDelete::Keep("the system welcome principal, never a person's account"),
    ),
    (
        "space_settings",
        "setup_claimed_by",
        OnDelete::Keep(
            "only decides who is offered the one-time setup; a tombstoned id \
             names nobody and matches no signed-in admin",
        ),
    ),
    (
        "space_settings",
        "owner_id",
        OnDelete::Keep(
            "the Space's, not the person's: ownership passes on to the next \
             owner in the same transaction (store::space_owner::hand_on_owner)",
        ),
    ),
    ("totp_challenges", "user_id", OnDelete::Purge),
    ("totp_recovery_codes", "user_id", OnDelete::Purge),
    ("user_blocks", "blocked_id", OnDelete::Keep(BLOCKER_OWNS)),
    ("user_blocks", "blocker_id", OnDelete::Purge),
    ("user_totp_factors", "user_id", OnDelete::Purge),
    ("username_collision_renames", "user_id", OnDelete::Purge),
    ("user_favorites", "user_id", OnDelete::Purge),
    ("user_notes", "author_id", OnDelete::Purge),
    (
        "user_notes",
        "subject_id",
        OnDelete::Keep("somebody else's note about them, and theirs to keep"),
    ),
    ("users", "id", OnDelete::Keep("the tombstone itself")),
    ("voice_call_events", "user_id", OnDelete::Purge),
    ("voice_sessions", "user_id", OnDelete::Purge),
    ("voice_notify_prefs", "user_id", OnDelete::Purge),
    ("watch_sessions", "bot_user_id", OnDelete::Purge),
    ("watch_sessions", "controller_user_id", OnDelete::Anonymize),
    (
        "discord_imports",
        "owner_id",
        OnDelete::Keep("Discord's number of that server's owner, not an account here"),
    ),
    ("discord_imports", "started_by", OnDelete::Anonymize),
    ("discord_claim_codes", "issued_by", OnDelete::Purge),
    ("discord_members", "user_id", OnDelete::Purge),
    ("discord_vouched", "user_id", OnDelete::Purge),
    ("discord_thread_members", "user_id", OnDelete::Purge),
    ("discord_removals", "started_by", OnDelete::Anonymize),
    ("imported_people", "user_id", OnDelete::Purge),
    (
        "imported_people_claims",
        "imported_id",
        OnDelete::CascadesFrom("imported_people_claims.user_id"),
    ),
    ("imported_people_claims", "user_id", OnDelete::Purge),
    (
        "retired_webhooks",
        "user_id",
        OnDelete::Keep(NOBODYS_ACCOUNT),
    ),
    ("webhooks", "created_by", OnDelete::Anonymize),
    ("webhooks", "token_issued_by", OnDelete::Anonymize),
    ("webhooks", "user_id", OnDelete::Purge),
    ("ws_tickets", "user_id", OnDelete::CascadesFrom("devices")),
];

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
                values.push(uuid::Uuid::now_v7().as_bytes().to_vec());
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
