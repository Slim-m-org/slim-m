// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server, its folder, and the copy of its log in this process.

use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::Arc;
use std::time::{Duration, Instant};

use log_copy::copy::Copy;
use log_core::SpaceId;
use serde_json::{Value, json};
use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};
use sqlx::{AssertSqlSafe, Row, SqlitePool};
use uuid::Uuid;

use crate::support::TestDirGuard;

const PASSWORD: &str = "correct-horse-battery-staple";

pub struct Space {
    pub dir: PathBuf,
    pub copy: Arc<Copy>,
    /// What else its server is started with.
    pub settings: Vec<(&'static str, String)>,
    _guard: TestDirGuard,
}

pub struct Server {
    child: Child,
    port: u16,
}

#[derive(Clone)]
pub struct Owner {
    pub token: String,
    pub channel: String,
}

impl Space {
    pub fn new(prefix: &str) -> Self {
        let (dir, guard) = TestDirGuard::new(prefix);
        std::fs::create_dir_all(dir.join("data")).unwrap();
        let copy = Copy::new(dir.join("copy"), Duration::ZERO).unwrap();
        copy.listen(&dir.join("socket")).unwrap();
        Self {
            dir,
            copy,
            settings: Vec::new(),
            _guard: guard,
        }
    }

    pub fn database(&self) -> PathBuf {
        self.dir.join("data/slimm.db")
    }

    pub fn command(&self) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
        self.set_up(&mut command);
        command
    }

    fn set_up(&self, command: &mut Command) {
        command
            .env_clear()
            .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
            .env("SLIMM_PORT", "0")
            .env("SLIMM_LOG", "warn")
            .env("SLIMM_DATABASE_PATH", self.database())
            .env("SLIMM_ATTACHMENTS_DIR", self.dir.join("data/media"))
            .env("SLIMM_LOG_COPY_SOCKET", self.dir.join("socket"))
            .env("SLIMM_SPACE_NOTE", self.dir.join("level"))
            .envs(self.settings.iter().cloned());
    }

    pub fn start(&self) -> Server {
        let held = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = held.local_addr().unwrap().port();
        drop(held);
        let mut command = self.command();
        let child = command.env("SLIMM_PORT", port.to_string()).spawn().unwrap();
        let mut server = Server { child, port };
        let end = Instant::now() + Duration::from_secs(90);
        while std::net::TcpStream::connect(("127.0.0.1", port)).is_err() {
            assert!(
                server.child.try_wait().unwrap().is_none(),
                "the server ended"
            );
            assert!(Instant::now() < end, "the server does not answer");
            std::thread::sleep(Duration::from_millis(10));
        }
        server
    }

    /// Runs `inside::child` in a process of its own.
    pub fn inside(&self, part: &str) -> String {
        let mut command = Command::new(std::env::current_exe().unwrap());
        self.set_up(&mut command);
        match part {
            "unset" => drop(command.env_remove("SLIMM_LOG_COPY_SOCKET")),
            "blank" => drop(command.env("SLIMM_LOG_COPY_SOCKET", " ")),
            _ => {}
        }
        let out = command
            .args(["second_place::inside::child", "--exact", "--nocapture"])
            .env("SECOND_PLACE_CHILD", self.dir.join("data"))
            .output()
            .unwrap();
        let text = [out.stdout, out.stderr].concat();
        let text = String::from_utf8_lossy(&text).into_owned();
        assert!(out.status.success(), "{text}");
        text
    }

    /// A file as a start from the copy would use it.
    pub fn files_at_copy(&self, file: &str) -> PathBuf {
        let look = self.look();
        let space = SpaceId::new("home").unwrap();
        self.copy.export(&space, None, &look).unwrap();
        look.join(file)
    }

    fn look(&self) -> PathBuf {
        self.dir.join("look").join(Uuid::now_v7().to_string())
    }

    /// Read from other files: SQLite's own layer would fold the home's log behind the back of its note.
    pub async fn at_home(&self, file: &str) -> Vec<String> {
        let look = self.look();
        std::fs::create_dir_all(&look).unwrap();
        for end in ["", "-wal"] {
            let from = self.dir.join("data").join(format!("{file}{end}"));
            std::fs::copy(from, look.join(format!("db{end}"))).unwrap();
        }
        content(&look.join("db")).await
    }

    pub async fn at_copy(&self, file: &str) -> Vec<String> {
        content(&self.files_at_copy(file)).await
    }
}

impl Server {
    pub fn pid(&self) -> u32 {
        self.child.id()
    }

    pub fn address(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    pub fn stop(&mut self) {
        let pid = libc::pid_t::try_from(self.child.id()).unwrap();
        // SAFETY: a signal to a child that has not been waited for.
        assert_eq!(unsafe { libc::kill(pid, libc::SIGTERM) }, 0);
        self.child.wait().unwrap();
    }

    pub fn kill(mut self) {
        self.child.kill().unwrap();
        self.child.wait().unwrap();
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub async fn call(
    address: &str,
    method: &str,
    path: &str,
    token: &str,
    body: Option<Value>,
) -> (u16, Value) {
    let method = reqwest::Method::from_bytes(method.as_bytes()).unwrap();
    let client = reqwest::Client::new();
    let mut request = client.request(method, format!("{address}{path}"));
    request = request.bearer_auth(token).timeout(Duration::from_secs(60));
    if let Some(body) = body {
        request = request.json(&body);
    }
    let answer = request.send().await.unwrap();
    let status = answer.status().as_u16();
    (status, answer.json().await.unwrap_or(Value::Null))
}

pub async fn register(server: &Server) -> Owner {
    let address = server.address();
    let account = json!({
        "username": "owner", "display_name": "Owner", "password": PASSWORD, "device_name": "test",
    });
    let (status, answer) = call(&address, "POST", "/auth/register", "", Some(account)).await;
    assert_eq!(status, 200, "{answer}");
    let token = answer["access_token"].as_str().unwrap().to_owned();
    let (_, channels) = call(&address, "GET", "/channels", &token, None).await;
    let channels = channels.as_array().unwrap();
    let text = channels.iter().find(|c| c["kind"] == "text").unwrap();
    let channel = text["id"].as_str().unwrap().to_owned();
    Owner { token, channel }
}

pub async fn send(server: &Server, owner: &Owner, k: usize) -> u16 {
    send_to(&server.address(), owner, k).await
}

/// Sends one message, again and again while the server asks to slow down.
pub async fn send_to(address: &str, owner: &Owner, k: usize) -> u16 {
    let path = format!("/channels/{}/messages", owner.channel);
    let body = json!({ "id": Uuid::now_v7(), "content": format!("message {k}") });
    loop {
        let (status, _) = call(address, "POST", &path, &owner.token, Some(body.clone())).await;
        if status != 429 {
            return status;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// With SQLite's own file layer: this process has no other.
pub async fn plain(database: &Path) -> SqlitePool {
    let options = SqliteConnectOptions::new()
        .filename(database)
        .busy_timeout(Duration::from_secs(5));
    SqlitePoolOptions::new()
        .max_connections(1)
        .connect_with(options)
        .await
        .unwrap()
}

/// Every table with its number of rows, and the pages of the whole file as SQLite checks them.
async fn content(database: &Path) -> Vec<String> {
    let pool = plain(database).await;
    let whole: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(whole, "ok");
    let tables: Vec<String> = sqlx::query_scalar(
        "SELECT name FROM sqlite_schema WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%' ORDER BY name",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    let mut found = Vec::new();
    for table in tables {
        let rows = sqlx::query(AssertSqlSafe(format!("SELECT * FROM \"{table}\"")))
            .fetch_all(&pool)
            .await
            .unwrap();
        for row in rows {
            let values: Vec<String> = (0..row.len())
                .map(|at| {
                    let raw = row.try_get_raw(at).unwrap();
                    format!("{:?}", <Vec<u8> as sqlx::Decode<sqlx::Sqlite>>::decode(raw))
                })
                .collect();
            found.push(format!("{table} {}", values.join(" ")));
        }
    }
    pool.close().await;
    found
}
