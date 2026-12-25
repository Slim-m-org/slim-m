// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Going back from an update of an encrypted server, with the real binary as the version before
//! and the real restore script: the later version is this one with one database step more.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db::cipher::{FileState, state_of};
use slimm_server::db::{self, pre_update};
use sqlx::migrate::{Migration, MigrationType, Migrator};
use sqlx::{AssertSqlSafe, SqlSafeStr};

use super::pre_update_copy::copies;
use crate::support::TestDirGuard;

const LATER: i64 = 99_999;
const PASSWORD: &str = "correct-horse-battery-staple";

/// The key in a file only this user can read, as the server asks for.
pub fn key_file(folder: &Path, key: &DataKey) -> PathBuf {
    std::fs::create_dir_all(folder).unwrap();
    let path = folder.join("key");
    std::fs::write(&path, key.to_base64()).unwrap();
    std::fs::set_permissions(&path, PermissionsExt::from_mode(0o600)).unwrap();
    path
}

struct Place {
    data: PathBuf,
    key_file: PathBuf,
    _guard: TestDirGuard,
}

struct Server {
    child: Child,
    address: String,
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Server {
    fn stop(mut self) {
        let pid = libc::pid_t::try_from(self.child.id()).unwrap();
        // SAFETY: a signal to a child that has not been waited for.
        assert_eq!(unsafe { libc::kill(pid, libc::SIGTERM) }, 0);
        self.child.wait().unwrap();
    }

    async fn post(&self, path: &str, body: Value) -> (u16, Value) {
        let request = reqwest::Client::new().post(format!("{}{path}", self.address));
        let answer = request.json(&body).send().await.unwrap();
        let status = answer.status().as_u16();
        (status, answer.json().await.unwrap_or(Value::Null))
    }

    async fn channels(&self, token: &str) -> u16 {
        let request = reqwest::Client::new().get(format!("{}/channels", self.address));
        let answer = request.bearer_auth(token).send().await.unwrap();
        answer.status().as_u16()
    }
}

impl Place {
    fn command(&self) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
        command
            .env_clear()
            .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
            .env("SLIMM_DATABASE_PATH", self.data.join("slimm.db"))
            .env("SLIMM_ATTACHMENTS_DIR", self.data.join("media"))
            .env("SLIMM_DATABASE_SEALING", "on")
            .env("SLIMM_DATA_KEY_FILE", &self.key_file);
        command
    }

    fn start(&self) -> Server {
        let held = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = held.local_addr().unwrap().port();
        drop(held);
        let mut command = self.command();
        command.env("SLIMM_PORT", port.to_string());
        command.stdout(Stdio::null()).stderr(Stdio::null());
        let mut server = Server {
            child: command.spawn().unwrap(),
            address: format!("http://127.0.0.1:{port}"),
        };
        let began = Instant::now();
        while std::net::TcpStream::connect(("127.0.0.1", port)).is_err() {
            assert!(server.child.try_wait().unwrap().is_none(), "it ended");
            assert!(began.elapsed() < Duration::from_secs(90), "no answer");
            std::thread::sleep(Duration::from_millis(10));
        }
        server
    }

    fn restore(&self, more: &[&str]) -> Output {
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../scripts/restore.py");
        Command::new("python3")
            .env("PYTHONDONTWRITEBYTECODE", "1")
            .arg(script)
            .arg("--data-dir")
            .arg(&self.data)
            .args(["--force", "--before-migration", &LATER.to_string()])
            .args(more)
            .output()
            .unwrap()
    }

    /// What the start of the later version does.
    async fn update(&self, key: &DataKey) {
        let config = Config {
            database_path: self.data.join("slimm.db").to_str().unwrap().to_owned(),
            data_key: Some(key.to_base64()),
            // As a key read from a descriptor leaves it.
            data_key_fd: Some(3),
            database_sealing: true,
            ..Config::default()
        };
        let mut later = Migrator::new(Path::new("./migrations")).await.unwrap();
        later.migrations.to_mut().push(Migration::new(
            LATER,
            "later".into(),
            MigrationType::Simple,
            AssertSqlSafe("CREATE TABLE later (said TEXT)").into_sql_str(),
            false,
        ));
        let pool = db::open(&config).await.unwrap();
        pre_update::before_migrations(&pool, &config, &later)
            .await
            .unwrap();
        later.run(&pool).await.unwrap();
        pool.close().await;
    }
}

fn said(output: &Output) -> String {
    let all = [output.stdout.as_slice(), output.stderr.as_slice()].concat();
    String::from_utf8_lossy(&all).into_owned()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_encrypted_server_goes_back_and_starts_with_its_version_before() {
    let (dir, guard) = TestDirGuard::new("slimm-pre-update-back");
    let key = DataKey::ephemeral();
    let place = Place {
        data: dir.join("data"),
        key_file: key_file(&dir, &key),
        _guard: guard,
    };
    std::fs::create_dir_all(&place.data).unwrap();
    let server = place.start();
    let account = json!({
        "username": "ann", "display_name": "Ann", "password": PASSWORD, "device_name": "test",
    });
    let (status, answer) = server.post("/auth/register", account).await;
    assert_eq!(status, 200, "{answer}");
    let token = answer["access_token"].as_str().unwrap().to_owned();
    assert_eq!(server.channels(&token).await, 200);
    server.stop();

    place.update(&key).await;
    assert_eq!(
        state_of(&copies(&place.data)[0]).unwrap(),
        FileState::Sealed
    );
    let mut start = tokio::process::Command::from(place.command());
    let refused = said(&start.env("SLIMM_PORT", "0").output().await.unwrap());
    let why = format!("migration {LATER} was previously applied but is missing");
    assert!(refused.contains(&why), "{refused}");

    // With the server's own check, a wrong key is found before anything is touched.
    let binary = env!("CARGO_BIN_EXE_slimm-server");
    let check = format!("{binary} check-data-key --db {{db}} --key-file {{key}}");
    let wrong = key_file(&dir.join("wrong"), &DataKey::ephemeral());
    let with = |key: &Path| {
        let key = key.to_str().unwrap();
        place.restore(&["--data-key-file", key, "--check-data-key-with", &check])
    };
    let stopped = with(&wrong);
    assert!(!stopped.status.success(), "{}", said(&stopped));
    assert!(
        said(&stopped).contains("does not open"),
        "{}",
        said(&stopped)
    );

    let back = with(&place.key_file);
    assert!(back.status.success(), "{}", said(&back));
    assert!(said(&back).contains("the key opens"), "{}", said(&back));
    let database = place.data.join("slimm.db");
    assert_eq!(state_of(&database).unwrap(), FileState::Sealed);
    assert!(!place.data.join("slimm-data.key").exists());

    let server = place.start();
    assert_eq!(server.channels(&token).await, 401, "still signed in");
    let again = json!({ "username": "ann", "password": PASSWORD, "device_name": "test" });
    let (status, answer) = server.post("/auth/login", again).await;
    assert_eq!(status, 200, "{answer}");
}
