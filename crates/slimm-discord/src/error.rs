// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's error body: a code, a message and, for a bad field, its place in the request.

use serde::Serialize;
use serde_json::{Map, Value, json};

/// The JSON codes this server answers with, each with Discord's own words and HTTP status.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Code {
    pub code: u32,
    pub message: &'static str,
    pub status: u16,
}

const fn code(code: u32, message: &'static str, status: u16) -> Code {
    Code {
        code,
        message,
        status,
    }
}

/// A refusal in this server's own words, for what it is not going to have.
pub const fn never(message: &'static str) -> Code {
    code(0, message, 403)
}

pub const UNAUTHORIZED: Code = code(0, "401: Unauthorized", 401);
pub const NOT_FOUND: Code = code(0, "404: Not Found", 404);
pub const METHOD_NOT_ALLOWED: Code = code(0, "405: Method Not Allowed", 405);
pub const SERVER_ERROR: Code = code(0, "500: Internal Server Error", 500);
pub const FORUM_NEEDS_THREAD: Code = code(
    220_001,
    "Webhooks posted to forum channels must have a thread_name or thread_id",
    400,
);
pub const FORUM_THREAD_TWICE: Code = code(
    220_002,
    "Webhooks posted to forum channels cannot have both a thread_name and thread_id",
    400,
);
pub const NOT_A_FORUM: Code = code(
    220_003,
    "Webhooks can only create threads in forum channels",
    400,
);
pub const UNAVAILABLE: Code = code(0, "503: Service Unavailable", 503);
pub const UNKNOWN_APPLICATION: Code = code(10_002, "Unknown Application", 404);
pub const UNKNOWN_CHANNEL: Code = code(10_003, "Unknown Channel", 404);
pub const UNKNOWN_GUILD: Code = code(10_004, "Unknown Guild", 404);
pub const UNKNOWN_INVITE: Code = code(10_006, "Unknown Invite", 404);
pub const UNKNOWN_OVERWRITE: Code = code(10_009, "Unknown Overwrite", 404);
pub const UNKNOWN_MEMBER: Code = code(10_007, "Unknown Member", 404);
pub const UNKNOWN_MESSAGE: Code = code(10_008, "Unknown Message", 404);
pub const UNKNOWN_ROLE: Code = code(10_011, "Unknown Role", 404);
pub const UNKNOWN_USER: Code = code(10_013, "Unknown User", 404);
pub const UNKNOWN_EMOJI: Code = code(10_014, "Unknown Emoji", 404);
pub const UNKNOWN_WEBHOOK: Code = code(10_015, "Unknown Webhook", 404);
pub const UNKNOWN_BAN: Code = code(10_026, "Unknown Ban", 404);
pub const UNKNOWN_STICKER: Code = code(10_060, "Unknown Sticker", 404);
pub const UNKNOWN_SOUND: Code = code(10_097, "Unknown Soundboard Sound", 404);
pub const INVALID_STICKER: Code = code(50_081, "Invalid Sticker Sent", 400);
pub const UNKNOWN_ENTITLEMENT: Code = code(10_029, "Unknown Entitlement", 404);
pub const UNKNOWN_TEMPLATE: Code = code(10_057, "Unknown guild template", 404);
pub const UNKNOWN_STICKER_PACK: Code = code(10_061, "Unknown Sticker Pack", 404);
pub const UNKNOWN_INTERACTION: Code = code(10_062, "Unknown interaction", 404);
pub const UNKNOWN_COMMAND: Code = code(10_063, "Unknown application command", 404);
pub const UNKNOWN_COMMAND_PERMISSIONS: Code =
    code(10_066, "Unknown application command permissions", 404);
pub const UNKNOWN_VOICE_STATE: Code = code(10_065, "Unknown Voice State", 404);
pub const TOO_MANY_WEBHOOKS: Code = code(30_007, "Maximum number of webhooks reached (15)", 400);
pub const TOO_MANY_EMOJI: Code = code(30_008, "Maximum number of emojis reached", 400);
pub const UNKNOWN_STAGE: Code = code(10_067, "Unknown Stage Instance", 404);
pub const UNKNOWN_WELCOME: Code = code(10_069, "Unknown Guild Welcome Screen", 404);
pub const NOT_IN_VOICE: Code = code(40_032, "Target user is not connected to voice.", 400);
pub const FILE_TOO_LARGE: Code = code(40_005, "Request entity too large", 413);
pub const ALREADY_ACKNOWLEDGED: Code =
    code(40_060, "Interaction has already been acknowledged.", 400);
pub const TOO_MANY_FOLLOWUPS: Code = code(
    40_094,
    "This interaction has reached the maximum number of follow-up messages.",
    400,
);
pub const TOO_MANY_COMMANDS: Code = code(
    30_032,
    "Maximum number of application commands reached",
    400,
);
pub const RATE_LIMITED: Code = code(0, "You are being rate limited.", 429);
pub const MISSING_ACCESS: Code = code(50_001, "Missing Access", 403);
/// Discord knows no such refusal, and libraries show the text of the one they know.
pub const VOTES_ARE_SECRET: Code = code(
    50_001,
    "Missing Access: who voted for what is secret on this server",
    403,
);
pub const WIDGET_OFF: Code = code(50_004, "Widget Disabled", 403);
pub const EDIT_OTHERS_MESSAGE: Code = code(
    50_005,
    "Cannot edit a message authored by another user",
    403,
);
pub const EMPTY_MESSAGE: Code = code(50_006, "Cannot send an empty message", 400);
pub const CANNOT_DM: Code = code(50_007, "Cannot send messages to this user", 403);
pub const WRONG_CHANNEL_TYPE: Code =
    code(50_024, "Cannot execute action on this channel type", 400);
pub const MISSING_PERMISSIONS: Code = code(50_013, "Missing Permissions", 403);
pub const BULK_DELETE_COUNT: Code = code(
    50_016,
    "Provided too few or too many messages to delete. Must provide at least 2 and fewer than 100 messages to delete",
    400,
);
pub const INVALID_WEBHOOK_TOKEN: Code = code(50_027, "Invalid Webhook Token", 401);
pub const BULK_DELETE_TOO_OLD: Code = code(
    50_034,
    "You can only bulk delete messages that are under 14 days old.",
    400,
);
pub const REQUIRED_CHANNEL: Code = code(
    50_074,
    "Cannot delete a channel required for Community guilds",
    400,
);
pub const INVALID_ROLE: Code = code(50_028, "Invalid Role", 400);
pub const INVALID_FORM: Code = code(50_035, "Invalid Form Body", 400);
pub const BULK_BAN_FAILED: Code = code(500_000, "Failed to ban users", 400);
pub const THREAD_FULL: Code = code(
    30_033,
    "Maximum number of thread participants has been reached (1000)",
    400,
);
pub const THREAD_ARCHIVED: Code = code(50_083, "Thread is archived", 400);
pub const INVALID_JSON: Code = code(50_109, "The request body contains invalid JSON.", 400);
pub const EDIT_POLL: Code = code(520_004, "Cannot edit a poll message", 400);
pub const POLL_EMOJI: Code = code(520_005, "Cannot use an emoji included with the poll", 400);
pub const NOT_A_POLL: Code = code(520_006, "Cannot expire a non-poll message", 400);
pub const REACTION_BLOCKED: Code = code(90_001, "Reaction was blocked", 403);
pub const HAS_THREAD: Code = code(
    160_004,
    "A thread has already been created for this message",
    400,
);
pub const TOO_MANY_THREADS: Code = code(160_006, "Maximum number of active threads reached", 400);
/// Not one of Discord's, which keeps any number of threads that are put away.
pub const TOO_MANY_THREADS_KEPT: Code = code(
    160_006,
    "Maximum number of private threads reached, archived ones included. Delete some of them",
    400,
);
pub const OVERLOADED: Code = code(
    130_000,
    "API resource is currently overloaded. Try again a little later",
    503,
);

#[derive(Debug, Clone, Serialize)]
pub struct ErrorBody {
    pub message: String,
    pub code: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub errors: Option<Value>,
}

impl From<Code> for ErrorBody {
    fn from(code: Code) -> Self {
        Self {
            message: code.message.to_owned(),
            code: code.code,
            errors: None,
        }
    }
}

/// Bad fields collected into Discord's nested form, addressed as `embeds.0.title`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct FieldErrors(Map<String, Value>);

impl FieldErrors {
    pub fn one(path: &str, code: &str, message: impl Into<String>) -> Self {
        let mut errors = Self::default();
        errors.add(path, code, message);
        errors
    }

    /// A value of the wrong type. What the reader says may quote all that was sent.
    pub fn unreadable(path: &str, wrong: &serde_json::Error) -> Self {
        let mut errors = Self::default();
        errors.unreadable_at(path, wrong);
        errors
    }

    /// The same beside other mistakes.
    pub fn unreadable_at(&mut self, path: &str, wrong: &serde_json::Error) {
        const SHOWN: usize = 200;
        let said: String = wrong.to_string().chars().take(SHOWN).collect();
        self.add(path, "BASE_TYPE_BAD_TYPE", said);
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// An empty `path` puts the error on the body itself.
    pub fn add(&mut self, path: &str, code: &str, message: impl Into<String>) {
        let mut level = &mut self.0;
        for step in path.split('.').filter(|step| !step.is_empty()) {
            level = level
                .entry(step)
                .or_insert_with(|| json!({}))
                .as_object_mut()
                .expect("only objects are stored at a step");
        }
        let entry = json!({"code": code, "message": message.into()});
        match level.entry("_errors").or_insert_with(|| json!([])) {
            Value::Array(list) => list.push(entry),
            _ => unreachable!("_errors is always a list"),
        }
    }

    pub fn required(&mut self, path: &str) {
        self.add(path, "BASE_TYPE_REQUIRED", "This field is required");
    }

    /// Checks a text's length in characters, as Discord counts it.
    pub fn length(&mut self, path: &str, text: &str, min: usize, max: usize) {
        let count = text.chars().count();
        if count < min || count > max {
            let said = match min {
                0 => format!("Must be {max} or fewer in length."),
                _ => format!("Must be between {min} and {max} in length."),
            };
            let code = if min == 0 {
                "BASE_TYPE_MAX_LENGTH"
            } else {
                "BASE_TYPE_BAD_LENGTH"
            };
            self.add(path, code, said);
        }
    }

    pub fn into_body(self) -> ErrorBody {
        ErrorBody {
            errors: Some(Value::Object(self.0)),
            ..ErrorBody::from(INVALID_FORM)
        }
    }

    /// `Ok` when nothing was found wrong.
    pub fn done(self) -> Result<(), Self> {
        if self.is_empty() { Ok(()) } else { Err(self) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn errors_nest_by_field_and_index() {
        let mut errors = FieldErrors::default();
        errors.required("embeds.0.fields.2.name");
        errors.length("content", &"x".repeat(2001), 0, 2000);
        let body = serde_json::to_value(errors.into_body()).unwrap();
        assert_eq!(body["code"], 50_035);
        assert_eq!(
            body["errors"]["embeds"]["0"]["fields"]["2"]["name"]["_errors"][0]["code"],
            "BASE_TYPE_REQUIRED"
        );
        assert_eq!(
            body["errors"]["content"]["_errors"][0]["message"],
            "Must be 2000 or fewer in length."
        );
    }

    #[test]
    fn nothing_wrong_is_ok() {
        let mut errors = FieldErrors::default();
        errors.length("name", "fine", 1, 32);
        assert!(errors.done().is_ok());
    }
}
