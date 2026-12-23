// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's live line to Discord: it hears `/move`, a change of owner and the
//! bot's removal, and passes every other event of a server that is being moved.

use std::sync::{Arc, Weak};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::time::{Instant, MissedTickBehavior};
use ws_client::tungstenite::Message;
use ws_client::tungstenite::protocol::WebSocketConfig;

use crate::command;
use crate::error::End;
use crate::reader::{FIRST, Reader, id_of};
use crate::source::Event;

/// Servers and their channels; nothing that needs a switch in the portal.
const INTENTS: u64 = 1;
/// A large server arrives in one frame.
const MAX_FRAME: usize = 128 << 20;
/// Discord allows a thousand sign-ins a day, so a flapping line must not use them up.
const SLOWEST: Duration = Duration::from_secs(120);

/// Whether the line may come back after it dropped.
enum Dropped {
    Retry,
    /// The token or the intents are refused; asking again changes nothing.
    ForGood,
}

pub async fn listen(reader: Weak<Reader>) {
    let mut wait = Duration::from_secs(1);
    loop {
        let started = Instant::now();
        let Some(strong) = Reader::upgrade(&reader) else {
            return;
        };
        let address = address(&strong).await;
        let token = strong.http.token().bare().to_owned();
        drop(strong);
        if let Some(address) = address
            && matches!(session(&reader, &address, &token).await, Dropped::ForGood)
        {
            tracing::warn!("discord refused the bot's live connection");
            return;
        }
        if started.elapsed() > Duration::from_secs(300) {
            wait = Duration::from_secs(1);
        }
        tokio::time::sleep(wait).await;
        wait = (wait * 2).min(SLOWEST);
    }
}

async fn address(reader: &Reader) -> Option<String> {
    let answer = reader.http.get(FIRST, "/gateway/bot").await.ok()?;
    let url = answer["url"].as_str()?.trim_end_matches('/').to_owned();
    Some(format!("{url}/?v=10&encoding=json"))
}

async fn session(reader: &Weak<Reader>, address: &str, token: &str) -> Dropped {
    let limits = WebSocketConfig::default()
        .max_message_size(Some(MAX_FRAME))
        .max_frame_size(Some(MAX_FRAME));
    let connecting = ws_client::connect_async_with_config(address, Some(limits), false);
    let Ok(Ok((socket, _))) = tokio::time::timeout(Duration::from_secs(15), connecting).await
    else {
        return Dropped::Retry;
    };
    let (mut send, mut receive) = socket.split();
    let mut beat = tokio::time::interval(Duration::from_secs(40));
    beat.set_missed_tick_behavior(MissedTickBehavior::Delay);
    beat.reset();
    let mut answered = true;
    let mut seq = Value::Null;
    loop {
        let frame = tokio::select! {
            _ = beat.tick() => {
                let heartbeat = json!({ "op": 1, "d": seq }).to_string();
                if !std::mem::take(&mut answered) || send.send(Message::text(heartbeat)).await.is_err() {
                    return Dropped::Retry;
                }
                continue;
            }
            frame = receive.next() => frame,
        };
        let text = match frame {
            Some(Ok(Message::Text(text))) => text,
            Some(Ok(Message::Close(Some(close)))) => {
                return match u16::from(close.code) {
                    4004 | 4010..=4014 => Dropped::ForGood,
                    _ => Dropped::Retry,
                };
            }
            Some(Ok(
                Message::Ping(_) | Message::Pong(_) | Message::Binary(_) | Message::Frame(_),
            )) => continue,
            _ => return Dropped::Retry,
        };
        if let Some(reader) = Reader::upgrade(reader) {
            reader.heard();
        }
        let Ok(mut frame) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        match frame["op"].as_u64() {
            Some(0) => {
                seq = frame["s"].take();
                let Some(reader) = Reader::upgrade(reader) else {
                    return Dropped::ForGood;
                };
                let data = frame["d"].take();
                dispatch(&reader, frame["t"].as_str().unwrap_or(""), data);
            }
            Some(1) => beat.reset_immediately(),
            Some(7 | 9) => return Dropped::Retry,
            Some(10) => {
                let every = frame["d"]["heartbeat_interval"].as_u64().unwrap_or(40_000);
                beat = tokio::time::interval(Duration::from_millis(every.max(1000)));
                beat.set_missed_tick_behavior(MissedTickBehavior::Delay);
                beat.reset();
                let identify = json!({ "op": 2, "d": {
                    "token": token, "intents": INTENTS,
                    "properties": { "os": "linux", "browser": "slim-m", "device": "slim-m" },
                } });
                if send
                    .send(Message::text(identify.to_string()))
                    .await
                    .is_err()
                {
                    return Dropped::Retry;
                }
            }
            Some(11) => answered = true,
            _ => {}
        }
    }
}

fn dispatch(reader: &Arc<Reader>, name: &str, data: Value) {
    let guild = if name.starts_with("GUILD_") && data.get("guild_id").is_none() {
        id_of(&data["id"])
    } else {
        id_of(&data["guild_id"])
    };
    let Some(guild) = guild else {
        return;
    };
    // Somebody else's server: not even looked at.
    if reader.config.only_guild.is_some_and(|only| only != guild) {
        return;
    }
    match name {
        "INTERACTION_CREATE" => {
            tokio::spawn(command::answer(reader.clone(), data));
            return;
        }
        "GUILD_CREATE" | "GUILD_UPDATE" => {
            if let Some(owner) = id_of(&data["owner_id"]) {
                reader.consents.owner_is(guild, owner);
            }
        }
        // `unavailable` is an outage, not a removal.
        "GUILD_DELETE" if data["unavailable"] != true => {
            reader.consents.end(guild, End::BotRemoved);
        }
        _ => {}
    }
    let name = name.to_owned();
    let _ = reader.events.send(Arc::new(Event { name, data }));
}
