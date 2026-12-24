// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The live connection: opcodes, close codes, intents and the first frames.

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub mod op {
    pub const DISPATCH: u8 = 0;
    pub const HEARTBEAT: u8 = 1;
    pub const IDENTIFY: u8 = 2;
    pub const PRESENCE_UPDATE: u8 = 3;
    pub const VOICE_STATE_UPDATE: u8 = 4;
    pub const RESUME: u8 = 6;
    pub const RECONNECT: u8 = 7;
    pub const REQUEST_GUILD_MEMBERS: u8 = 8;
    pub const INVALID_SESSION: u8 = 9;
    pub const HELLO: u8 = 10;
    pub const HEARTBEAT_ACK: u8 = 11;
    pub const REQUEST_SOUNDBOARD_SOUNDS: u8 = 31;
    pub const REQUEST_CHANNEL_INFO: u8 = 43;
}

/// Why the server ends a connection; libraries decide from it whether to come back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u16)]
pub enum Close {
    UnknownError = 4000,
    UnknownOpcode = 4001,
    DecodeError = 4002,
    NotAuthenticated = 4003,
    AuthenticationFailed = 4004,
    AlreadyAuthenticated = 4005,
    InvalidSeq = 4007,
    RateLimited = 4008,
    SessionTimedOut = 4009,
    InvalidShard = 4010,
    ShardingRequired = 4011,
    InvalidApiVersion = 4012,
    InvalidIntents = 4013,
    DisallowedIntents = 4014,
}

impl Close {
    pub fn reason(self) -> &'static str {
        match self {
            Self::UnknownError => "Unknown error.",
            Self::UnknownOpcode => "Unknown opcode.",
            Self::DecodeError => "Error while decoding payload.",
            Self::NotAuthenticated => "Not authenticated.",
            Self::AuthenticationFailed => "Authentication failed.",
            Self::AlreadyAuthenticated => "Already authenticated.",
            Self::InvalidSeq => "Invalid seq.",
            Self::RateLimited => "Rate limited.",
            Self::SessionTimedOut => "Session timed out.",
            Self::InvalidShard => "Invalid shard.",
            Self::ShardingRequired => "Sharding required.",
            Self::InvalidApiVersion => "Invalid API version.",
            Self::InvalidIntents => "Invalid intent(s).",
            Self::DisallowedIntents => "Disallowed intent(s).",
        }
    }
}

pub mod intent {
    pub const GUILDS: u64 = 1 << 0;
    pub const GUILD_MEMBERS: u64 = 1 << 1;
    pub const GUILD_MODERATION: u64 = 1 << 2;
    pub const GUILD_EXPRESSIONS: u64 = 1 << 3;
    pub const GUILD_INTEGRATIONS: u64 = 1 << 4;
    pub const GUILD_WEBHOOKS: u64 = 1 << 5;
    pub const GUILD_INVITES: u64 = 1 << 6;
    pub const GUILD_VOICE_STATES: u64 = 1 << 7;
    pub const GUILD_PRESENCES: u64 = 1 << 8;
    pub const GUILD_MESSAGES: u64 = 1 << 9;
    pub const GUILD_MESSAGE_REACTIONS: u64 = 1 << 10;
    pub const GUILD_MESSAGE_TYPING: u64 = 1 << 11;
    pub const DIRECT_MESSAGES: u64 = 1 << 12;
    pub const DIRECT_MESSAGE_REACTIONS: u64 = 1 << 13;
    pub const DIRECT_MESSAGE_TYPING: u64 = 1 << 14;
    pub const MESSAGE_CONTENT: u64 = 1 << 15;
    pub const GUILD_SCHEDULED_EVENTS: u64 = 1 << 16;
    pub const AUTO_MODERATION_CONFIGURATION: u64 = 1 << 20;
    pub const AUTO_MODERATION_EXECUTION: u64 = 1 << 21;
    pub const GUILD_MESSAGE_POLLS: u64 = 1 << 24;
    pub const DIRECT_MESSAGE_POLLS: u64 = 1 << 25;
}

/// The highest intent bit a library may set; anything above it is a mistake.
const INTENT_BITS: u32 = 26;

pub fn valid_intents(intents: u64) -> bool {
    intents >> INTENT_BITS == 0
}

/// Whether a session with `intents` receives `event`; `dm` picks the private-message half.
pub fn wants(intents: u64, event: &str, dm: bool) -> bool {
    let either = |guild, private| if dm { private } else { guild };
    let needed = match event {
        "GUILD_CREATE"
        | "GUILD_UPDATE"
        | "GUILD_DELETE"
        | "GUILD_ROLE_CREATE"
        | "GUILD_ROLE_UPDATE"
        | "GUILD_ROLE_DELETE"
        | "CHANNEL_CREATE"
        | "CHANNEL_UPDATE"
        | "CHANNEL_DELETE"
        | "THREAD_CREATE"
        | "THREAD_UPDATE"
        | "THREAD_DELETE"
        | "THREAD_LIST_SYNC"
        // Without the intent for members it only tells a bot about itself, which its sender sees to.
        | "THREAD_MEMBERS_UPDATE"
        | "THREAD_MEMBER_UPDATE" => intent::GUILDS,
        "CHANNEL_PINS_UPDATE" => either(intent::GUILDS, intent::DIRECT_MESSAGES),
        "GUILD_MEMBER_ADD"
        | "GUILD_MEMBER_UPDATE"
        | "GUILD_MEMBER_REMOVE" => intent::GUILD_MEMBERS,
        "GUILD_AUDIT_LOG_ENTRY_CREATE" | "GUILD_BAN_ADD" | "GUILD_BAN_REMOVE" => {
            intent::GUILD_MODERATION
        }
        "GUILD_EMOJIS_UPDATE"
        | "GUILD_STICKERS_UPDATE"
        | "GUILD_SOUNDBOARD_SOUND_CREATE"
        | "GUILD_SOUNDBOARD_SOUND_UPDATE"
        | "GUILD_SOUNDBOARD_SOUND_DELETE"
        | "GUILD_SOUNDBOARD_SOUNDS_UPDATE" => intent::GUILD_EXPRESSIONS,
        "WEBHOOKS_UPDATE" => intent::GUILD_WEBHOOKS,
        "INVITE_CREATE" | "INVITE_DELETE" => intent::GUILD_INVITES,
        "VOICE_STATE_UPDATE" | "VOICE_CHANNEL_EFFECT_SEND" => intent::GUILD_VOICE_STATES,
        "PRESENCE_UPDATE" => intent::GUILD_PRESENCES,
        "MESSAGE_CREATE" | "MESSAGE_UPDATE" | "MESSAGE_DELETE" => {
            either(intent::GUILD_MESSAGES, intent::DIRECT_MESSAGES)
        }
        "MESSAGE_DELETE_BULK" => intent::GUILD_MESSAGES,
        "MESSAGE_REACTION_ADD"
        | "MESSAGE_REACTION_REMOVE"
        | "MESSAGE_REACTION_REMOVE_ALL"
        | "MESSAGE_REACTION_REMOVE_EMOJI" => either(
            intent::GUILD_MESSAGE_REACTIONS,
            intent::DIRECT_MESSAGE_REACTIONS,
        ),
        "TYPING_START" => either(intent::GUILD_MESSAGE_TYPING, intent::DIRECT_MESSAGE_TYPING),
        "MESSAGE_POLL_VOTE_ADD" | "MESSAGE_POLL_VOTE_REMOVE" => {
            either(intent::GUILD_MESSAGE_POLLS, intent::DIRECT_MESSAGE_POLLS)
        }
        _ => return true,
    };
    intents & needed != 0
}

/// A frame in either direction. Its fields are written in Discord's order, with the name before the
/// data: some libraries pick the type of an event as they read and fail when it comes later.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Frame {
    #[serde(default)]
    pub t: Option<String>,
    #[serde(default)]
    pub s: Option<u64>,
    pub op: u8,
    #[serde(default)]
    pub d: Value,
}

impl Frame {
    pub fn control(op: u8, d: Value) -> Self {
        Self {
            op,
            d,
            s: None,
            t: None,
        }
    }

    pub fn event(name: &str, seq: u64, d: Value) -> Self {
        Self {
            op: op::DISPATCH,
            d,
            s: Some(seq),
            t: Some(name.to_owned()),
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Identify {
    pub token: String,
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    pub intents: Option<u64>,
    pub shard: Option<[u32; 2]>,
    pub presence: Option<Value>,
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    pub large_threshold: Option<u64>,
    pub compress: Option<bool>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Resume {
    pub token: String,
    pub session_id: String,
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    pub seq: Option<u64>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct RequestMembers {
    pub guild_id: Value,
    pub query: Option<String>,
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    pub limit: Option<u64>,
    #[serde(deserialize_with = "crate::loose::flag")]
    pub presences: bool,
    pub user_ids: Value,
    pub nonce: Option<String>,
}

/// What a bot asks for with Update Voice State. No channel means that it leaves.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct VoiceAsk {
    pub guild_id: Value,
    pub channel_id: Value,
    #[serde(deserialize_with = "crate::loose::flag")]
    pub self_mute: bool,
    #[serde(deserialize_with = "crate::loose::flag")]
    pub self_deaf: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_event_needs_its_intent_and_an_interaction_none() {
        assert!(wants(intent::GUILD_MESSAGES, "MESSAGE_CREATE", false));
        assert!(!wants(intent::GUILD_MESSAGES, "MESSAGE_CREATE", true));
        assert!(wants(intent::DIRECT_MESSAGES, "MESSAGE_CREATE", true));
        assert!(!wants(0, "GUILD_MEMBER_ADD", false));
        assert!(wants(0, "INTERACTION_CREATE", false));
        assert!(wants(0, "READY", false));
    }

    #[test]
    fn a_frame_names_its_event_before_the_data() {
        let text = |frame: Frame| serde_json::to_string(&frame).unwrap();
        let event = Frame::event("READY", 1, Value::Bool(true));
        assert_eq!(text(event), r#"{"t":"READY","s":1,"op":0,"d":true}"#);
        let control = Frame::control(op::HEARTBEAT_ACK, Value::Null);
        assert_eq!(text(control), r#"{"t":null,"s":null,"op":11,"d":null}"#);
    }

    /// As Kord, the Kotlin library, writes them. Discord does not take a shard that way.
    #[test]
    fn a_session_starts_with_numbers_written_as_text() {
        let sent =
            serde_json::json!({"token": "t", "intents": "3257983", "large_threshold": "250"});
        let read: Identify = serde_json::from_value(sent).unwrap();
        assert_eq!(
            (read.intents, read.large_threshold),
            (Some(3_257_983), Some(250))
        );
        let shard = serde_json::json!({"token": "t", "shard": ["0", "1"]});
        assert!(serde_json::from_value::<Identify>(shard).is_err());
    }

    /// erlpack writes what a JavaScript bot left undefined as nil, which reads as null.
    #[test]
    fn a_frame_may_name_what_it_leaves_open() {
        let sent = serde_json::json!({"guild_id": "1", "query": null, "limit": 0, "presences": null,
            "user_ids": ["2"], "nonce": "n"});
        let read: RequestMembers = serde_json::from_value(sent).unwrap();
        assert!(!read.presences && read.query.is_none());
        let sent = serde_json::json!({"guild_id": "1", "channel_id": "2", "self_mute": null, "self_deaf": null});
        let read: VoiceAsk = serde_json::from_value(sent).unwrap();
        assert!(!read.self_mute && !read.self_deaf);
    }

    #[test]
    fn intents_past_the_last_are_refused() {
        assert!(valid_intents(intent::DIRECT_MESSAGE_POLLS | 1));
        assert!(!valid_intents(1 << 26));
    }
}
