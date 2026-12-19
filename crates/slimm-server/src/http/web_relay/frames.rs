// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The relay's wire frames (decision 0149): what a page may send and the text the server answers with.

use std::sync::Arc;

use serde::Deserialize;
use serde_json::{Value, json};

/// The protocol version a `hello` must name.
pub(super) const PROTOCOL: u32 = 1;
/// Longest frame either side may send; checked before anything is parsed.
pub(super) const MAX_FRAME_BYTES: usize = 4096;
/// Longest ticket or resume token a `hello` may carry.
const MAX_SECRET_CHARS: usize = 128;

#[derive(Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub(super) enum ClientFrame {
    Hello {
        v: u32,
        #[serde(default)]
        ticket: Option<String>,
        #[serde(default)]
        resume: Option<String>,
    },
    Send {
        to: String,
        d: Value,
    },
    Ping {
        n: serde_json::Number,
    },
    Yield {
        #[serde(default)]
        off: bool,
    },
    /// Asks for this member's own saved value.
    Load,
    /// Replaces it; null forgets it.
    Save {
        d: Value,
    },
    /// One request to the key-value store.
    Store(super::data::Request),
}

/// What a first frame asks for: a new seat, or an old one back.
pub(super) enum Opening {
    Ticket(String),
    Resume(String),
}

/// The opening a first frame makes, or `None` when it is anything else.
pub(super) fn opening(text: &str) -> Option<Opening> {
    if text.len() > MAX_FRAME_BYTES {
        return None;
    }
    let Ok(ClientFrame::Hello { v, ticket, resume }) = serde_json::from_str(text) else {
        return None;
    };
    if v != PROTOCOL {
        return None;
    }
    match (ticket, resume) {
        (Some(t), None) if t.len() <= MAX_SECRET_CHARS => Some(Opening::Ticket(t)),
        (None, Some(r)) if r.len() <= MAX_SECRET_CHARS => Some(Opening::Resume(r)),
        _ => None,
    }
}

/// One seat as `welcome` and `join` name it.
pub(super) struct PeerName<'a> {
    pub(super) id: &'a str,
    pub(super) name: &'a str,
    pub(super) member: &'a str,
}

fn peer(p: &PeerName<'_>) -> Value {
    json!({"id": p.id, "name": p.name, "member": p.member})
}

pub(super) struct Welcome<'a> {
    pub(super) you: &'a str,
    pub(super) host: &'a str,
    pub(super) room: &'a str,
    pub(super) max_players: u32,
    pub(super) peers: Vec<PeerName<'a>>,
    pub(super) resume: &'a str,
    pub(super) shared_data: bool,
}

fn frame(value: &Value) -> Arc<str> {
    Arc::from(value.to_string())
}

pub(super) fn welcome(w: &Welcome<'_>) -> Arc<str> {
    frame(&json!({
        "t": "welcome", "v": PROTOCOL, "you": w.you, "host": w.host, "room": w.room,
        "max_players": w.max_players, "peers": w.peers.iter().map(peer).collect::<Vec<_>>(),
        "resume": w.resume, "store": super::data::offer(w.shared_data),
    }))
}

pub(super) fn join(p: &PeerName<'_>) -> Arc<str> {
    frame(&json!({"t": "join", "peer": peer(p)}))
}

pub(super) fn leave(id: &str) -> Arc<str> {
    frame(&json!({"t": "leave", "id": id}))
}

pub(super) fn host(id: &str) -> Arc<str> {
    frame(&json!({"t": "host", "id": id}))
}

pub(super) fn msg(from: &str, data: &Value) -> Arc<str> {
    frame(&json!({"t": "msg", "from": from, "d": data}))
}

pub(super) fn pong(n: &serde_json::Number) -> String {
    json!({"t": "pong", "n": n}).to_string()
}

pub(super) fn saved(data: &Value) -> String {
    json!({"t": "saved", "d": data}).to_string()
}

pub(super) fn stored(ok: bool) -> String {
    json!({"t": "stored", "ok": ok}).to_string()
}

pub(super) fn bye(reason: &str) -> String {
    json!({"t": "bye", "reason": reason}).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_hello_names_one_secret_and_the_right_version() {
        assert!(matches!(
            opening(r#"{"t":"hello","v":1,"ticket":"abc"}"#),
            Some(Opening::Ticket(t)) if t == "abc"
        ));
        assert!(matches!(
            opening(r#"{"t":"hello","v":1,"resume":"abc"}"#),
            Some(Opening::Resume(_))
        ));
        assert!(opening(r#"{"t":"hello","v":2,"ticket":"abc"}"#).is_none());
        assert!(opening(r#"{"t":"hello","v":1}"#).is_none());
        assert!(opening(r#"{"t":"hello","v":1,"ticket":"a","resume":"b"}"#).is_none());
        assert!(opening(r#"{"t":"ping","n":1}"#).is_none());
        assert!(opening("not json").is_none());
    }

    #[test]
    fn an_overlong_secret_or_frame_is_no_opening() {
        let long = "a".repeat(MAX_SECRET_CHARS + 1);
        assert!(opening(&format!(r#"{{"t":"hello","v":1,"ticket":"{long}"}}"#)).is_none());
        let huge = " ".repeat(MAX_FRAME_BYTES + 1);
        assert!(opening(&format!(r#"{{"t":"hello","v":1,"ticket":"a"}}{huge}"#)).is_none());
    }
}
