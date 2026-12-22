// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Posting through a webhook, and changing what was posted through it.

use axum::Json;
use axum::extract::{ConnectInfo, Request};
use axum::http::StatusCode;
use axum::http::header::CONTENT_TYPE;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::embed::Embed;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::message::Message;
use slimm_discord::time::iso;
use slimm_discord::user::User;
use slimm_discord::webhook::{NAME_MAX, PostBody};
use uuid::Uuid;

use super::caller::switch;
use super::hook::{Hook, PlainHook};
use crate::discord::compose::{Draft, draft, read, read_body};
use crate::discord::extras::WebhookExtra;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::ids::Ids;
use crate::discord::posting::Bot;
use crate::hidden_chars::is_hidden_char;
use crate::ids::{ChannelId, MessageId};
use crate::limits::MAX_NAME_CHARS;
use crate::ratelimit::Class;

#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Asked {
    #[serde(deserialize_with = "switch")]
    wait: bool,
    thread_id: Option<Snowflake>,
}

/// What people are shown of a name that Discord would take and this server would not.
fn shown_name(name: &str, webhook: &str) -> String {
    let kept = name.chars().filter(|c| !is_hidden_char(*c));
    let kept: String = kept.take(MAX_NAME_CHARS).collect();
    match crate::hidden_chars::draws_nothing(&kept) {
        true => webhook.to_owned(),
        false => kept.trim().to_owned(),
    }
}

impl Hook {
    /// The webhook's channel, or a thread of it that the bot sees.
    async fn place(&self, thread: Option<Snowflake>) -> Answer<ChannelId> {
        let own = self.webhook.channel_id;
        let Some(thread) = thread else {
            return Ok(own);
        };
        let found = self.view.ids().find_channel(thread).await?;
        let found = found.or_unknown(error::UNKNOWN_CHANNEL)?;
        let parent = self.view.store().thread_parent(found).await?;
        let is_here = parent.is_some_and(|parent| parent.parent_channel_id == own);
        match is_here && self.view.sees(found).await? {
            true => Ok(found),
            false => Err(error::UNKNOWN_CHANNEL.into()),
        }
    }

    async fn draft(&self, channel: ChannelId, request: Request) -> Answer<(PostBody, Draft)> {
        let with = (&self.discord, &self.native);
        let (mut body, files) = read::<PostBody>(request, with, channel).await?;
        // A webhook replies to nothing, and the reply would show its holder the message.
        body.message.message_reference = None;
        let message = std::mem::take(&mut body.message);
        Ok((body, draft(&self.view, channel, message, files).await?))
    }

    pub(super) async fn post(&self, asked: Asked, request: Request) -> Answer<Response> {
        let channel = self.place(asked.thread_id).await?;
        let (body, mut draft) = self.draft(channel, request).await?;
        if body.thread_name.is_some() {
            return Err(error::NOT_A_FORUM.into());
        }
        let name = body.username.filter(|name| !name.trim().is_empty());
        let name = name.unwrap_or_else(|| self.webhook.label.clone());
        let mut wrong = FieldErrors::default();
        wrong.length("username", &name, 1, NAME_MAX);
        wrong.done()?;
        let native = self.native.under(shown_name(&name, &self.webhook.label));
        draft.extras.webhook = Some(WebhookExtra {
            id: self.webhook.id.0,
            name,
        });
        let bot = Bot {
            native: &native,
            view: &self.view,
        };
        let sent = bot.send(channel, draft, None).await?;
        let store = self.view.store();
        store.touch_webhook_delivery(self.webhook.id).await?;
        match asked.wait {
            true => Ok(Json(self.view.message(sent).await?).into_response()),
            false => Ok(StatusCode::NO_CONTENT.into_response()),
        }
    }

    /// A message this webhook posted; any other is as good as none.
    async fn own(&self, asked: &Asked, name: &str) -> Answer<(ChannelId, MessageId)> {
        let channel = self.place(asked.thread_id).await?;
        let id = Snowflake::parse(name).or_unknown(error::UNKNOWN_MESSAGE)?;
        let id = self.view.ids().find_message(id).await?;
        let id = id.or_unknown(error::UNKNOWN_MESSAGE)?;
        let by = self.view.extras_of(id).await?.webhook;
        match by.is_some_and(|by| by.id == self.webhook.id.0) {
            true => Ok((channel, id)),
            false => Err(error::UNKNOWN_MESSAGE.into()),
        }
    }

    pub(super) async fn read(&self, asked: Asked, name: &str) -> Answer<Message> {
        self.native.charge(&self.discord, Class::AuthedRead)?;
        let (channel, id) = self.own(&asked, name).await?;
        let found = self.view.any_message(channel, id).await?;
        found.or_unknown(error::UNKNOWN_MESSAGE)
    }

    pub(super) async fn edit(&self, asked: Asked, name: &str, request: Request) -> Answer<Message> {
        let place = self.own(&asked, name).await?;
        let (_, draft) = self.draft(place.0, request).await?;
        let changed = self.bot().edit(place, draft, None).await?;
        Ok(self.view.message(changed).await?)
    }

    pub(super) async fn delete(&self, asked: Asked, name: &str) -> Answer<StatusCode> {
        let (channel, id) = self.own(&asked, name).await?;
        self.bot().delete(channel, id).await?;
        Ok(StatusCode::NO_CONTENT)
    }
}

#[derive(Deserialize)]
struct Delivered {
    id: Uuid,
    created_at: i64,
}

impl PlainHook {
    /// Hands the body to the native address, which takes the same shape and leaves out what a
    /// webhook of a person cannot do.
    pub(super) async fn post(&self, asked: Asked, request: Request) -> Answer<Response> {
        let body: Value = read_body::<Option<Value>>(request)
            .await?
            .unwrap_or(json!({}));
        if asked.thread_id.is_some() || !body["thread_name"].is_null() {
            let said = "A webhook a person made posts into its own channel only.";
            return Err(FieldErrors::one("thread_id", "BASE_TYPE_BAD_VALUE", said).into());
        }
        let sent: Delivered = self.deliver(&body).await?;
        if !asked.wait {
            return Ok(StatusCode::NO_CONTENT.into_response());
        }
        let ids = Ids(&self.discord.app.store);
        let id = ids.out(Kind::Webhook, self.webhook.id.0).await?;
        let name = body["username"].as_str().unwrap_or(&self.webhook.label);
        let embeds: Option<Vec<Embed>> = serde_json::from_value(body["embeds"].clone()).ok();
        let embeds = embeds.unwrap_or_default();
        let mut author = User::new(id, name.to_owned());
        author.bot = true;
        let message = Message {
            id: ids.message(MessageId(sent.id)).await?,
            channel_id: ids.channel(self.webhook.channel_id).await?,
            author,
            content: body["content"].as_str().unwrap_or_default().to_owned(),
            embeds: embeds.into_iter().map(Embed::echoed).collect(),
            timestamp: iso(sent.created_at),
            webhook_id: Some(id),
            ..Message::default()
        };
        Ok(Json(message).into_response())
    }

    async fn deliver(&self, body: &Value) -> Answer<Delivered> {
        let path = format!("/webhooks/{}/{}?wait=true", self.webhook.id, self.token);
        let mut request = Request::post(path)
            .header(CONTENT_TYPE, "application/json")
            .body(body.to_string().into())
            .map_err(anyhow::Error::from)?;
        // The native limit counts by address, which it reads from these.
        for (name, value) in &self.parts.headers {
            if name.as_str().contains("forwarded") || name == "x-real-ip" {
                request.headers_mut().append(name, value.clone());
            }
        }
        type Peer = ConnectInfo<std::net::SocketAddr>;
        if let Some(peer) = self.parts.extensions.get::<Peer>() {
            request.extensions_mut().insert(*peer);
        }
        let reply = crate::discord::native::ask(self.discord.native.clone(), request).await;
        let reply = reply.or_unknown(error::UNKNOWN_WEBHOOK)?;
        let sent = serde_json::from_slice(&reply).map_err(anyhow::Error::from)?;
        Ok(sent)
    }
}

#[cfg(test)]
mod tests {
    use super::shown_name;

    #[test]
    fn a_name_people_cannot_be_shown_is_cut_or_replaced() {
        assert_eq!(shown_name("Mia", "hook"), "Mia");
        assert_eq!(shown_name("M\u{202e}ia", "hook"), "Mia");
        assert_eq!(shown_name("\u{200b}", "hook"), "hook");
        assert_eq!(shown_name(&"x".repeat(80), "hook").len(), 64);
    }
}
