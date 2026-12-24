// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the running server tells the kernel about crash dumps, read from its own `/proc` entry.

use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::MetadataExt;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use crate::support;

struct Server(Child);

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn started(envs: &[(&str, &str)]) -> (Server, support::TestDirGuard) {
    let (dir, guard) = support::TestDirGuard::new("slimm-crash-dumps");
    std::fs::create_dir_all(&dir).unwrap();
    let port = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let child = Command::new(env!("CARGO_BIN_EXE_slimm-server"))
        .env_clear()
        .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
        .env("SLIMM_PORT", port.to_string())
        .env("SLIMM_DATABASE_PATH", dir.join("slimm.db"))
        .env("SLIMM_ATTACHMENTS_DIR", dir.join("media"))
        .envs(envs.iter().copied())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("run the binary");
    let server = Server(child);
    let deadline = Instant::now() + Duration::from_secs(60);
    while TcpStream::connect(("127.0.0.1", port)).is_err() {
        assert!(Instant::now() < deadline, "the server never listened");
        std::thread::sleep(Duration::from_millis(50));
    }
    (server, guard)
}

/// The soft and hard core file limits of a process, as `/proc` words them.
fn core_limit(pid: u32) -> (String, String) {
    let limits = std::fs::read_to_string(format!("/proc/{pid}/limits")).unwrap();
    let line = limits
        .lines()
        .find_map(|line| line.strip_prefix("Max core file size"))
        .expect("a core limit line");
    let mut words = line.split_whitespace().map(str::to_owned);
    (words.next().unwrap(), words.next().unwrap())
}

/// Root reads any process, so the refusal can only be seen as another user.
fn running_as_root() -> bool {
    std::fs::metadata("/proc/self").unwrap().uid() == 0
}

#[test]
fn the_running_server_allows_no_crash_dump() {
    let (server, _dir) = started(&[]);
    let pid = server.0.id();
    let (soft, hard) = core_limit(pid);
    assert!(
        matches!(soft.as_str(), "0" | "1") && matches!(hard.as_str(), "0" | "1"),
        "core limit {soft}/{hard}"
    );
    if !running_as_root() {
        let memory = std::fs::File::open(format!("/proc/{pid}/environ"));
        assert!(memory.is_err(), "the process is still dumpable");
    }
}

#[test]
fn the_switch_leaves_the_process_as_the_host_started_it() {
    let (server, _dir) = started(&[("SLIMM_CRASH_DUMPS", "on")]);
    let pid = server.0.id();
    assert_eq!(core_limit(pid), core_limit(std::process::id()));
    std::fs::File::open(format!("/proc/{pid}/environ")).expect("a debugger may attach");
}
