// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The routes are built once in the life of a server, and `/version` reads off those what it
//! serves. Run as the real binary, since only its start hands the router over.

use std::fs::File;
use std::net::TcpListener;
use std::process::{Child, Command};
use std::time::Duration;

use serde_json::Value;

use crate::support::{TestDirGuard, wait};

struct Server(Child);

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[tokio::test]
async fn a_server_builds_its_routes_once_also_when_asked_for_its_version() {
    let (dir, _guard) = TestDirGuard::new("slimm-version-routes");
    std::fs::create_dir_all(&dir).unwrap();
    let log = dir.join("out.log");
    let port = {
        let free = TcpListener::bind("127.0.0.1:0").unwrap();
        free.local_addr().unwrap().port()
    };
    let started = Command::new(env!("CARGO_BIN_EXE_slimm-server"))
        .env_clear()
        .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
        .env("SLIMM_PORT", port.to_string())
        .env("SLIMM_DATABASE_PATH", dir.join("slimm.db"))
        .env("SLIMM_ATTACHMENTS_DIR", dir.join("media"))
        .env("SLIMM_LOG", "slimm_server=debug")
        .stdout(File::create(&log).unwrap())
        .spawn();
    let _server = Server(started.expect("run the binary"));
    let printed = || std::fs::read_to_string(&log).unwrap();
    let listens = || printed().contains("server listening");
    assert!(wait::holds_within(Duration::from_secs(60), listens).await);

    for _ in 0..2 {
        let answer = reqwest::get(format!("http://127.0.0.1:{port}/version")).await;
        let version: Value =
            serde_json::from_slice(&answer.unwrap().bytes().await.unwrap()).unwrap();
        let served = version["capabilities"].as_array().unwrap();
        assert!(served.contains(&"report".into()), "{version}");
    }
    let built = || printed().matches("building the routes").count() >= 1;
    assert!(wait::holds_within(Duration::from_secs(10), built).await);
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(printed().matches("building the routes").count(), 1);
}
