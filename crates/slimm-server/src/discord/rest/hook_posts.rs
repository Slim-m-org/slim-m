// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Posting through a webhook, and changing what was posted through it.

use axum::Json;
use axum::extract::{ConnectInfo, Request};
use axum::http::StatusCode;
use axum::http::header::CONTENT_TYPE;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use slimm_discord::channel::FORUM;
use slimm_discord::embed::Embed;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::message::Message;
use slimm_discord::time::iso;
use slimm_discord::user::User;
use slimm_discord::webhook::{NAME_MAX, PostBody};
use uuid::Uuid;

use super::caller::switch;
use super::hook::{Hook, PlainHook, own_picture};
use super::threads::{NAME_MAX as TITLE_MAX, post_with_thread, titled};
use crate::discord::cdn::point_at_own;
use crate::discord::channel_extras::{ThreadExtra, plain_name};
use crate::discord::compose::{Uploaded, change, draft, read, read_body};
use crate::discord::extras::{SentText, WebhookExtra};
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::ids::Ids;
use crate::discord::native::dto;
use crate::discord::posting::Bot;
use crate::hidden_chars::is_hidden_char;
use crate::http::OwnPicture;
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

/// The name a post asks for or the webhook's own, as sent and as people are shown it.
fn names(asked: Option<&str>, webhook: &str) -> Answer<(String, String)> {
    let asked = asked.filter(|name| !name.trim().is_empty());
    let name = asked.unwrap_or(webhook);
    let mut wrong = FieldErrors::default();
    wrong.length("username", name, 1, NAME_MAX);
    wrong.done()?;
    Ok((name.to_owned(), shown_name(name, webhook)))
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
        let store = self.view.store();
        let is_here = match store.thread_parent(found).await? {
            Some(parent) => parent.parent_channel_id == own,
            None => {
                let private = store.channel(found).await?;
                private.is_some_and(|thread| thread.private_under == Some(own))
            }
        };
        match is_here && self.view.sees(found).await? {
            true => Ok(found),
            false => Err(error::UNKNOWN_CHANNEL.into()),
        }
    }

    /// Whether posts here are threads with a title. A channel the bot no longer sees refuses the
    /// post itself.
    async fn is_forum(&self) -> Answer<bool> {
        let own = self.webhook.channel_id;
        if !self.view.sees(own).await? {
            return Ok(false);
        }
        let channel = self.view.store().channel(own).await?;
        let channel = channel.or_unknown(error::UNKNOWN_CHANNEL)?;
        Ok(self.view.channel(&channel).await?.kind == FORUM)
    }

    /// The title of the forum post that is asked for, if it is one.
    async fn title(&self, name: Option<&str>, thread: Option<Snowflake>) -> Answer<Option<String>> {
        if name.is_none() && thread.is_some() {
            return Ok(None);
        }
        match (self.is_forum().await?, name) {
            (true, Some(_)) if thread.is_some() => Err(error::FORUM_THREAD_TWICE.into()),
            (true, Some(name)) => {
                let mut wrong = FieldErrors::default();
                wrong.length("thread_name", &plain_name(name), 1, TITLE_MAX);
                wrong.done()?;
                Ok(Some(name.to_owned()))
            }
            (true, None) => Err(error::FORUM_NEEDS_THREAD.into()),
            (false, Some(_)) => Err(error::NOT_A_FORUM.into()),
            (false, None) => Ok(None),
        }
    }

    async fn body(
        &self,
        channel: ChannelId,
        request: Request,
    ) -> Answer<(PostBody, Vec<Uploaded>)> {
        let with = (&self.discord, &self.native);
        let (mut body, files) = read::<PostBody>(request, with, channel).await?;
        // A webhook replies to nothing, and the reply would show its holder the message.
        body.message.message_reference = None;
        Ok((body, files))
    }

    /// The message as Discord has it, whose channel is the thread it was asked for in.
    async fn show(&self, message: dto::Message, thread: Option<Snowflake>) -> Answer<Message> {
        let mut shown = self.view.message(message).await?;
        shown.channel_id = thread.unwrap_or(shown.channel_id);
        Ok(shown)
    }

    /// The picture a post asks for or the webhook's own.
    async fn picture(&self, asked: Option<&Value>) -> Answer<Option<String>> {
        let asked = asked.and_then(Value::as_str).map(str::trim);
        if let Some(asked) = asked.filter(|address| !address.is_empty()) {
            let mut address = asked.to_owned();
            point_at_own(&self.discord, std::iter::once(&mut address)).await?;
            return Ok(Some(address));
        }
        let at = own_picture(&self.discord, &self.webhook).await?;
        let own = |at| OwnPicture::Avatar(self.webhook.principal_id, at).to_string();
        Ok(at.map(own))
    }

    pub(super) async fn post(&self, asked: Asked, request: Request) -> Answer<Response> {
        let channel = self.place(asked.thread_id).await?;
        let (body, files) = self.body(channel, request).await?;
        let title = self.title(body.thread_name.as_deref(), asked.thread_id);
        let title = title.await?;
        let mut draft = match &title {
            Some(title) => titled(&self.view, channel, title, (body.message, files)).await?,
            None => draft(&self.view, channel, body.message, files).await?,
        };
        let (name, shown) = names(body.username.as_deref(), &self.webhook.label)?;
        let picture = self.picture(body.avatar_url.as_ref()).await?;
        let native = self.native.under(shown.clone(), picture);
        draft.extras.webhook = Some(WebhookExtra {
            id: self.webhook.id.0,
            name,
            shown,
        });
        let bot = Bot {
            native: &native,
            view: &self.view,
        };
        let (sent, thread) = match title {
            Some(title) => {
                let extra = ThreadExtra {
                    name: Some(SentText::new(&title, "")),
                    owner: Some(self.view.bot().0),
                    ..ThreadExtra::default()
                };
                let (sent, thread) = post_with_thread(bot, channel, draft, extra).await?;
                (sent, Some(self.view.ids().channel(thread).await?))
            }
            None => (bot.send(channel, draft, None).await?, asked.thread_id),
        };
        let store = self.view.store();
        store.touch_webhook_delivery(self.webhook.id).await?;
        match asked.wait {
            true => Ok(Json(self.show(sent, thread).await?).into_response()),
            false => Ok(StatusCode::NO_CONTENT.into_response()),
        }
    }

    /// A message this webhook posted; any other is as good as none.
    async fn own(&self, asked: &Asked, name: &str) -> Answer<(ChannelId, MessageId)> {
        let mut channel = self.place(asked.thread_id).await?;
        let id = Snowflake::parse(name).or_unknown(error::UNKNOWN_MESSAGE)?;
        let id = self.view.ids().find_message(id).await?;
        let id = id.or_unknown(error::UNKNOWN_MESSAGE)?;
        let thread = self.view.store().thread_parent(channel).await?;
        if let Some(thread) = thread.filter(|thread| thread.parent_message_id == id) {
            channel = thread.parent_channel_id;
        }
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
        let mut found = found.or_unknown(error::UNKNOWN_MESSAGE)?;
        found.channel_id = asked.thread_id.unwrap_or(found.channel_id);
        Ok(found)
    }

    pub(super) async fn edit(&self, asked: Asked, name: &str, request: Request) -> Answer<Message> {
        let place = self.own(&asked, name).await?;
        let (body, files) = self.body(place.0, request).await?;
        let draft = change(&self.view, place, body.message, files).await?;
        let changed = self.bot().edit(place, draft, None).await?;
        self.show(changed, asked.thread_id).await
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
        let body = read_body::<Option<Map<String, Value>>>(request).await?;
        let mut body = Value::Object(body.unwrap_or_default());
        if asked.thread_id.is_some() || !body["thread_name"].is_null() {
            let said = "A webhook a person made posts into its own channel only.";
            return Err(FieldErrors::one("thread_id", "BASE_TYPE_BAD_VALUE", said).into());
        }
        let wished = body["username"].as_str();
        let wished = wished.filter(|name| !name.trim().is_empty());
        let (_, name) = names(wished, &self.webhook.label)?;
        body["username"] = json!(wished.map(|_| &name));
        // The native address takes none of our pictures, and Discord has none of them to load.
        if let Some(address) = body["avatar_url"].as_str() {
            let mut address = address.to_owned();
            let ours = point_at_own(&self.discord, std::iter::once(&mut address)).await?;
            if !ours.is_empty() {
                body["avatar_url"] = Value::Null;
            }
        }
        let sent: Delivered = self.deliver(&body).await?;
        if !asked.wait {
            return Ok(StatusCode::NO_CONTENT.into_response());
        }
        let ids = Ids(&self.discord.app.store);
        let id = ids.out(Kind::Webhook, self.webhook.id.0).await?;
        let embeds: Option<Vec<Embed>> = serde_json::from_value(body["embeds"].clone()).ok();
        let embeds = embeds.unwrap_or_default();
        let mut author = User::new(id, name);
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
