// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a link writes into a server, under the agreement of its owner.

use std::fmt;
use std::sync::Arc;

use reqwest::Method;
use serde_json::{Value, json};

use crate::error::ReadError;
use crate::http::{Call, Http, Upload};
use crate::moving::Move;
use crate::reader::{Config, FIRST, Token, id_of};
use crate::source::Source;

/// The address of a webhook is all it takes to write with it.
#[derive(Clone, PartialEq, Eq)]
pub struct Webhook {
    pub id: u64,
    pub channel: u64,
    pub name: String,
    pub token: String,
}

impl fmt::Debug for Webhook {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Webhook({}, {})", self.id, self.name)
    }
}

impl Webhook {
    /// Somebody else's comes without its key.
    fn read(value: &Value) -> Option<Self> {
        Some(Self {
            id: id_of(&value["id"])?,
            channel: id_of(&value["channel_id"])?,
            name: value["name"].as_str().unwrap_or("").to_owned(),
            token: value["token"].as_str()?.to_owned(),
        })
    }

    fn path(&self, message: Option<u64>, how: &str) -> String {
        let Self { id, token, .. } = self;
        match message {
            Some(message) => format!("/webhooks/{id}/{token}/messages/{message}{how}"),
            None => format!("/webhooks/{id}/{token}{how}"),
        }
    }

    /// Deletes itself, which needs neither the bot nor an agreement. `key` is for a gate.
    pub async fn remove(&self, config: &Config, key: Option<&str>) -> Result<(), ReadError> {
        let http = Http::new(Token::new(key.unwrap_or("")), config)?;
        let path = self.path(None, "");
        match http
            .call(FIRST, Call::new(Method::DELETE, &path).open())
            .await
        {
            Ok(_) | Err(ReadError::NotFound | ReadError::Webhook) => Ok(()),
            Err(err) => Err(err),
        }
    }
}

pub struct Writer {
    moving: Arc<Move>,
}

fn in_thread(thread: Option<u64>, or: char) -> String {
    thread.map_or_else(String::new, |thread| format!("{or}thread_id={thread}"))
}

fn escape(emoji: &str) -> String {
    let mut out = String::new();
    for byte in emoji.bytes() {
        match byte {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'_' | b'-' => out.push(byte as char),
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn switch(is_on: bool) -> Method {
    if is_on { Method::PUT } else { Method::DELETE }
}

impl Writer {
    pub(crate) fn new(moving: Arc<Move>) -> Self {
        Self { moving }
    }

    pub fn source(&self) -> Arc<dyn Source> {
        self.moving.clone()
    }

    async fn ask(&self, call: Call<'_>) -> Result<Value, ReadError> {
        self.moving.ask(FIRST, call).await
    }

    /// The webhooks of a channel that show their key: this bot's own.
    pub async fn webhooks(&self, channel: u64) -> Result<Vec<Webhook>, ReadError> {
        let path = format!("/channels/{channel}/webhooks");
        let all = self.ask(Call::new(Method::GET, &path)).await?;
        let all = all.as_array().into_iter().flatten();
        Ok(all.filter_map(Webhook::read).collect())
    }

    pub async fn make_webhook(&self, channel: u64, name: &str) -> Result<Webhook, ReadError> {
        let path = format!("/channels/{channel}/webhooks");
        let body = json!({ "name": name });
        let made = self
            .ask(Call::new(Method::POST, &path).json(&body).once())
            .await?;
        Webhook::read(&made)
            .ok_or_else(|| ReadError::Unavailable("a webhook without a key".to_owned()))
    }

    /// The channel a webhook writes to now: whoever manages webhooks can move it.
    pub async fn place_of(&self, hook: &Webhook) -> Result<u64, ReadError> {
        let path = hook.path(None, "");
        let now = self.ask(Call::new(Method::GET, &path).open()).await?;
        id_of(&now["channel_id"]).ok_or(ReadError::Webhook)
    }

    /// Deletes a webhook. One that is gone already is fine.
    pub async fn unmake_webhook(&self, hook: &Webhook) -> Result<(), ReadError> {
        let path = hook.path(None, "");
        match self.ask(Call::new(Method::DELETE, &path).open()).await {
            Ok(_) | Err(ReadError::NotFound | ReadError::Webhook) => Ok(()),
            Err(err) => Err(err),
        }
    }

    /// Posts once and gives the message back. [`ReadError::Unavailable`] means nobody knows
    /// whether it was posted.
    pub async fn post(
        &self,
        hook: &Webhook,
        thread: Option<u64>,
        (body, files): (&Value, &[Upload]),
    ) -> Result<Value, ReadError> {
        let path = hook.path(None, &format!("?wait=true{}", in_thread(thread, '&')));
        let call = Call::new(Method::POST, &path).json(body).files(files);
        self.ask(call.once().open()).await
    }

    pub async fn edit(
        &self,
        (hook, message): (&Webhook, u64),
        thread: Option<u64>,
        body: &Value,
    ) -> Result<Value, ReadError> {
        let path = hook.path(Some(message), &in_thread(thread, '?'));
        self.ask(Call::new(Method::PATCH, &path).json(body).open())
            .await
    }

    /// Somebody's membership in the server.
    pub async fn member(&self, person: u64) -> Result<Value, ReadError> {
        let path = format!("/guilds/{}/members/{person}", self.moving.guild_id());
        self.ask(Call::new(Method::GET, &path)).await
    }

    /// Deletes a message with the bot's own right. One that is gone already is fine.
    pub async fn delete(&self, channel: u64, message: u64) -> Result<(), ReadError> {
        let path = format!("/channels/{channel}/messages/{message}");
        self.done(Call::new(Method::DELETE, &path)).await
    }

    /// Deletes a message of a webhook, which needs no right of the bot. [`ReadError::NotFound`]
    /// can also mean that the webhook belongs to another channel by now.
    pub async fn take_back(
        &self,
        (hook, message): (&Webhook, u64),
        thread: Option<u64>,
    ) -> Result<(), ReadError> {
        let path = hook.path(Some(message), &in_thread(thread, '?'));
        self.ask(Call::new(Method::DELETE, &path).open()).await?;
        Ok(())
    }

    async fn done(&self, call: Call<'_>) -> Result<(), ReadError> {
        match self.ask(call).await {
            Ok(_) | Err(ReadError::NotFound) => Ok(()),
            Err(err) => Err(err),
        }
    }

    /// `emoji` is a character, or `name:id` for one of the server's own.
    pub async fn react(
        &self,
        (channel, message): (u64, u64),
        emoji: &str,
        is_on: bool,
    ) -> Result<(), ReadError> {
        let emoji = escape(emoji);
        let path = format!("/channels/{channel}/messages/{message}/reactions/{emoji}/@me");
        self.ask(Call::new(switch(is_on), &path)).await.map(|_| ())
    }

    pub async fn pin(&self, channel: u64, message: u64, is_on: bool) -> Result<(), ReadError> {
        let path = format!("/channels/{channel}/messages/pins/{message}");
        self.ask(Call::new(switch(is_on), &path)).await.map(|_| ())
    }

    /// Opens a thread on a message. Its id is the message's, so asking twice finds the first.
    pub async fn thread_on(
        &self,
        channel: u64,
        message: u64,
        name: &str,
    ) -> Result<u64, ReadError> {
        let path = format!("/channels/{channel}/messages/{message}/threads");
        let body = json!({ "name": name, "auto_archive_duration": 10080 });
        match self.ask(Call::new(Method::POST, &path).json(&body)).await {
            Ok(_) | Err(ReadError::Refused { code: 160_004, .. }) => Ok(message),
            Err(err) => Err(err),
        }
    }

    /// Makes a channel; one try, like every change that would be done twice.
    pub async fn make_channel(&self, about: &Value) -> Result<Value, ReadError> {
        let path = format!("/guilds/{}/channels", self.moving.guild_id());
        self.ask(Call::new(Method::POST, &path).json(about).once())
            .await
    }

    pub async fn change_channel(&self, channel: u64, about: &Value) -> Result<Value, ReadError> {
        let path = format!("/channels/{channel}");
        self.ask(Call::new(Method::PATCH, &path).json(about)).await
    }

    pub async fn remove_channel(&self, channel: u64) -> Result<(), ReadError> {
        let path = format!("/channels/{channel}");
        self.done(Call::new(Method::DELETE, &path)).await
    }
}
