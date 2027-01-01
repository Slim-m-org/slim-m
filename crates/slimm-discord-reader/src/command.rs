// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's `/move` command. Who asks is compared with the server's owner as
//! Discord names it at that moment, never with a role or a permission.

use std::sync::Arc;
use std::time::Duration;

use reqwest::Method;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::error::{End, ReadError};
use crate::http::Call;
use crate::reader::{FIRST, Reader, id_of};

const EPHEMERAL: u32 = 64;
const REPLY: u8 = 4;
const UPDATE: u8 = 7;
const AGREE: &str = "move:agree:";
const DECLINE: &str = "move:decline:";
/// Another Space may use the same bot and know the code or the copy, so its answer goes first.
const NOT_MINE_PAUSE: Duration = Duration::from_millis(1500);

const NOT_OWNER: &str = "Only the owner of this server can move it. Administrators cannot.";
const UNKNOWN_CODE: &str =
    "This code is not known here or has run out. Get a new one in the settings of your Space.";
/// The address in the question came with the request of whoever began the copy.
const UNSETTLED: &str =
    "\n**Check that address yourself:** the server behind it has not confirmed that it is its own.";
const FAILED: &str = "Discord did not say who owns this server. Try again in a moment.";
const STOPPED: &str = "Stopped. Nothing more is read from this server.";
const NOT_STOPPED: &str = "The copy could not be stopped for good. Please try again in a moment.";

pub async fn register(reader: &Arc<Reader>) -> Result<(), ReadError> {
    let command = json!({
        "name": "move",
        "type": 1,
        "description": "Copy this server into a slim-m Space. Only for the server's owner.",
        "default_member_permissions": "8",
        "contexts": [0],
        "options": [
            { "type": 1, "name": "start", "description": "Agree to a copy with the code your Space shows.",
              "options": [{ "type": 3, "name": "code", "description": "The code from your Space.", "required": true }] },
            { "type": 1, "name": "stop", "description": "Stop the copy to your Space." },
        ],
    });
    let app = reader.bot().application;
    let path = match reader.config.only_guild {
        Some(guild) => format!("/applications/{app}/guilds/{guild}/commands"),
        None => format!("/applications/{app}/commands"),
    };
    reader
        .http
        .call(FIRST, Call::new(Method::POST, &path).json(&command))
        .await?;
    Ok(())
}

/// What one press or command answers with.
struct Said {
    kind: u8,
    text: String,
    button: Option<Uuid>,
    is_link: bool,
}

impl Said {
    fn new(kind: u8, text: impl Into<String>) -> Self {
        Self {
            kind,
            text: text.into(),
            button: None,
            is_link: false,
        }
    }

    fn body(self) -> Value {
        let agree = if self.is_link {
            "Start sync"
        } else {
            "Copy this server"
        };
        let components = self.button.map_or_else(|| json!([]), |button| {
            json!([{ "type": 1, "components": [
                { "type": 2, "style": 3, "label": agree, "custom_id": format!("{AGREE}{button}") },
                { "type": 2, "style": 2, "label": "Cancel", "custom_id": format!("{DECLINE}{button}") },
            ] }])
        });
        json!({ "type": self.kind, "data": {
            "content": self.text, "flags": EPHEMERAL, "components": components,
            "allowed_mentions": { "parse": [] },
        } })
    }
}

/// Answers one interaction; anything that is not about `/move` is left alone.
pub async fn answer(reader: Arc<Reader>, event: Value) {
    // A copy and a link of the same bot both hear it.
    if !id_of(&event["id"]).is_some_and(|id| reader.shared.takes(id)) {
        return;
    }
    let Some(said) = decide(&reader, &event).await else {
        return;
    };
    let (Some(id), Some(token)) = (event["id"].as_str(), event["token"].as_str()) else {
        return;
    };
    if !id.bytes().all(|b| b.is_ascii_digit())
        || !token.bytes().all(|b| b.is_ascii_graphic() && b != b'/')
    {
        return;
    }
    let path = format!("/interactions/{id}/{token}/callback");
    // Refused when another Space that uses this bot answered first, which is fine.
    let _ = reader
        .http
        .call(FIRST, Call::new(Method::POST, &path).json(&said.body()))
        .await;
}

async fn decide(reader: &Arc<Reader>, event: &Value) -> Option<Said> {
    let guild = id_of(&event["guild_id"])?;
    let user = id_of(&event["member"]["user"]["id"])?;
    let data = &event["data"];
    match event["type"].as_u64()? {
        2 if data["name"] == "move" => {
            let sub = &data["options"][0];
            let owner = match reader.owner_now(guild).await {
                Ok((owner, server)) if owner == user => server,
                Ok(_) => return Some(Said::new(REPLY, NOT_OWNER)),
                Err(_) => return Some(Said::new(REPLY, FAILED)),
            };
            match sub["name"].as_str()? {
                "start" => Some(start(reader, guild, user, &owner, sub).await),
                "stop" => Some(stop(reader, guild).await),
                _ => None,
            }
        }
        3 => {
            let id = data["custom_id"].as_str()?;
            if let Some(button) = id.strip_prefix(DECLINE).and_then(|b| b.parse().ok()) {
                reader.shared.consents.decline(button);
                return Some(Said::new(UPDATE, "Nothing was started."));
            }
            let button = id.strip_prefix(AGREE)?.parse().ok()?;
            Some(pressed(reader, guild, user, button).await)
        }
        _ => None,
    }
}

async fn start(reader: &Arc<Reader>, guild: u64, user: u64, server: &Value, sub: &Value) -> Said {
    let code = sub["options"][0]["value"].as_str().unwrap_or_default();
    let Some((asked, button)) = reader.shared.consents.ask(code, guild, user) else {
        tokio::time::sleep(NOT_MINE_PAUSE).await;
        return Said::new(REPLY, UNKNOWN_CODE);
    };
    let name = server["name"]
        .as_str()
        .unwrap_or("this server")
        .replace(['*', '`'], "");
    let space = asked.space.replace('`', "");
    let what = match asked.is_link {
        true => format!(
            "Sync **{name}** with `{space}`?\nWhat is written, edited or deleted here keeps appearing there, in every \
             channel this bot can read, and its administrators can read all of it. Members there who linked their Discord \
             account can answer messages here. An answer appears under their own name, through a webhook, and only where \
             they may write themselves."
        ),
        false => format!(
            "Copy **{name}** to `{space}`?\nIt receives the channels, roles, emoji, members, bans, files and every \
             message this bot can read."
        ),
    };
    let warning = if asked.is_settled { "" } else { UNSETTLED };
    Said {
        kind: REPLY,
        button: Some(button),
        is_link: asked.is_link,
        text: format!("{what} Stop it at any time with `/move stop`.{warning}"),
    }
}

/// The owner is asked for again: the server may have changed hands since the command.
async fn pressed(reader: &Arc<Reader>, guild: u64, user: u64, button: Uuid) -> Said {
    let server = match reader.owner_now(guild).await {
        Ok((owner, server)) if owner == user => server,
        Ok(_) => return Said::new(UPDATE, NOT_OWNER),
        Err(_) => return Said::new(REPLY, FAILED),
    };
    let name = server["name"].as_str().unwrap_or_default();
    match reader.shared.consents.agree(button, (guild, name), user) {
        Some(agreement) => Said::new(
            UPDATE,
            format!(
                "Agreed. `{}` continues from here. Stop it with `/move stop`.",
                agreement.space.replace('`', "")
            ),
        ),
        None => {
            // The Space this button belongs to answers first.
            tokio::time::sleep(NOT_MINE_PAUSE).await;
            Said::new(UPDATE, UNKNOWN_CODE)
        }
    }
}

/// Reading ends at once. The answer waits until that is written down, or a restart would undo it.
async fn stop(reader: &Arc<Reader>, guild: u64) -> Said {
    let was_known = reader.shared.consents.end(guild, End::Stopped);
    let text = match (reader.on_stop)(guild, was_known).await {
        Some(was_written) if was_written || was_known => STOPPED,
        Some(_) => {
            tokio::time::sleep(NOT_MINE_PAUSE).await;
            "No copy or sync is running for this server."
        }
        None => NOT_STOPPED,
    };
    Said::new(REPLY, text)
}
