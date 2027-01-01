// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Just enough of the gateway to hear what happens: hello, identify, resume, ready,
//! the server with every channel, and everything in the log.

use axum::extract::State;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::response::Response;
use serde_json::{Value, json};

use crate::rest::{Fake, guild};
use crate::sessions::Said;

pub async fn connect(State(fake): State<Fake>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.on_upgrade(|socket| async move {
        let _ = run(socket, fake).await;
    })
}

struct Line {
    socket: WebSocket,
    session: Option<String>,
    seq: u64,
}

impl Line {
    async fn send(&mut self, value: Value) -> Result<(), axum::Error> {
        let text = value.to_string();
        self.socket.send(Message::Text(text.into())).await
    }

    /// Everything the session has not been sent yet.
    async fn catch_up(&mut self, fake: &Fake) -> Result<(), axum::Error> {
        let Some(session) = self.session.clone() else {
            return Ok(());
        };
        for (seq, (name, data)) in fake.log().after(&session, self.seq) {
            self.seq = seq;
            self.send(json!({ "op": 0, "t": name, "s": seq, "d": data }))
                .await?;
        }
        Ok(())
    }

    async fn close(mut self, code: u16, reason: &'static str) -> Result<(), axum::Error> {
        let close = axum::extract::ws::CloseFrame {
            code,
            reason: reason.into(),
        };
        self.socket.send(Message::Close(Some(close))).await
    }
}

async fn run(socket: WebSocket, fake: Fake) -> Result<(), axum::Error> {
    let mut line = Line {
        socket,
        session: None,
        seq: 0,
    };
    let cuts = fake.log().cuts();
    let mut turns = fake.log().turns();
    let _open = fake.log().line();
    let beat = if fake.gate_key().is_some() {
        1000
    } else {
        41250
    };
    line.send(json!({ "op": 10, "d": { "heartbeat_interval": beat } }))
        .await?;
    loop {
        let more = fake.log().more.notified();
        tokio::pin!(more);
        more.as_mut().enable();
        if fake.log().cuts() != cuts {
            return Ok(());
        }
        if fake.log().turns() != turns {
            turns = fake.log().turns();
            line.session = None;
            line.send(json!({ "op": 9, "d": false })).await?;
        }
        line.catch_up(&fake).await?;
        tokio::select! {
            () = &mut more => {}
            frame = line.socket.recv() => {
                let Some(Ok(frame)) = frame else { return Ok(()) };
                let Message::Text(text) = frame else { continue };
                let asked: Value = serde_json::from_str(&text).unwrap_or_default();
                let data = &asked["d"];
                match asked["op"].as_u64() {
                    Some(1) => {
                        fake.beat(data);
                        line.send(json!({ "op": 11 })).await?;
                    }
                    Some(2 | 6) if data["token"] != fake.token() => {
                        return line.close(4004, "Authentication failed.").await;
                    }
                    Some(2) => {
                        let intents = data["intents"].as_u64().unwrap_or(0);
                        line.session = Some(fake.log().open(intents, |id| greeting(&fake, id)));
                        line.seq = 0;
                    }
                    Some(6) => {
                        let session = data["session_id"].as_str().unwrap_or("");
                        if !fake.log().is_open(session) {
                            line.send(json!({ "op": 9, "d": false })).await?;
                            continue;
                        }
                        line.session = Some(session.to_owned());
                        line.seq = data["seq"].as_u64().unwrap_or(0);
                        line.catch_up(&fake).await?;
                        // Discord numbers this one too; nothing here depends on it.
                        line.send(json!({ "op": 0, "t": "RESUMED", "s": line.seq, "d": {} })).await?;
                    }
                    _ => {}
                }
            }
        }
    }
}

/// The server as the gateway shows it, with channels the bot cannot see marked by a flag.
fn greeting(fake: &Fake, session: &str) -> Vec<Said> {
    let world = fake.world();
    let id = world.guild.to_string();
    let mut ready = json!({
        "v": 10, "user": world.people.user(1), "session_id": session,
        "guilds": [{ "id": id, "unavailable": true }],
        "resume_gateway_url": guild::gateway_url(fake),
        "application": { "id": world.people.id(1).to_string(), "flags": 0 },
    });
    if fake.gate_key().is_some() {
        fake.greeted(&mut ready);
        return vec![("READY", ready)];
    }
    if fake.is_removed() {
        return vec![("READY", ready)];
    }
    let hidden = fake.faults().read(|plan| plan.forbidden.clone());
    let (threads, channels): (Vec<_>, Vec<_>) = world.channels.iter().partition(|c| c.is_thread());
    let channels: Vec<Value> = channels
        .into_iter()
        .map(|chan| {
            let mut value = guild::channel_json(world, chan);
            if hidden.contains(&chan.id) {
                value["flags"] = json!(1 << 17);
            }
            value
        })
        .collect();
    let open = threads.into_iter().filter(|t| !t.archived);
    let threads: Vec<Value> = open.map(|t| guild::channel_json(world, t)).collect();
    let mut created = guild::guild_json(world);
    created["owner_id"] = json!(fake.owner().to_string());
    created["channels"] = json!(channels);
    created["threads"] = json!(threads);
    created["member_count"] = json!(world.people.count);
    vec![("READY", ready), ("GUILD_CREATE", created)]
}
