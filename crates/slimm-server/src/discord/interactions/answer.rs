// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The messages a bot answers an interaction with, public or private.

use axum::http::{Method, StatusCode};
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::message::Message as WireMessage;
use uuid::Uuid;

use super::cause;
use crate::components::layout;
use crate::discord::compose::{Draft, native_ids};
use crate::discord::edited_files::{describe, files_after};
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::posting::Bot;
use crate::discord::view::View;
use crate::ids::{ChannelId, MessageId};
use crate::store::Interaction;

/// One interaction, as the bot it was sent to answers it.
#[derive(Clone, Copy)]
pub(crate) struct Answering<'a> {
    pub(crate) bot: Bot<'a>,
    pub(crate) interaction: &'a Interaction,
}

/// A message that is out. Failing to show it to the bot does not take it back.
pub(crate) struct Posted {
    pub(crate) id: MessageId,
    pub(crate) shown: Answer<WireMessage>,
}

#[derive(Deserialize)]
struct Made {
    id: Uuid,
}

impl<'a> Answering<'a> {
    fn view(self) -> &'a View {
        self.bot.view
    }

    fn channel(self) -> ChannelId {
        self.interaction.channel_id
    }

    /// Tells the person that the bot is on it, so their control stops waiting.
    pub(crate) async fn acknowledge(self) -> Answer<()> {
        let id = self.interaction.id;
        let path = format!("/channels/{}/interactions/{id}/ack", self.channel());
        let done = self
            .bot
            .native
            .lookup()
            .done(Method::POST, &path, None::<&()>)
            .await;
        done.or_unknown(error::UNKNOWN_INTERACTION)
    }

    /// `promised` is the id a public message was announced under before it existed.
    pub(crate) async fn send(self, mut draft: Draft, promised: Option<Uuid>) -> Answer<Posted> {
        draft.extras.interaction = Some(cause(self.view().store(), self.interaction).await?);
        if draft.ephemeral {
            return self.send_private(draft).await;
        }
        draft.press = Some(self.interaction.id);
        let sent = self.bot.send(self.channel(), draft, promised).await?;
        let id = MessageId(sent.id);
        let shown = self.view().message(sent).await.map_err(Fault::from);
        Ok(Posted { id, shown })
    }

    async fn send_private(self, draft: Draft) -> Answer<Posted> {
        if draft.is_empty() {
            return Err(error::EMPTY_MESSAGE.into());
        }
        if draft.poll.is_some() {
            let said = "This server has no polls that only one person sees.";
            return Err(FieldErrors::one("poll", "BASE_TYPE_BAD_VALUE", said).into());
        }
        let body = json!({
            "interaction_id": self.interaction.id.0,
            "content": draft.content.unwrap_or_default(),
            "embeds": draft.embeds.unwrap_or_default(),
            "components": draft.components.unwrap_or_default(),
            "attachment_ids": native_ids(&draft.files, false),
            "spoiler_attachment_ids": native_ids(&draft.files, true),
            "layout": draft.layout,
        });
        let path = format!("/channels/{}/ephemeral-messages", self.channel());
        let made = match self.bot.native.post::<Made>(&path, &body).await {
            // Spent for good, unlike a rate limit, so a library must not wait and retry.
            Err(refused)
                if refused.status == StatusCode::TOO_MANY_REQUESTS
                    && refused.retry_after_seconds.is_none() =>
            {
                return Err(error::TOO_MANY_FOLLOWUPS.into());
            }
            made => made.or_unknown(error::UNKNOWN_INTERACTION)?,
        };
        let id = MessageId(made.id);
        let held = self.view().discord.app.hub.private_messages();
        held.set_extras(id, draft.extras.write());
        let shown = self.private(id).await;
        Ok(Posted { id, shown })
    }

    async fn private(self, id: MessageId) -> Answer<WireMessage> {
        let held = self.view().held(id).or_unknown(error::UNKNOWN_MESSAGE)?;
        Ok(self.view().private_message(&held).await?)
    }

    pub(crate) async fn read(self, id: MessageId) -> Answer<WireMessage> {
        let found = self.view().any_message(self.channel(), id).await?;
        found.or_unknown(error::UNKNOWN_MESSAGE)
    }

    /// `press` says that the change is itself the answer to a press on that message.
    pub(crate) async fn edit(
        self,
        id: MessageId,
        draft: Draft,
        press: bool,
    ) -> Answer<WireMessage> {
        if self.view().held(id).is_some() {
            return self.edit_private(id, draft, press).await;
        }
        let place = (self.channel(), id);
        let press = press.then_some(self.interaction.id.0);
        let changed = self.bot.edit(place, draft, press).await?;
        Ok(self.view().message(changed).await?)
    }

    async fn edit_private(
        self,
        id: MessageId,
        mut draft: Draft,
        press: bool,
    ) -> Answer<WireMessage> {
        let before = self.view().held(id).or_unknown(error::UNKNOWN_MESSAGE)?;
        let mut extras = self.view().extras_of(id).await?;
        draft.keep_pictures(&extras);
        let press = press.then_some(self.interaction.id.0);
        let stays = !(draft.named.content || draft.named.embeds || draft.named.components);
        let before_layout = before.message.layout.as_ref().map(|layout| &layout.pieces);
        let layout = draft.layout.as_ref().or(before_layout.filter(|_| stays));
        let held = before.message.attachments.iter();
        let held = (id.0, held.map(|file| file.id.as_str()));
        let placed = layout
            .map(|pieces| layout::files(pieces))
            .unwrap_or_default();
        let files = files_after(held, &placed, &draft)?;
        if let Some(files) = &files {
            describe(&mut extras, files, &draft);
        }
        let ids = files.map(|files| files.into_iter().map(|(id, _)| id).collect::<Vec<_>>());
        let kept = match draft.embeds {
            Some(embeds) => serde_json::Value::from(embeds),
            None => self.view().native_embeds(&before)?,
        };
        let mut body = match layout {
            Some(layout) => json!({"content": "", "layout": layout}),
            None => json!({
                "content": draft.content.unwrap_or_else(|| before.message.content.clone()),
                "embeds": kept,
                "components": draft.components.unwrap_or_else(|| before.message.components.clone()),
            }),
        };
        body["interaction_id"] = json!(press);
        body["attachment_ids"] = json!(ids);
        body["spoiler_attachment_ids"] = json!(native_ids(&draft.files, true));
        let path = format!("/channels/{}/ephemeral-messages/{id}", self.channel());
        let done = self.bot.native.done(Method::PUT, &path, Some(&body)).await;
        done.or_unknown(error::UNKNOWN_MESSAGE)?;
        extras.replace(draft.extras, draft.named);
        let held = self.view().discord.app.hub.private_messages();
        held.set_extras(id, extras.write());
        self.private(id).await
    }

    /// A private message only stops working; the person's client drops it by itself.
    pub(crate) async fn delete(self, id: MessageId) -> Answer<()> {
        if self.view().held(id).is_some() {
            self.view().discord.app.hub.private_messages().forget(id);
            return Ok(());
        }
        self.bot.delete(self.channel(), id).await
    }
}
