// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Just enough of the gateway to hear what happens while a copy runs: hello,
//! identify, ready, the server with every channel, messages and commands.

use axum::extract::State;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::response::Response;
use serde_json::{Value, json};

use crate::rest::{Fake, TOKEN, guild};

pub async fn connect(State(fake): State<Fake>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.on_upgrade(|socket| async move {
        let _ = run(socket, fake).await;
    })
}

struct Session {
    socket: WebSocket,
    seq: u64,
}

impl Session {
    async fn send(&mut self, value: Value) -> Result<(), axum::Error> {
        let text = value.to_string();
        self.socket.send(Message::Text(text.into())).await
    }

    async fn dispatch(&mut self, name: &str, data: Value) -> Result<(), axum::Error> {
        self.seq += 1;
        let seq = self.seq;
        self.send(json!({ "op": 0, "t": name, "s": seq, "d": data }))
            .await
    }
}

/// Events this session's intents ask for; commands always come.
fn wanted(name: &str, intents: u64) -> bool {
    match name {
        "INTERACTION_CREATE" => true,
        "MESSAGE_CREATE" | "MESSAGE_DELETE" => intents & (1 << 9) != 0,
        _ => intents & 1 != 0,
    }
}

async fn run(socket: WebSocket, fake: Fake) -> Result<(), axum::Error> {
    let mut session = Session { socket, seq: 0 };
    let mut events = fake.events();
    session
        .send(json!({ "op": 10, "d": { "heartbeat_interval": 41250 } }))
        .await?;
    let mut intents = None;
    loop {
        tokio::select! {
            event = events.recv(), if intents.is_some() => {
                let Ok((name, data)) = event else { continue };
                if wanted(name, intents.unwrap_or(0)) {
                    session.dispatch(name, data).await?;
                }
            }
            frame = session.socket.recv() => {
                let Some(Ok(frame)) = frame else { return Ok(()) };
                let Message::Text(text) = frame else { continue };
                let asked: Value = serde_json::from_str(&text).unwrap_or_default();
                match asked["op"].as_u64() {
                    Some(1) => session.send(json!({ "op": 11 })).await?,
                    Some(2) if asked["d"]["token"] == TOKEN => {
                        intents = Some(asked["d"]["intents"].as_u64().unwrap_or(0));
                        greet(&mut session, &fake).await?;
                    }
                    Some(2) => {
                        let close = axum::extract::ws::CloseFrame { code: 4004, reason: "Authentication failed.".into() };
                        return session.socket.send(Message::Close(Some(close))).await;
                    }
                    _ => {}
                }
            }
        }
    }
}

/// The server as the gateway shows it, with channels the bot cannot see marked by a flag.
async fn greet(session: &mut Session, fake: &Fake) -> Result<(), axum::Error> {
    let world = fake.world();
    let id = world.guild.to_string();
    let ready = json!({
        "v": 10, "user": world.people.user(1), "session_id": "made-up",
        "guilds": [{ "id": id, "unavailable": true }],
        "resume_gateway_url": fake.base().split('|').next(),
        "application": { "id": world.people.id(1).to_string(), "flags": 0 },
    });
    session.dispatch("READY", ready).await?;
    if fake.is_removed() {
        return Ok(());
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
    session.dispatch("GUILD_CREATE", created).await
}
