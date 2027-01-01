// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's live line to Discord: it hears `/move`, a change of owner and the
//! bot's removal, and passes every other event of a server that is being moved.
//! A cut line goes on where it stopped as long as Discord allows it.

use std::sync::{Arc, Weak};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio::time::{Instant, Interval, MissedTickBehavior};
use ws_client::tungstenite::Message;
use ws_client::tungstenite::protocol::WebSocketConfig;
use ws_client::{MaybeTlsStream, WebSocketStream};

use crate::command;
use crate::error::End;
use crate::reader::{FIRST, Reader, id_of};
use crate::session::{Ear, Farewell, Heard, Missed, Session};
use crate::source::Event;

/// Servers and their channels; nothing that needs a switch in the portal.
pub(crate) const PLACES: u64 = 1;
/// For a link also bans, emoji, webhooks, messages with their words, reactions and votes.
pub(crate) const EVERYTHING: u64 =
    PLACES | 1 << 2 | 1 << 3 | 1 << 5 | 1 << 9 | 1 << 10 | 1 << 15 | 1 << 24;
/// Who joins, leaves and gets which role; it has a switch of its own.
pub(crate) const MEMBERS: u64 = 1 << 1;
/// A large server arrives in one frame.
const MAX_FRAME: usize = 128 << 20;
const UNREACHABLE: u32 = 5;

/// Whether the line may come back after it dropped.
enum Dropped {
    /// Discord asked for it or the network did it: at once, from the same place.
    Resume,
    Retry,
    /// A gate has a reason not to talk now. Nothing is over.
    After(Duration),
    /// The token or the intents are refused; asking again changes nothing.
    ForGood,
}

/// What the line knows between two connections.
struct Memory {
    session: Option<Session>,
    ear: Option<Ear>,
    intents: u64,
    token: String,
    /// Discord sends again what was missed, until it says that it is through.
    is_replay: bool,
    /// Connections in a row that never came to stand.
    unreachable: u32,
    /// See `Config::is_gate`.
    is_gate: bool,
    /// This connection came as far as events.
    is_standing: bool,
    farewell: Arc<Farewell>,
}

/// How long to stay away from a gate that says "not now", and from one that does not know the key.
const NOT_NOW: Duration = Duration::from_secs(60);
const UNKNOWN_KEY: Duration = Duration::from_secs(5 * 60);

pub async fn listen(reader: Weak<Reader>, resume: Option<Session>, ear: Option<Ear>) {
    let Some(strong) = reader.upgrade() else {
        return;
    };
    let mut memory = Memory {
        session: resume,
        ear,
        intents: strong.intents,
        token: strong.http.token().bare().to_owned(),
        is_replay: false,
        unreachable: 0,
        is_gate: strong.config.is_gate,
        is_standing: false,
        farewell: strong.farewell.clone(),
    };
    let (first, slowest) = (strong.config.first_wait, strong.config.slowest_wait);
    drop(strong);
    let mut wait = first;
    loop {
        let started = Instant::now();
        let Some(strong) = reader.upgrade() else {
            return;
        };
        let address = address(&strong, memory.session.as_ref()).await;
        drop(strong);
        let dropped = match address {
            Some(address) => session(&reader, &address, &mut memory).await,
            None => Dropped::Retry,
        };
        if started.elapsed() > Duration::from_secs(300) || memory.is_gate && memory.is_standing {
            wait = first;
        }
        match dropped {
            Dropped::ForGood if memory.is_gate => return,
            Dropped::ForGood => {
                tracing::warn!("discord refused the bot's live connection");
                return;
            }
            Dropped::After(rest) => tokio::time::sleep(rest).await,
            // A line that lasted resumes at once; one that never stood waits like any other.
            Dropped::Resume
                if started.elapsed() > Duration::from_secs(2)
                    && (memory.is_standing || !memory.is_gate) => {}
            Dropped::Resume | Dropped::Retry => {
                tokio::time::sleep(wait).await;
                wait = (wait * 2).min(slowest);
            }
        }
        while memory.ear.as_ref().is_some_and(|ear| !ear.has_room()) {
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
    }
}

async fn address(reader: &Reader, session: Option<&Session>) -> Option<String> {
    let url = match session {
        // A gate that started anew can be somewhere else.
        Some(session) if !reader.config.is_gate => session.url.clone(),
        _ => {
            let answer = reader.http.get(FIRST, "/gateway/bot").await.ok()?;
            answer["url"].as_str()?.to_owned()
        }
    };
    Some(format!("{}/?v=10&encoding=json", url.trim_end_matches('/')))
}

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

async fn connect(address: &str) -> Option<Socket> {
    let limits = WebSocketConfig::default()
        .max_message_size(Some(MAX_FRAME))
        .max_frame_size(Some(MAX_FRAME));
    let connecting = ws_client::connect_async_with_config(address, Some(limits), false);
    let connected = tokio::time::timeout(Duration::from_secs(15), connecting).await;
    Some(connected.ok()?.ok()?.0)
}

fn beat_every(ms: u64) -> Interval {
    let mut beat = tokio::time::interval(Duration::from_millis(ms.max(1000)));
    beat.set_missed_tick_behavior(MissedTickBehavior::Delay);
    beat.reset();
    beat
}

impl Memory {
    /// Discord does not know the session any more.
    fn forget(&mut self) -> Dropped {
        self.session = None;
        Dropped::Retry
    }

    /// What a close code means for the session.
    fn closed(&mut self, code: u16) -> Dropped {
        if self.is_gate {
            return self.shut_by_gate(code);
        }
        match code {
            4004 | 4010..=4014 => Dropped::ForGood,
            4003 | 4007 | 4009 => self.forget(),
            _ => Dropped::Resume,
        }
    }

    fn shut_by_gate(&self, code: u16) -> Dropped {
        let rest = match code {
            4001 => NOT_NOW,
            4004 => UNKNOWN_KEY,
            _ => return Dropped::Resume,
        };
        if let Some(ear) = &self.ear {
            ear.tell(Heard::Shut);
        }
        Dropped::After(rest)
    }

    /// What a heartbeat says. A gate forgets everything up to it, so it gets what is stored.
    fn beat(&self) -> Value {
        let received = self.session.as_ref().map(|session| session.seq);
        let ear = self.ear.as_ref().filter(|_| self.is_gate);
        let number = match (received, ear) {
            (Some(received), Some(ear)) => Some(ear.stored(received)),
            _ => received,
        };
        json!({ "op": 1, "d": number })
    }

    /// Goes on with the session, or signs in when there is none.
    fn greeting(&self) -> Value {
        match &self.session {
            Some(session) => json!({ "op": 6, "d": {
                "token": self.token, "session_id": session.id, "seq": session.seq,
            } }),
            None => json!({ "op": 2, "d": {
                "token": self.token, "intents": self.intents,
                "properties": { "os": "linux", "browser": "slim-m", "device": "slim-m" },
            } }),
        }
    }

    /// Takes in one numbered frame and gives its event back, if it is about a server.
    fn take(&mut self, reader: &Arc<Reader>, mut frame: Value) {
        let seq = frame["s"].as_u64().unwrap_or(0);
        let name = frame["t"].as_str().unwrap_or("").to_owned();
        let data = frame["d"].take();
        let came = (!self.is_replay).then(std::time::Instant::now);
        if matches!(name.as_str(), "READY" | "RESUMED") {
            self.is_replay = false;
            self.is_standing = true;
        }
        if name == "READY" {
            let said = |field: &str| data[field].as_str().map(str::to_owned);
            self.session = said("session_id")
                .zip(said("resume_gateway_url"))
                .map(|(id, url)| Session { id, url, seq });
            if let (Some(ear), Some(session)) = (&self.ear, &self.session) {
                ear.tell(Heard::Fresh {
                    session: session.clone(),
                    missed: self.is_gate.then(|| missed(&data["missed"])).flatten(),
                    may_write: data["may_write"].as_bool().filter(|_| self.is_gate),
                });
            }
        }
        if let Some(session) = &mut self.session {
            session.seq = seq.max(session.seq);
        }
        let event = dispatch(reader, name, data);
        if let Some(ear) = &self.ear {
            ear.tell(Heard::Said(seq, event, came));
        }
    }
}

/// `None` when anything may have happened.
fn missed(said: &Value) -> Option<Missed> {
    let channels = said["channels"].as_object()?.iter();
    let channels = channels.filter_map(|(id, newest)| Some((id.parse().ok()?, id_of(newest))));
    Some(Missed {
        channels: channels.collect(),
        is_server: said["server"] != false,
    })
}

async fn session(reader: &Weak<Reader>, address: &str, memory: &mut Memory) -> Dropped {
    memory.is_standing = false;
    let Some(socket) = connect(address).await else {
        memory.unreachable += 1;
        // The place to resume at can be gone for good.
        return match memory.unreachable > UNREACHABLE {
            true => memory.forget(),
            false => Dropped::Retry,
        };
    };
    memory.unreachable = 0;
    let (mut send, mut receive) = socket.split();
    let mut beat = beat_every(40_000);
    let mut answered = true;
    let farewell = memory.farewell.clone();
    // Who waits for the last answer, and how many come before it.
    let mut leaving = None;
    loop {
        let frame = tokio::select! {
            asked = farewell.asked() => {
                leaving = Some((asked, usize::from(!answered)));
                if send.send(Message::text(memory.beat().to_string())).await.is_err() {
                    return Dropped::Resume;
                }
                continue;
            }
            _ = beat.tick() => {
                let heartbeat = memory.beat().to_string();
                if !std::mem::take(&mut answered) || send.send(Message::text(heartbeat)).await.is_err() {
                    return Dropped::Resume;
                }
                continue;
            }
            frame = receive.next() => frame,
        };
        let text = match frame {
            Some(Ok(Message::Text(text))) => text,
            Some(Ok(Message::Close(Some(close)))) => return memory.closed(close.code.into()),
            Some(Ok(
                Message::Ping(_) | Message::Pong(_) | Message::Binary(_) | Message::Frame(_),
            )) => continue,
            _ => return Dropped::Resume,
        };
        let Some(reader) = reader.upgrade() else {
            return Dropped::ForGood;
        };
        reader.heard();
        let Ok(frame) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        match frame["op"].as_u64() {
            Some(0) => {
                memory.take(&reader, frame);
                if memory.ear.as_ref().is_some_and(Ear::is_full) {
                    return Dropped::Resume;
                }
            }
            Some(1) => beat.reset_immediately(),
            Some(7) => return Dropped::Resume,
            Some(9) if frame["d"] == true => return Dropped::Resume,
            // A gate waits on this line for whoever tried to resume, and says then what was missed.
            Some(9) if memory.is_gate => {
                memory.session = None;
                memory.is_replay = false;
                let greeting = memory.greeting().to_string();
                if send.send(Message::text(greeting)).await.is_err() {
                    return Dropped::Retry;
                }
            }
            Some(9) => return memory.forget(),
            Some(10) => {
                beat = beat_every(frame["d"]["heartbeat_interval"].as_u64().unwrap_or(40_000));
                memory.is_replay = memory.session.is_some();
                let greeting = memory.greeting().to_string();
                if send.send(Message::text(greeting)).await.is_err() {
                    return Dropped::Resume;
                }
            }
            Some(11) => {
                answered = true;
                leaving = match leaving.take() {
                    Some((asked, 0)) => {
                        let _ = send.close().await;
                        let _ = asked.send(());
                        return Dropped::ForGood;
                    }
                    more => more.map(|(asked, left)| (asked, left - 1)),
                };
            }
            _ => {}
        }
    }
}

/// Acts on what concerns the agreement and passes the event on, if it is about a server.
fn dispatch(reader: &Arc<Reader>, name: String, data: Value) -> Option<Arc<Event>> {
    if reader.config.is_gate {
        // It passes on what is about this one server only, and ends agreements itself.
        let event = Arc::new(Event { name, data });
        let _ = reader.events.send(event.clone());
        return Some(event);
    }
    let guild = if name.starts_with("GUILD_") && data.get("guild_id").is_none() {
        id_of(&data["id"])
    } else {
        id_of(&data["guild_id"])
    }?;
    // Somebody else's server: not even looked at.
    if reader.config.only_guild.is_some_and(|only| only != guild) {
        return None;
    }
    match name.as_str() {
        "INTERACTION_CREATE" => {
            tokio::spawn(command::answer(reader.clone(), data));
            return None;
        }
        "GUILD_CREATE" | "GUILD_UPDATE" => {
            if let Some(owner) = id_of(&data["owner_id"]) {
                reader.shared.consents.owner_is(guild, owner);
            }
        }
        // `unavailable` is an outage, not a removal.
        "GUILD_DELETE" if data["unavailable"] != true => {
            reader.shared.consents.end(guild, End::BotRemoved);
        }
        _ => {}
    }
    let event = Arc::new(Event { name, data });
    let _ = reader.events.send(event.clone());
    Some(event)
}
