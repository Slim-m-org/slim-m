// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space in a folder of its own, with the listener and the control socket a supervisor has.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::ids::{MessageId, UserId};
use slimm_server::store::{NewMessage, Store};
use sqlx::SqlitePool;

use crate::support;

const PATIENCE: Duration = Duration::from_secs(90);

pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

pub fn wait_until(what: &str, mut is_so: impl FnMut() -> bool) {
    let end = Instant::now() + PATIENCE;
    while !is_so() {
        assert!(Instant::now() < end, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

/// Asks for `path` from a thread of its own; the status of the answer.
pub fn get(address: SocketAddr, path: &'static str) -> JoinHandle<std::io::Result<u16>> {
    get_from(TcpStream::connect(address), path)
}

/// [`get`] on a connection that is open already, so that the caller knows on which side of what it came.
pub fn get_from<S: Read + Write + Send + 'static>(
    connected: std::io::Result<S>,
    path: &'static str,
) -> JoinHandle<std::io::Result<u16>> {
    send(connected, path, String::new())
}

fn send<S: Read + Write + Send + 'static>(
    connected: std::io::Result<S>,
    path: &'static str,
    header: String,
) -> JoinHandle<std::io::Result<u16>> {
    std::thread::spawn(move || {
        let mut stream = connected?;
        let request =
            format!("GET {path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n{header}\r\n");
        stream.write_all(request.as_bytes())?;
        let mut answer = String::new();
        stream.read_to_string(&mut answer)?;
        let status = answer.split(' ').nth(1).and_then(|code| code.parse().ok());
        status.ok_or_else(|| std::io::Error::other(format!("no status in {answer:?}")))
    })
}

/// [`get`] of somebody the server knows.
pub fn get_as(
    address: SocketAddr,
    path: &'static str,
    token: &str,
) -> JoinHandle<std::io::Result<u16>> {
    send(
        TcpStream::connect(address),
        path,
        format!("Authorization: Bearer {token}\r\n"),
    )
}

/// As exact as a thread sleeps: tokio's own sleep counts whole milliseconds, and the steps of a start are shorter.
pub async fn pause(time: Duration) {
    tokio::task::spawn_blocking(move || std::thread::sleep(time))
        .await
        .unwrap();
}

/// One request to the server of `space`; the status and the JSON of the answer.
pub async fn call(
    space: &Space,
    method: &str,
    path: &str,
    token: &str,
    body: Option<Value>,
) -> (u16, Value) {
    let url = format!("http://{}{path}", space.address());
    let method = reqwest::Method::from_bytes(method.as_bytes()).unwrap();
    // The server closes it: a caller that waits blocks the thread that would, and it keeps awake.
    let mut request = reqwest::Client::new()
        .request(method, url)
        .header("connection", "close");
    request = request.bearer_auth(token).timeout(PATIENCE);
    if let Some(body) = body {
        request = request.json(&body);
    }
    let answer = request.send().await.unwrap();
    let status = answer.status().as_u16();
    (status, answer.json().await.unwrap_or(Value::Null))
}

pub struct Space {
    pub dir: PathBuf,
    listener: TcpListener,
    _guard: support::TestDirGuard,
}

impl Space {
    /// A Space with one account and one message, asleep.
    pub async fn new(prefix: &str) -> Self {
        let (dir, guard) = support::TestDirGuard::new(prefix);
        std::fs::create_dir_all(&dir).unwrap();
        let space = Self {
            dir,
            listener: TcpListener::bind("127.0.0.1:0").unwrap(),
            _guard: guard,
        };
        let (store, pool) = space.open().await;
        support::app::register_id(&store, "root").await;
        store.close().await;
        pool.close().await;
        space.leave_note();
        space
    }

    async fn open(&self) -> (Store, SqlitePool) {
        let config = Config {
            database_path: self.dir.join("slimm.db").to_string_lossy().into_owned(),
            ..Config::default()
        };
        let pool = slimm_server::db::connect(&config).await.unwrap();
        (Store::new(pool.clone()), pool)
    }

    pub fn address(&self) -> SocketAddr {
        self.listener.local_addr().unwrap()
    }

    pub fn note(&self) -> PathBuf {
        self.dir.join("asleep.json")
    }

    pub fn wal(&self) -> PathBuf {
        self.dir.join("slimm.db-wal")
    }

    /// The files of the database that this very process has open. SQLite removes the write-ahead log
    /// with the last connection to it, so a server that ends beside one of ours leaves it there.
    pub fn open_here(&self) -> Vec<PathBuf> {
        let open = std::fs::read_dir("/proc/self/fd").unwrap();
        open.filter_map(|fd| std::fs::read_link(fd.ok()?.path()).ok())
            .filter(|file| {
                file.starts_with(&self.dir) && file.to_string_lossy().contains("slimm.db")
            })
            .collect()
    }

    pub fn socket(&self) -> PathBuf {
        self.dir.join("control")
    }

    /// As if the last server had fallen asleep.
    pub fn leave_note(&self) {
        std::fs::write(self.note(), "{}").unwrap();
    }

    /// Whose sockets the front door kept over that sleep.
    pub fn leave_sockets(&self, sockets: Value) {
        std::fs::write(self.dir.join("asleep-sockets.json"), sockets.to_string()).unwrap();
    }

    /// Somebody with a session; their id and access token.
    pub async fn add_person(&self, name: &str) -> (UserId, String) {
        let (store, pool) = self.open().await;
        let person = support::app::register_id_token(&store, name).await;
        store.close().await;
        pool.close().await;
        person
    }

    /// Somebody who waits for approval since `since`.
    pub async fn keep_waiting(&self, name: &str, since: i64) {
        let (person, _) = self.add_person(name).await;
        let (store, pool) = self.open().await;
        sqlx::query("INSERT INTO pending_members (user_id, since, approval_due) VALUES (?, ?, 1)")
            .bind(person)
            .bind(since)
            .execute(&pool)
            .await
            .unwrap();
        store.close().await;
        pool.close().await;
    }

    pub async fn device_of(&self, user: &str) -> uuid::Uuid {
        let (_, pool) = self.open().await;
        let device = sqlx::query_scalar("SELECT device_id FROM sessions WHERE user_id = ?")
            .bind(user.parse::<uuid::Uuid>().unwrap())
            .fetch_one(&pool);
        let device = device.await.unwrap();
        pool.close().await;
        device
    }

    pub async fn end_sessions_of(&self, user: &str) {
        let (_, pool) = self.open().await;
        sqlx::query("UPDATE sessions SET revoked_at = 1 WHERE user_id = ?")
            .bind(user.parse::<uuid::Uuid>().unwrap())
            .execute(&pool)
            .await
            .unwrap();
        pool.close().await;
    }

    pub async fn general(&self) -> String {
        let (store, pool) = self.open().await;
        let channel = store.list_channels().await.unwrap()[0].id;
        store.close().await;
        pool.close().await;
        channel.to_string()
    }

    fn command(&self) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
        command
            .env_clear()
            .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
            .env("SLIMM_LOG", "info")
            .env("SLIMM_DATABASE_PATH", self.dir.join("slimm.db"))
            .env("SLIMM_ATTACHMENTS_DIR", self.dir.join("media"))
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        command
    }

    fn command_with_socket(&self) -> Command {
        let mut command = self.command();
        command
            .env("SLIMM_CONTROL_SOCKET", self.socket())
            .env("SLIMM_LISTEN_FD", "3");
        with_third(command, self.listener.as_raw_fd())
    }

    /// Both sockets handed down: `listener` as the standard input, and one at the usual place.
    pub fn command_with_both(&self, listener: &UnixListener, control: &UnixListener) -> Command {
        let mut command = self.command();
        command
            .env("SLIMM_LISTEN_FD", "0")
            .env("SLIMM_CONTROL_FD", "3")
            .stdin(OwnedFd::from(listener.try_clone().unwrap()));
        with_third(command, control.as_raw_fd())
    }

    /// Starts a server and waits until it answers on its control socket.
    pub fn start(&self) -> Server {
        self.watched(self.command_with_socket())
    }

    /// [`Space::start`] with more settings.
    pub fn start_with(&self, settings: &[(&str, &str)]) -> Server {
        let mut command = self.command_with_socket();
        command.envs(settings.iter().copied());
        self.watched(command)
    }

    /// A new session of somebody who has an account already; their access token.
    pub async fn session_of(&self, username: &str) -> String {
        let (store, pool) = self.open().await;
        let user = store.live_user_id_by_username(username).await.unwrap();
        let session = store.open_session(user.unwrap(), "cli").await.unwrap();
        store.close().await;
        pool.close().await;
        session.access_token
    }

    /// The same with `listener` as the standard input.
    pub fn start_on_stdin(&self, listener: &UnixListener) -> Server {
        let mut command = self.command();
        command
            .env("SLIMM_CONTROL_SOCKET", self.socket())
            .env("SLIMM_LISTEN_FD", "0")
            .stdin(OwnedFd::from(listener.try_clone().unwrap()));
        self.watched(command)
    }

    fn watched(&self, command: Command) -> Server {
        let _ = std::fs::remove_file(self.socket());
        self.watch(command)
    }

    /// Starts it and waits for nothing.
    pub fn start_unready(&self) -> Server {
        let _ = std::fs::remove_file(self.socket());
        Server {
            process: self.command_with_socket().spawn().unwrap(),
            control: None,
            socket: self.socket(),
        }
    }

    /// Starts it and waits until it is ready.
    pub fn watch(&self, mut command: Command) -> Server {
        let process = command.spawn().unwrap();
        let mut server = Server {
            process,
            control: None,
            socket: self.socket(),
        };
        server.talk_again();
        wait_until("the work of the start is done", || {
            let because = &server.ask("status")["awake_because"];
            !because.as_array().unwrap().contains(&json!("start_up"))
        });
        server
    }

    pub fn start_unwatched(&self) -> Child {
        let mut command = self.command_with_socket();
        command.stderr(Stdio::piped()).spawn().unwrap()
    }

    /// A server as people who host themselves start it.
    pub fn start_plain(&self, port: u16) -> Server {
        let mut command = self.command();
        let process = command.env("SLIMM_PORT", port.to_string()).spawn().unwrap();
        Server {
            process,
            control: None,
            socket: self.socket(),
        }
    }

    pub async fn add_poll(&self, close_at: i64) {
        let (store, pool) = self.open().await;
        let channel = store.list_channels().await.unwrap()[0].id;
        let author = store.live_user_id_by_username("root").await.unwrap();
        let message = NewMessage::plain(channel, author.unwrap(), MessageId::generate(), "Tea?");
        let sent = store.send_message(message).await.unwrap().message.id;
        sqlx::query(
            "INSERT INTO polls (message_id, channel_id, question, close_at, created_at) VALUES (?, ?, 'Tea?', ?, 1)",
        )
        .bind(sent)
        .bind(channel)
        .bind(close_at)
        .execute(&pool)
        .await
        .unwrap();
        store.close().await;
        pool.close().await;
    }

    pub async fn move_poll(&self, close_at: i64) {
        let (_, pool) = self.open().await;
        let moved = sqlx::query("UPDATE polls SET close_at = ?").bind(close_at);
        moved.execute(&pool).await.unwrap();
        pool.close().await;
    }

    pub async fn owe_the_end_again(&self, close_at: i64) {
        self.move_poll(close_at).await;
        let (_, pool) = self.open().await;
        let owed = sqlx::query("UPDATE polls SET end_told = 0");
        owed.execute(&pool).await.unwrap();
        pool.close().await;
    }

    /// As if the time until their next try had passed.
    pub async fn make_pushes_due(&self) {
        let (_, pool) = self.open().await;
        let due = sqlx::query("UPDATE push_outbox SET next_try_at = ?").bind(now_ms() - 1000);
        due.execute(&pool).await.unwrap();
        pool.close().await;
    }

    pub async fn ends_told(&self) -> i64 {
        self.number("SELECT COUNT(*) FROM polls WHERE end_told = 1")
            .await
    }

    pub async fn number(&self, sql: &'static str) -> i64 {
        let (_, pool) = self.open().await;
        let number = sqlx::query_scalar(sql).fetch_one(&pool).await.unwrap();
        pool.close().await;
        number
    }

    pub async fn is_whole(&self) -> bool {
        let (_, pool) = self.open().await;
        let found: String = sqlx::query_scalar("PRAGMA integrity_check")
            .fetch_one(&pool)
            .await
            .unwrap();
        pool.close().await;
        found == "ok"
    }
}

/// `command` with `socket` under the number 3.
fn with_third(mut command: Command, socket: i32) -> Command {
    // SAFETY: only `dup2` and `fcntl` between fork and exec, which are allowed there.
    unsafe {
        command.pre_exec(move || {
            let is_there = match socket {
                3 => libc::fcntl(3, libc::F_SETFD, 0),
                _ => libc::dup2(socket, 3),
            };
            match is_there {
                -1 => Err(std::io::Error::last_os_error()),
                _ => Ok(()),
            }
        })
    };
    command
}

/// A running server; killed when a test ends without having stopped it.
pub struct Server {
    process: Child,
    control: Option<BufReader<UnixStream>>,
    socket: PathBuf,
}

fn connect(socket: &Path) -> Option<BufReader<UnixStream>> {
    let stream = UnixStream::connect(socket).ok()?;
    stream.set_read_timeout(Some(PATIENCE)).unwrap();
    Some(BufReader::new(stream))
}

fn ask(control: &mut BufReader<UnixStream>, what: Value) -> std::io::Result<Value> {
    let question = format!("{what}\n");
    control.get_mut().write_all(question.as_bytes())?;
    let mut answer = String::new();
    control.read_line(&mut answer)?;
    Ok(serde_json::from_str(&answer)?)
}

impl Server {
    pub fn talk_again(&mut self) {
        self.control = None;
        wait_until("the control socket answers", || {
            let ended = self.process.try_wait().unwrap();
            assert!(ended.is_none(), "the server ended: {ended:?}");
            self.control = connect(&self.socket);
            self.control.is_some()
        });
    }

    pub fn ask(&mut self, what: &str) -> Value {
        ask(self.control.as_mut().unwrap(), json!({ "ask": what })).unwrap()
    }

    pub fn ask_with(&mut self, question: &Value) -> Value {
        ask(self.control.as_mut().unwrap(), question.clone()).unwrap()
    }

    /// Asks as a front door that goes on holding the app sockets it opened.
    pub fn ask_to_park(&mut self) -> Value {
        let question = json!({"ask": "sleep", "park": true});
        ask(self.control.as_mut().unwrap(), question).unwrap()
    }

    /// Asks from a thread of its own, on the connection that is open already.
    pub fn ask_later(&mut self, what: &'static str) -> JoinHandle<Value> {
        let mut control = self.control.take().unwrap();
        std::thread::spawn(move || ask(&mut control, json!({ "ask": what })).unwrap_or(Value::Null))
    }

    /// How long it takes to fall asleep here and now, the middle of three; for tests that want to
    /// come in between.
    pub fn time_to_sleep(space: &Space) -> Duration {
        let mut took = [(); 3].map(|()| {
            space.leave_note();
            let mut server = space.start();
            let begun = Instant::now();
            assert_eq!(server.ask("sleep")["sleep"], true);
            let took = begun.elapsed();
            server.ended();
            took
        });
        took.sort();
        took[1]
    }

    pub fn ended(&mut self) -> ExitStatus {
        let mut status = None;
        wait_until("the server ends", || {
            status = self.process.try_wait().unwrap();
            status.is_some()
        });
        status.unwrap()
    }

    pub fn stop(&mut self) {
        // SAFETY: a signal to a child that was not waited for yet, so its number is still its own.
        unsafe { libc::kill(self.process.id() as i32, libc::SIGTERM) };
        self.ended();
    }

    /// Kills it as a crash or the kernel would: no step after this one runs.
    pub fn kill(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.kill();
    }
}
