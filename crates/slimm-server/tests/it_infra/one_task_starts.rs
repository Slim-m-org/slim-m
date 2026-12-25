// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The starts that only migrate or only check a database, run as the real binary.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::ids::MessageId;
use slimm_server::store::{NewMessage, Store};

use crate::support;

const NEWEST: &str = "SELECT MAX(version) FROM _sqlx_migrations";

struct Place {
    dir: PathBuf,
    _guard: support::TestDirGuard,
}

impl Place {
    fn new(name: &str) -> Self {
        let (dir, guard) = support::TestDirGuard::new(name);
        std::fs::create_dir_all(dir.join("data")).unwrap();
        Self { dir, _guard: guard }
    }

    async fn with_database(name: &str) -> Self {
        let place = Self::new(name);
        place.run("PRAGMA user_version = 0").await;
        place
    }

    fn database(&self) -> PathBuf {
        self.dir.join("data/slimm.db")
    }

    async fn pool(&self) -> sqlx::SqlitePool {
        let config = Config {
            database_path: self.database().to_string_lossy().into_owned(),
            ..Config::default()
        };
        slimm_server::db::connect(&config).await.unwrap()
    }

    async fn run(&self, sql: &'static str) {
        let pool = self.pool().await;
        sqlx::query(sql).execute(&pool).await.unwrap();
        pool.close().await;
    }

    /// Whether the start with `setting` ended well, and what it said.
    fn start(&self, settings: &[(&str, &str)]) -> (bool, String) {
        let output = self.output(settings);
        let said = String::from_utf8_lossy(&output.stderr).into_owned();
        (output.status.success(), said)
    }

    fn output(&self, settings: &[(&str, &str)]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_slimm-server"))
            .env_clear()
            .env("SLIMM_DATABASE_PATH", self.database())
            .env("SLIMM_ATTACHMENTS_DIR", self.dir.join("media"))
            .env("SLIMM_LOG_DIR", self.dir.join("logs"))
            .envs(settings.iter().copied())
            .output()
            .unwrap()
    }

    fn files(&self) -> BTreeMap<PathBuf, Vec<u8>> {
        let files = std::fs::read_dir(self.dir.join("data")).unwrap();
        files
            .map(|file| file.unwrap().path())
            .map(|path| (path.clone(), std::fs::read(&path).unwrap()))
            .collect()
    }
}

const CHECK: [(&str, &str); 1] = [("SLIMM_CHECK", "1")];
const MIGRATE: [(&str, &str); 1] = [("SLIMM_MIGRATE", "only")];

/// The one line a good check prints.
fn checked(place: &Place) -> Value {
    let before = place.files();
    let output = place.output(&CHECK);
    let said = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success(), "{said}");
    assert!(place.files() == before, "a file changed or was added");
    assert!(!place.dir.join("logs").exists() && !place.dir.join("media").exists());
    let line = String::from_utf8(output.stdout).unwrap();
    assert_eq!(line.lines().count(), 1, "{line}");
    serde_json::from_str(&line).unwrap()
}

/// With an account, a channel and two messages, one of them deleted.
async fn lived_in(name: &str) -> Place {
    let place = Place::new(name);
    let pool = place.pool().await;
    let store = Store::new(pool.clone());
    let (ann, _) = support::app::register_id_token(&store, "ann").await;
    let channel = store.list_channels().await.unwrap()[0].id;
    for content in ["Tea?", "Milk?"] {
        let message = NewMessage::plain(channel, ann, MessageId::generate(), content);
        let sent = store.send_message(message).await.unwrap().message;
        if content == "Milk?" {
            store.delete_message(sent.id, ann).await.unwrap();
        }
    }
    store.close().await;
    pool.close().await;
    place
}

#[tokio::test]
async fn a_good_database_passes_and_not_a_byte_changes() {
    let empty = Place::with_database("slimm-check-good").await;
    let found = checked(&empty);
    assert_eq!(
        (&found["ok"], &found["messages"]),
        (&json!(true), &json!(0))
    );
    assert_eq!(found["session"], false, "nobody has an account yet");

    let place = lived_in("slimm-check-lived-in").await;
    let found = checked(&place);
    let pool = place.pool().await;
    let newest: i64 = sqlx::query_scalar(NEWEST).fetch_one(&pool).await.unwrap();
    pool.close().await;
    let version = env!("CARGO_PKG_VERSION");
    let all = json!({"ok": true, "version": version, "schema": newest, "messages": 2, "session": true, "message": true});
    assert_eq!(found, all);
}

/// Whole and with the right schema, and still nobody could sign in or write.
#[tokio::test]
async fn a_sign_in_or_a_message_that_does_not_work_fails_the_check() {
    let cases = [
        (
            "CREATE TRIGGER t BEFORE INSERT ON access_tokens BEGIN SELECT RAISE(ABORT, 'no'); END",
            "signing in",
        ),
        (
            "CREATE TRIGGER t BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT, 'no'); END",
            "writing a message",
        ),
    ];
    for (sql, why) in cases {
        let place = lived_in("slimm-check-trial").await;
        place.run(sql).await;
        let before = place.files();
        let (is_good, said) = place.start(&CHECK);
        assert!(!is_good && said.contains(why), "{sql}: {said}");
        assert!(place.files() == before, "{sql}");
    }
}

#[tokio::test]
async fn a_database_somebody_has_open_is_left_alone() {
    let place = lived_in("slimm-check-in-use").await;
    let pool = place.pool().await;
    sqlx::query("PRAGMA user_version = 7")
        .execute(&pool)
        .await
        .unwrap();
    let (is_good, said) = place.start(&CHECK);
    assert!(!is_good && said.contains("is open"), "{said}");
    pool.close().await;
}

#[tokio::test]
async fn a_check_reads_what_is_still_in_the_log_of_an_open_database() {
    let place = Place::with_database("slimm-check-open").await;
    let pool = place.pool().await;
    sqlx::query("INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) VALUES (999999, 'later', 1, x'00', 0)")
        .execute(&pool)
        .await
        .unwrap();
    let (is_good, said) = place.start(&CHECK);
    assert!(!is_good && said.contains("999999"), "{said}");
    pool.close().await;
}

#[tokio::test]
async fn a_schema_that_is_older_changed_or_newer_fails_the_check() {
    let cases = [
        (
            "DELETE FROM _sqlx_migrations WHERE version = (SELECT MAX(version) FROM _sqlx_migrations)",
            "SLIMM_MIGRATE=only",
        ),
        (
            "UPDATE _sqlx_migrations SET checksum = x'00' WHERE version = 1",
            "migration 1 is not",
        ),
        (
            "INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) VALUES (999999, 'later', 1, x'00', 0)",
            "newer version",
        ),
        (
            "UPDATE _sqlx_migrations SET success = 0 WHERE version = 1",
            "not finished",
        ),
    ];
    for (sql, why) in cases {
        let place = Place::with_database("slimm-check-schema").await;
        place.run(sql).await;
        let (is_good, said) = place.start(&CHECK);
        assert!(!is_good && said.contains(why), "{sql}: {said}");
    }
}

#[tokio::test]
async fn a_damaged_or_missing_database_fails_both_and_none_is_made() {
    let place = Place::with_database("slimm-check-damaged").await;
    let mut bytes = std::fs::read(place.database()).unwrap();
    let middle = bytes.len() / 2;
    bytes[middle..middle + 40_960].fill(0xa5);
    std::fs::write(place.database(), bytes).unwrap();
    assert!(!place.start(&CHECK).0);

    let empty = Place::new("slimm-check-missing");
    for settings in [CHECK, MIGRATE] {
        let (is_good, said) = empty.start(&settings);
        assert!(!is_good && said.contains("no database"), "{said}");
    }
    assert!(empty.files().is_empty());
}

#[tokio::test]
async fn only_migrating_brings_an_older_database_up_to_date_and_keeps_the_note_of_a_sleep() {
    let place = Place::new("slimm-migrate-only");
    older_database(&place.database()).await;
    let (is_good, said) = place.start(&[("SLIMM_MIGRATE", "never")]);
    assert!(!is_good && said.contains("are not applied"), "{said}");
    let note = place.dir.join("data/asleep.json");
    std::fs::write(&note, "{}").unwrap();
    assert!(!place.start(&CHECK).0, "older than this version");

    let (is_good, said) = place.start(&MIGRATE);
    assert!(is_good, "{said}");
    assert!(note.exists(), "the next start still wakes from that sleep");
    let (is_good, said) = place.start(&CHECK);
    assert!(is_good, "{said}");
    assert!(place.start(&MIGRATE).0, "a second time does no harm");
}

#[test]
fn a_word_it_does_not_know_and_both_at_once_are_refused() {
    let place = Place::new("slimm-migrate-words");
    assert!(!place.start(&[("SLIMM_MIGRATE", "onyl")]).0);
    assert!(!place.start(&[CHECK[0], MIGRATE[0]]).0);
}

/// A database as the version before the newest migration left it.
async fn older_database(path: &Path) {
    let migrations = Path::new(env!("CARGO_MANIFEST_DIR")).join("migrations");
    let mut all = sqlx::migrate::Migrator::new(migrations).await.unwrap();
    let newest = all.migrations.to_mut().pop().unwrap();
    let options = sqlx::sqlite::SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true)
        .journal_mode(sqlx::sqlite::SqliteJournalMode::Wal);
    let pool = sqlx::SqlitePool::connect_with(options).await.unwrap();
    all.run(&pool).await.unwrap();
    let applied: i64 = sqlx::query_scalar(NEWEST).fetch_one(&pool).await.unwrap();
    assert!(applied < newest.version);
    sqlx::query("INSERT INTO users (id, username, display_name, password_hash, created_at) VALUES (?, 'ann', 'ann', '', 1)")
        .bind(uuid::Uuid::now_v7())
        .execute(&pool)
        .await
        .unwrap();
    pool.close().await;
}
