// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A live connection as a library opens one.

use std::net::SocketAddr;
use std::time::Duration;

use flate2::{Decompress, FlushDecompress};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::protocol::CloseFrame;

use super::support::ws::{Client, serve_router};
use super::world::World;

/// Guilds, members, messages, reactions, private messages, typing and message content.
pub const EVERYTHING: u64 = (1 << 0)
    | (1 << 1)
    | (1 << 6)
    | (1 << 9)
    | (1 << 10)
    | (1 << 11)
    | (1 << 12)
    | (1 << 13)
    | (1 << 14)
    | (1 << 15);

pub struct Live {
    socket: Client,
    inflate: Option<Decompress>,
    pub seen: u64,
    pub session: String,
    pub ready: Value,
    /// Set when the connection has closed.
    pub closed: Option<u16>,
}

pub async fn listen(world: &World) -> SocketAddr {
    serve_router(world.app.router.clone()).await
}

impl Live {
    pub async fn open(addr: SocketAddr, query: &str) -> Self {
        Self::open_at(addr, 10, query).await
    }

    pub async fn open_at(addr: SocketAddr, version: u8, query: &str) -> Self {
        let address = format!("ws://{addr}/gateway/?v={version}&encoding=json{query}");
        let (socket, _) = connect_async(address).await.unwrap();
        let mut live = Self {
            socket,
            inflate: query.contains("zlib-stream").then(|| Decompress::new(true)),
            seen: 0,
            session: String::new(),
            ready: Value::Null,
            closed: None,
        };
        let hello = live.frame().await.unwrap();
        assert_eq!(hello["op"], 10);
        assert!(hello["d"]["heartbeat_interval"].as_u64().unwrap() > 1000);
        live
    }

    /// Connected, identified, and past READY and the server's GUILD_CREATE.
    pub async fn start(world: &World, intents: u64) -> Self {
        let mut live = Self::open(listen(world).await, "").await;
        live.identify(&world.bot, intents).await;
        live.next("GUILD_CREATE").await;
        live
    }

    pub async fn identify(&mut self, token: &str, intents: u64) {
        self.identify_as(token, intents, [0, 1]).await;
    }

    pub async fn identify_as(&mut self, token: &str, intents: u64, shard: [u32; 2]) {
        let who = json!({"token": token, "intents": intents, "compress": false,
            "properties": {"os": "linux", "browser": "test", "device": "test"}, "shard": shard});
        self.send(json!({"op": 2, "d": who})).await;
        self.ready = self.next("READY").await;
        self.session = self.ready["session_id"].as_str().unwrap().to_owned();
    }

    pub async fn send(&mut self, frame: Value) {
        self.socket
            .send(Message::Text(frame.to_string()))
            .await
            .unwrap();
    }

    pub async fn send_bytes(&mut self, frame: Vec<u8>) {
        self.socket.send(Message::Binary(frame)).await.unwrap();
    }

    /// The next frame, or `None` once the server closed the connection.
    pub async fn frame(&mut self) -> Option<Value> {
        let wait = Duration::from_secs(60);
        loop {
            let next = tokio::time::timeout(wait, self.socket.next()).await;
            let frame = match next.expect("a frame within a minute") {
                Some(Ok(Message::Text(text))) => serde_json::from_str::<Value>(&text).unwrap(),
                Some(Ok(Message::Binary(bytes))) => self.unpack(&bytes),
                Some(Ok(Message::Close(close))) => {
                    self.closed = close.map(|frame| frame.code.into());
                    return None;
                }
                // Discord sends none, and yagpdb's own reader does not know what one is.
                Some(Ok(Message::Ping(_))) => panic!("a WebSocket ping"),
                Some(Ok(_)) => continue,
                _ => return None,
            };
            if let Some(seq) = frame["s"].as_u64()
                && frame["t"] != "RESUMED"
            {
                assert_eq!(seq, self.seen + 1, "events are numbered without a gap");
                self.seen = seq;
            }
            return Some(frame);
        }
    }

    fn unpack(&mut self, bytes: &[u8]) -> Value {
        assert!(bytes.ends_with(&[0, 0, 0xFF, 0xFF]));
        let mut out = Vec::with_capacity(1 << 20);
        let stream = self
            .inflate
            .as_mut()
            .expect("only a packed stream is binary");
        stream
            .decompress_vec(bytes, &mut out, FlushDecompress::Sync)
            .unwrap();
        serde_json::from_slice(&out).unwrap()
    }

    /// The data of the next event called `name`, skipping others.
    pub async fn next(&mut self, name: &str) -> Value {
        loop {
            let frame = self
                .frame()
                .await
                .unwrap_or_else(|| panic!("closed before {name}"));
            if frame["t"] == name {
                return frame["d"].clone();
            }
        }
    }

    pub async fn op(&mut self, op: u64) -> Value {
        loop {
            let frame = self
                .frame()
                .await
                .unwrap_or_else(|| panic!("closed before op {op}"));
            if frame["op"] == op {
                return frame;
            }
        }
    }

    /// The names of the events that came before the server answered a heartbeat.
    pub async fn until_quiet(&mut self) -> Vec<String> {
        tokio::time::sleep(Duration::from_millis(200)).await;
        self.already_here().await
    }

    /// The names of the events the server had written when it answered a heartbeat sent now.
    pub async fn already_here(&mut self) -> Vec<String> {
        let last = self.seen;
        self.send(json!({"op": 1, "d": last})).await;
        let mut names = Vec::new();
        while let Some(frame) = self.frame().await {
            match frame["t"].as_str() {
                Some(name) => names.push(name.to_owned()),
                None if frame["op"] == 11 => break,
                None => {}
            }
        }
        names
    }

    /// Closes the connection the way a bot does that shuts down.
    pub async fn leave(mut self) {
        let code = CloseFrame {
            code: 1000.into(),
            reason: "".into(),
        };
        self.socket.close(Some(code)).await.unwrap();
    }

    /// Breaks the connection the way a lost network does: without a goodbye.
    pub fn cut(self) -> (String, u64) {
        (self.session, self.seen)
    }
}
