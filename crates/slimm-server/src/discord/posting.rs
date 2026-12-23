// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sending, changing and deleting a bot's messages through the native routes,
//! with what those cannot hold kept beside them.

use axum::http::Method;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use uuid::Uuid;

use super::cdn::file_id;
use super::compose::{Draft, Pointer, native_ids};
use super::extras::Extras;
use super::fault::{Answer, OrUnknown};
use super::native::Native;
use super::native::dto::Message;
use super::view::View;
use crate::ids::{ChannelId, MessageId, UserId};

/// A bot at work: how it acts, and how it sees.
#[derive(Clone, Copy)]
pub(crate) struct Bot<'a> {
    pub(crate) native: &'a Native,
    pub(crate) view: &'a View,
}

impl Bot<'_> {
    /// `id` is the new message's own, when it was promised before the message existed.
    pub(crate) async fn send(
        self,
        channel: ChannelId,
        draft: Draft,
        id: Option<Uuid>,
    ) -> Answer<Message> {
        if draft.is_empty() {
            return Err(error::EMPTY_MESSAGE.into());
        }
        let id = id.unwrap_or_else(Uuid::now_v7);
        self.bring_in(channel, &draft.mentioned).await?;
        let (mut reply, mut ping, mut forward) = (None, false, None);
        match draft.reference {
            Some(Pointer::Reply { to, ping: loud }) => (reply, ping) = (Some(to), loud),
            Some(Pointer::Forward(of)) => forward = Some(of),
            None => {}
        }
        let body = json!({
            "id": id,
            "content": draft.content.unwrap_or_default(),
            "embeds": draft.embeds.unwrap_or_default(),
            "components": draft.components.unwrap_or_default(),
            "attachment_ids": native_ids(&draft.files, false),
            "spoiler_attachment_ids": native_ids(&draft.files, true),
            "reply_to_id": reply,
            "mention_reply": ping,
            "forwarded_from_id": forward,
        });
        // Before the message, so the live event already finds it.
        let store = self.view.store();
        let extras = draft.extras.write();
        store
            .set_discord_extras(MessageId(id), extras.as_deref())
            .await?;
        let sent = self
            .native
            .post(&format!("/channels/{channel}/messages"), &body)
            .await;
        if sent.is_err() {
            store.set_discord_extras(MessageId(id), None).await?;
        }
        Ok(sent?)
    }

    /// Whoever is mentioned in a private thread comes into it, as there, if they may and the bot
    /// may bring them. Before the message, or they would not hear of it.
    async fn bring_in(self, channel: ChannelId, people: &[UserId]) -> Answer<()> {
        if people.is_empty() {
            return Ok(());
        }
        let thread = self.view.store().channel(channel).await?;
        if !thread.is_some_and(|thread| thread.private_under.is_some()) {
            return Ok(());
        }
        let native = self.native.lookup();
        for person in people {
            let path = format!("/channels/{channel}/thread-members/{person}");
            let brought = native.done(Method::PUT, &path, None::<&()>).await;
            if let Err(refused) = brought {
                tracing::debug!(status = %refused.status, "a mentioned member stays out");
            }
        }
        Ok(())
    }

    /// Changes only what `draft` names. `press` is the click the change answers.
    pub(crate) async fn edit(
        self,
        (channel, id): (ChannelId, MessageId),
        draft: Draft,
        press: Option<Uuid>,
    ) -> Answer<Message> {
        let before = self.view.read_message(channel.0, id.0).await?;
        let before = before.or_unknown(error::UNKNOWN_MESSAGE)?;
        if before.author_id != Some(self.view.bot().0) {
            return Err(error::EDIT_OTHERS_MESSAGE.into());
        }
        same_files(&before, &draft)?;
        let store = self.view.store();
        let old = store.discord_extras_for(&[id]).await?.remove(&id);
        let mut extras = old.as_deref().map(Extras::read).unwrap_or_default();
        extras.replace(draft.extras, draft.named);
        store
            .set_discord_extras(id, extras.write().as_deref())
            .await?;

        let path = format!("/channels/{channel}/messages/{id}");
        let mut changed = Ok(());
        // First, so that a message losing its text still has the controls that stand in for it.
        if let Some(rows) = &draft.components {
            let body = json!({"components": rows, "interaction_id": press});
            let path = format!("{path}/components");
            changed = self.native.done(Method::PUT, &path, Some(&body)).await;
        }
        if changed.is_ok() && (draft.named.content || draft.named.embeds) {
            let mut body = json!({"content": draft.content.as_ref().unwrap_or(&before.content)});
            if let Some(embeds) = draft.embeds {
                body["embeds"] = Value::from(embeds);
            }
            changed = self.native.done(Method::PATCH, &path, Some(&body)).await;
        }
        if let Err(refused) = changed {
            store.set_discord_extras(id, old.as_deref()).await?;
            return Err(refused).or_unknown(error::UNKNOWN_MESSAGE);
        }
        let after = self.view.read_message(channel.0, id.0).await?;
        after.or_unknown(error::UNKNOWN_MESSAGE)
    }

    pub(crate) async fn delete(self, channel: ChannelId, id: MessageId) -> Answer<()> {
        let path = format!("/channels/{channel}/messages/{id}");
        let deleted = self.native.done(Method::DELETE, &path, None::<&()>).await;
        deleted.or_unknown(error::UNKNOWN_MESSAGE)
    }
}

/// A sent message's files cannot change natively, and saying so beats losing them silently.
fn same_files(before: &Message, draft: &Draft) -> Answer<()> {
    let kept = draft.keep.as_ref().is_none_or(|keep| {
        let held =
            |file: &super::native::dto::Attachment| keep.contains(&file_id(before.id, &file.id));
        before.attachments.iter().all(held)
    });
    if draft.files.is_empty() && kept {
        return Ok(());
    }
    Err(files_are_fixed().into())
}

pub(crate) fn files_are_fixed() -> FieldErrors {
    let said = "This server cannot change the files of a message that was already sent.";
    FieldErrors::one("attachments", "ATTACHMENTS_NOT_EDITABLE", said)
}
