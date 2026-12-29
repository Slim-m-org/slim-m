// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sending, changing and deleting a bot's messages through the native routes,
//! with what those cannot hold kept beside them.

use axum::http::Method;
use serde_json::{Value, json};
use slimm_discord::error;
use uuid::Uuid;

use super::compose::{Draft, Pointer, native_ids};
use super::edited_files::{describe, files_after};
use super::extras::Extras;
use super::fault::{Answer, OrUnknown};
use super::forwarding::files_of;
use super::native::Native;
use super::native::dto::Message;
use super::view::View;
use crate::components::layout::{self, Piece};
use crate::ids::{ChannelId, MessageId};
use crate::store::now_ms;

/// How the native routes refuse a message with nothing in it.
const EMPTY: &str = "message content must not be empty";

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
        let by_webhook = draft.extras.webhook.is_some();
        let mut extras = draft.extras;
        let mut path = format!("/channels/{channel}/messages");
        let own = native_ids(&draft.files, false);
        let mut files: Vec<_> = own.iter().map(|id| (*id).to_owned()).collect();
        let (mut reply, mut ping, mut forward) = (None, false, None);
        match draft.reference {
            Some(Pointer::Reply { to, ping: loud }) => (reply, ping) = (Some(to), loud),
            Some(Pointer::Forward(of)) => {
                let taken = files_of(self.view, of).await?;
                files.extend(taken.into_iter().filter(|id| !own.contains(&id.as_str())));
                forward = Some(of);
            }
            None => {}
        }
        let mut body = json!({
            "id": id,
            "content": draft.content.unwrap_or_default(),
            "embeds": draft.embeds.unwrap_or_default(),
            "components": draft.components.unwrap_or_default(),
            "attachment_ids": files,
            "spoiler_attachment_ids": native_ids(&draft.files, true),
            "reply_to_id": reply,
            "mention_reply": ping,
            "forwarded_from_id": forward,
            "layout": draft.layout,
            "interaction_id": draft.press.map(|press| press.0),
        });
        if let Some(poll) = draft.poll {
            let shown: Vec<&str> = poll.options.iter().map(|one| one.shown.as_str()).collect();
            path.push_str("/polls");
            body = json!({
                "id": id, "content": body["content"], "question": poll.question,
                "options": shown, "close_at": now_ms() + poll.open_ms,
                "multiple": poll.allows_several, "reply_to_id": reply, "mention_reply": ping,
                "interaction_id": body["interaction_id"],
            });
            extras.poll = poll.options;
        }
        // Before the message, so the live event already finds it.
        let store = self.view.store();
        let extras = extras.write();
        store
            .set_discord_extras(MessageId(id), extras.as_deref())
            .await?;
        // The token of a webhook may be in other hands than the bot's.
        let mentioned = match by_webhook {
            true => Vec::new(),
            false => draft.mentioned,
        };
        let native = self.native.hiding_previews(draft.suppress);
        let native = native.mentioning(mentioned).silenced(draft.silent);
        let sent: Result<Message, _> = native.post(&path, &body).await;
        if sent.is_err() {
            store.set_discord_extras(MessageId(id), None).await?;
        }
        Ok(sent?)
    }

    /// Changes only what `draft` names. `press` is the click the change answers.
    pub(crate) async fn edit(
        self,
        (channel, id): (ChannelId, MessageId),
        mut draft: Draft,
        press: Option<Uuid>,
    ) -> Answer<Message> {
        let before = self.view.read_message(channel.0, id.0).await?;
        let before = before.or_unknown(error::UNKNOWN_MESSAGE)?;
        let is_own = before.author_id == Some(self.view.bot().0);
        if draft.poll.is_some() {
            return Err(error::EDIT_POLL.into());
        }
        if !is_own && !draft.is_only_flags() {
            return Err(error::EDIT_OTHERS_MESSAGE.into());
        }
        if before.poll.is_some() && !draft.is_only_flags() {
            return Err(error::EDIT_POLL.into());
        }
        let free = self.native.lookup();
        let mut native = self.native;
        let laid_out = self.view.store().layout_of_message(id).await?;
        let stays_text = laid_out.is_none() && draft.layout.is_none();
        if draft.suppress {
            hide_links(native, (channel, id)).await?;
            native = &free;
            // Hidden there, taken off here; those of a layout are its pictures for older apps and stay.
            let embeds = self.view.store().embeds_for_messages(&[id]).await?;
            if is_own && stays_text && !embeds.is_empty() {
                (draft.embeds, draft.named.embeds) = (Some(Vec::new()), true);
            }
        }
        if is_own {
            let bot = Bot { native, ..self };
            bot.change(&before, (draft, laid_out), press).await?;
        }
        let after = self.view.read_message(channel.0, id.0).await?;
        after.or_unknown(error::UNKNOWN_MESSAGE)
    }

    /// `laid_out` is the layout the message has, unless the draft brings another.
    async fn change(
        self,
        before: &Message,
        (mut draft, laid_out): (Draft, Option<Vec<Piece>>),
        press: Option<Uuid>,
    ) -> Answer<()> {
        let id = MessageId(before.id);
        let held = before.attachments.iter().map(|file| file.id.as_str());
        let store = self.view.store();
        let old = store.discord_extras_for(&[id]).await?.remove(&id);
        let mut extras = old.as_deref().map(Extras::read).unwrap_or_default();
        draft.keep_pictures(&extras);
        let laid_out = draft.layout.clone().or(laid_out);
        let placed = laid_out.as_deref().map(layout::files).unwrap_or_default();
        let files = files_after((before.id, held), &placed, &draft)?;
        if let Some(files) = &files {
            describe(&mut extras, files, &draft);
        }
        extras.replace(draft.extras, draft.named);
        store
            .set_discord_extras(id, extras.write().as_deref())
            .await?;

        let path = format!("/channels/{}/messages/{id}", before.channel_id);
        let free = self.native.lookup();
        let (mut native, mut changed) = (self.native, Ok(()));
        // First, so that a message losing its text still has the controls that stand in for it.
        let with_files = |mut body: Value| {
            if let Some(files) = &files {
                let ids: Vec<&str> = files.iter().map(|(id, _)| id.as_str()).collect();
                body["attachment_ids"] = json!(ids);
                body["spoiler_attachment_ids"] = json!(native_ids(&draft.files, true));
            }
            body
        };
        // An edit without a layout would take it away, so new files bring the old one along.
        if let Some(layout) = laid_out.as_ref()
            && (draft.layout.is_some() || files.is_some())
        {
            let body = with_files(json!({"content": "", "layout": layout}));
            changed = native.done(Method::PATCH, &path, Some(&body)).await;
            native = &free;
        }
        if let Some(rows) = &draft.components {
            let body = json!({"components": rows, "interaction_id": press});
            let path = format!("{path}/components");
            changed = native.done(Method::PUT, &path, Some(&body)).await;
            native = &free;
        }
        let texts = draft.named.content || draft.named.embeds || files.is_some();
        if changed.is_ok() && texts && laid_out.is_none() {
            let mut body =
                with_files(json!({"content": draft.content.as_ref().unwrap_or(&before.content)}));
            if let Some(embeds) = &draft.embeds {
                body["embeds"] = json!(embeds);
            }
            changed = native.done(Method::PATCH, &path, Some(&body)).await;
        }
        if let Err(refused) = changed {
            store.set_discord_extras(id, old.as_deref()).await?;
            return match refused.error == EMPTY {
                true => Err(error::EMPTY_MESSAGE.into()),
                false => Err(refused).or_unknown(error::UNKNOWN_MESSAGE),
            };
        }
        Ok(())
    }

    pub(crate) async fn delete(self, channel: ChannelId, id: MessageId) -> Answer<()> {
        let path = format!("/channels/{channel}/messages/{id}");
        let deleted = self.native.done(Method::DELETE, &path, None::<&()>).await;
        deleted.or_unknown(error::UNKNOWN_MESSAGE)
    }
}

/// Takes the previews of the links off a message, which cannot be undone here.
async fn hide_links(native: &Native, (channel, id): (ChannelId, MessageId)) -> Answer<()> {
    let path = format!("/channels/{channel}/messages/{id}/link-previews");
    let hidden = native.done(Method::DELETE, &path, None::<&()>).await;
    hidden.or_unknown(error::UNKNOWN_MESSAGE)
}
