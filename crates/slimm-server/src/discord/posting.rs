// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sending, changing and deleting a bot's messages through the native routes,
//! with what those cannot hold kept beside them.

use axum::http::Method;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use uuid::Uuid;

use super::cdn::file_id;
use super::compose::{Draft, FILES_MAX, Kept, Pointer, native_ids};
use super::extras::Extras;
use super::fault::{Answer, OrUnknown};
use super::native::Native;
use super::native::dto::Message;
use super::view::View;
use crate::components::layout::{self, Piece};
use crate::ids::{ChannelId, MessageId, UserId};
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
        // The token of a webhook may be in other hands than the bot's.
        if draft.extras.webhook.is_none() {
            self.bring_in(channel, &draft.mentioned).await?;
        }
        let mut extras = draft.extras;
        let mut path = format!("/channels/{channel}/messages");
        let (mut reply, mut ping, mut forward) = (None, false, None);
        match draft.reference {
            Some(Pointer::Reply { to, ping: loud }) => (reply, ping) = (Some(to), loud),
            Some(Pointer::Forward(of)) => forward = Some(of),
            None => {}
        }
        let mut body = json!({
            "id": id,
            "content": draft.content.unwrap_or_default(),
            "embeds": draft.embeds.unwrap_or_default(),
            "components": draft.components.unwrap_or_default(),
            "attachment_ids": native_ids(&draft.files, false),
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
            });
            extras.poll = poll.options;
        }
        // Before the message, so the live event already finds it.
        let store = self.view.store();
        let extras = extras.write();
        store
            .set_discord_extras(MessageId(id), extras.as_deref())
            .await?;
        let sent: Result<Message, _> = self.native.post(&path, &body).await;
        if sent.is_err() {
            store.set_discord_extras(MessageId(id), None).await?;
        }
        let mut sent = sent?;
        if draft.suppress {
            let free = self.native.lookup();
            hide_links(&free, (channel, MessageId(id))).await?;
            sent.link_previews_removed = true;
        }
        Ok(sent)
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
        let free = self.native.lookup();
        let mut native = self.native;
        let laid_out = match &draft.layout {
            Some(new) => Some(new.clone()),
            None => self.view.store().layout_of_message(id).await?,
        };
        if draft.suppress {
            hide_links(native, (channel, id)).await?;
            native = &free;
            // Hidden there, taken off here; those of a layout are its pictures for older apps and stay.
            let embeds = self.view.store().embeds_for_messages(&[id]).await?;
            if is_own && laid_out.is_none() && !embeds.is_empty() {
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

    /// `laid_out` is the layout the message has afterwards.
    async fn change(
        self,
        before: &Message,
        (draft, laid_out): (Draft, Option<Vec<Piece>>),
        press: Option<Uuid>,
    ) -> Answer<()> {
        let id = MessageId(before.id);
        let new = native_ids(&draft.files, false);
        let placed = laid_out.as_deref().map(layout::files).unwrap_or_default();
        let files = match new.is_empty() && draft.keep.is_none() {
            true => None,
            false => Some(files_after(before, (draft.keep.as_deref(), &placed), &new)?),
        };
        let store = self.view.store();
        let old = store.discord_extras_for(&[id]).await?.remove(&id);
        let mut extras = old.as_deref().map(Extras::read).unwrap_or_default();
        if let Some(files) = &files {
            for (id, text) in files {
                match text.as_deref() {
                    None => {}
                    Some("") => drop(extras.descriptions.remove(id)),
                    Some(text) => drop(extras.descriptions.insert(id.clone(), text.to_owned())),
                }
            }
            extras
                .descriptions
                .extend(draft.extras.descriptions.clone());
            let held = |id: &String| files.iter().any(|(held, _)| held == id);
            extras.descriptions.retain(|id, _| held(id));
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

/// A file a message has after an edit, with the description the edit gives it.
type Held = (String, Option<String>);

/// New files come after those that stay, and all stay unless the edit lists the ones it keeps.
/// One that is `placed` in the layout stays unlisted: a bot does not read it as an attachment.
fn files_after(
    before: &Message,
    (keep, placed): (Option<&[Kept]>, &[&str]),
    new: &[&str],
) -> Answer<Vec<Held>> {
    let mut held: Vec<Held> = Vec::new();
    for file in &before.attachments {
        let number = file_id(before.id, &file.id);
        match keep.map(|keep| keep.iter().find(|kept| kept.id == number)) {
            None => held.push((file.id.clone(), None)),
            Some(Some(kept)) => held.push((file.id.clone(), kept.description.clone())),
            Some(None) if placed.contains(&file.id.as_str()) => held.push((file.id.clone(), None)),
            Some(None) => {}
        }
    }
    for id in new {
        if !held.iter().any(|(known, _)| known == id) {
            held.push(((*id).to_owned(), None));
        }
    }
    if held.len() > FILES_MAX {
        let said = "Must be 10 or fewer in length.";
        return Err(FieldErrors::one("attachments", "BASE_TYPE_MAX_LENGTH", said).into());
    }
    Ok(held)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::discord::native::dto::Attachment;

    fn with_files(count: usize) -> Message {
        let file = |n: usize| Attachment {
            id: format!("{n:064x}"),
            ..Attachment::default()
        };
        Message {
            id: Uuid::now_v7(),
            attachments: (0..count).map(file).collect(),
            ..Message::default()
        }
    }

    #[test]
    fn a_message_never_gets_more_than_ten_files() {
        let new: Vec<String> = (100..109).map(|n| format!("{n:064x}")).collect();
        let new: Vec<&str> = new.iter().map(String::as_str).collect();
        let before = with_files(1);
        assert_eq!(files_after(&before, (None, &[]), &new).unwrap().len(), 10);
        assert!(files_after(&with_files(2), (None, &[]), &new).is_err());
        assert_eq!(
            files_after(&with_files(9), (Some(&[]), &[]), &new)
                .unwrap()
                .len(),
            9
        );
    }

    #[test]
    fn a_file_sent_again_is_not_there_twice() {
        let before = with_files(2);
        let again = before.attachments[0].id.clone();
        assert_eq!(
            files_after(&before, (None, &[]), &[&again]).unwrap().len(),
            2
        );
    }
}
