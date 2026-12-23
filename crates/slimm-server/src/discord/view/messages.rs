// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages. A page is translated at once, so a hundred of them cost as many
//! reads as one.

use std::collections::{HashMap, HashSet};

use serde_json::{Value, json};
use slimm_discord::attachment::Attachment;
use slimm_discord::emoji::Reaction;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::interaction;
use slimm_discord::message::{
    FLAG_COMPONENTS_V2, FLAG_HAS_THREAD, FLAG_SUPPRESS_EMBEDS, FLAG_VOICE_MESSAGE,
    Message as WireMessage, Reference, TYPE_CHAT_INPUT_COMMAND, TYPE_CONTEXT_MENU_COMMAND,
    TYPE_DEFAULT, TYPE_REPLY,
};
use slimm_discord::text::{DiscordNames, NamedEmoji, NativeToken, scan_native, to_discord};
use slimm_discord::time::{iso, iso_opt};
use slimm_discord::user::User;
use uuid::Uuid;

use super::View;
use super::emoji::shown_name;
use super::people::deleted_user;
use crate::discord::cdn;
use crate::discord::extras::{Extras, InteractionExtra, WebhookExtra};
use crate::discord::native::dto::{Attachment as NativeFile, Message};
use crate::http::{OwnPicture, webhook_pictures};
use crate::ids::{ChannelId, MessageId, RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::Embed;

/// What is read once for a whole page.
pub(super) struct Page {
    names: DiscordNames,
    pub(super) extras: HashMap<MessageId, Extras>,
    pub(super) embeds: HashMap<MessageId, Vec<Embed>>,
    /// The pictures of posts through webhooks, for those who have one.
    hook_pictures: HashMap<MessageId, Option<String>>,
    pinned: HashSet<MessageId>,
    key: [u8; 32],
}

impl Page {
    /// The account and the hash of the picture a post was shown with, if it is an account's here.
    fn hook_picture(&self, id: MessageId) -> Option<(Uuid, String)> {
        let name = self.hook_pictures.get(&id)?.as_deref()?;
        match OwnPicture::read(name)? {
            OwnPicture::Avatar(UserId(account), at) => {
                let hash = super::picture_hash(&self.key, "avatar", account, at);
                Some((account, hash))
            }
            _ => None,
        }
    }
}

impl View {
    pub(crate) async fn message(&self, message: Message) -> anyhow::Result<WireMessage> {
        let mut one = self.messages(vec![message]).await?;
        one.pop()
            .ok_or_else(|| anyhow::anyhow!("one message in, none out"))
    }

    /// These messages with the ones they reply to inside, one level deep, as Discord does.
    pub(crate) async fn messages(&self, list: Vec<Message>) -> anyhow::Result<Vec<WireMessage>> {
        let mut parents: HashMap<Uuid, Message> = HashMap::new();
        for message in &list {
            let Some(parent) = message.reply_to_id.filter(|id| !parents.contains_key(id)) else {
                continue;
            };
            let near = list.iter().find(|m| m.id == parent).cloned();
            let found = match near {
                Some(found) => Some(found),
                None => self.read_message(message.channel_id, parent).await?,
            };
            parents.extend(found.map(|found| (parent, found)));
        }
        let page = self.page(list.iter().chain(parents.values())).await?;
        let mut wire = Vec::with_capacity(list.len());
        for message in &list {
            let parent = message.reply_to_id.and_then(|id| parents.get(&id));
            wire.push(self.replying(message, parent, &page).await?);
        }
        Ok(wire)
    }

    /// One message whose `parent` was read already.
    pub(super) async fn with_parent(
        &self,
        message: &Message,
        parent: Option<&Message>,
    ) -> anyhow::Result<WireMessage> {
        let page = self.page(std::iter::once(message).chain(parent)).await?;
        self.replying(message, parent, &page).await
    }

    async fn replying(
        &self,
        message: &Message,
        parent: Option<&Message>,
        page: &Page,
    ) -> anyhow::Result<WireMessage> {
        let mut wire = self.one(message, page).await?;
        if message.reply_to_id.is_some() {
            wire.referenced_message = Some(match parent {
                Some(parent) => Some(Box::new(self.one(parent, page).await?)),
                None => None,
            });
        }
        Ok(wire)
    }

    /// One message by its native address; `None` when it is gone.
    pub(crate) async fn read_message(
        &self,
        channel: Uuid,
        id: Uuid,
    ) -> anyhow::Result<Option<Message>> {
        match self
            .native
            .get(&format!("/channels/{channel}/messages/{id}"))
            .await
        {
            Ok(message) => Ok(Some(message)),
            Err(refused) if refused.status.is_client_error() => Ok(None),
            Err(refused) => Err(refused.into()),
        }
    }

    pub(super) async fn page<'a>(
        &self,
        list: impl Iterator<Item = &'a Message> + Clone,
    ) -> anyhow::Result<Page> {
        let ids: Vec<MessageId> = list.clone().map(|m| MessageId(m.id)).collect();
        let stored = self.store().discord_extras_for(&ids).await?;
        let extras: HashMap<_, _> = stored
            .into_iter()
            .map(|(id, body)| (id, Extras::read(&body)))
            .collect();
        let callers = extras
            .values()
            .filter_map(|e| e.interaction.as_ref().map(|i| i.user));
        self.meet(list.clone().filter_map(|m| m.author_id).chain(callers))
            .await?;
        let texts = list.clone().map(|m| m.content.as_str());
        let forwarded = list.filter_map(|m| m.forwarded.as_ref().map(|f| f.content.as_str()));
        Ok(Page {
            names: self.names_in(texts.chain(forwarded)).await?,
            extras,
            embeds: self
                .store()
                .embeds_for_messages(&ids)
                .await?
                .into_iter()
                .collect(),
            hook_pictures: webhook_pictures::of(self.store(), &ids).await?,
            pinned: self.store().pinned_among(&ids).await?,
            key: self.store().discord_key().await?,
        })
    }

    /// Looks up every name these texts mention.
    pub(crate) async fn names_in<'a>(
        &self,
        texts: impl Iterator<Item = &'a str>,
    ) -> anyhow::Result<DiscordNames> {
        let mut names = DiscordNames::default();
        let (mut people, mut roles, mut emoji) = (HashSet::new(), false, false);
        for text in texts {
            for (_, token) in scan_native(text) {
                match token {
                    NativeToken::User(name) => drop(people.insert(name.to_lowercase())),
                    NativeToken::Role(_) => roles = true,
                    NativeToken::Emoji(_) => emoji = true,
                    NativeToken::Channel(id) => {
                        if let Ok(channel) = Uuid::parse_str(id) {
                            let known = self.ids().channel(ChannelId(channel)).await?;
                            names.channels.insert(id.to_owned(), known);
                        }
                    }
                }
            }
        }
        let people: Vec<String> = people.into_iter().collect();
        let found = self.store().user_ids_for_usernames(&people).await?;
        self.meet(found.iter().map(|id| id.0)).await?;
        for id in found {
            if let Some(person) = self.person(id).await? {
                names
                    .users
                    .insert(person.username.to_lowercase(), self.ids().user(id).await?);
            }
        }
        if roles {
            for role in self.roles().await?.iter().filter(|role| !role.is_everyone) {
                names
                    .roles
                    .insert(role.name.to_lowercase(), self.ids().role(role.id).await?);
            }
        }
        if emoji {
            for emoji in self.custom_emoji().await? {
                let known = NamedEmoji {
                    id: self.emoji_id(emoji).await?,
                    name: shown_name(emoji).to_owned(),
                    animated: emoji.animated,
                };
                names.emoji.insert(emoji.name.to_lowercase(), known);
            }
        }
        Ok(names)
    }

    pub(super) async fn one(&self, message: &Message, page: &Page) -> anyhow::Result<WireMessage> {
        let id = MessageId(message.id);
        let extras = page.extras.get(&id).cloned().unwrap_or_default();
        let wire_id = self.ids().message(id).await?;
        let channel_id = self.ids().channel(ChannelId(message.channel_id)).await?;
        let content = match extras.text_of(&message.content) {
            Some(sent) => sent.to_owned(),
            None => to_discord(&message.content, &page.names),
        };
        let through = extras.webhook.as_ref();
        let author = match through {
            Some(webhook) => {
                let mut user = self
                    .hook_user(webhook, message.webhook_username.as_deref())
                    .await?;
                // Only the webhook's own has an address below its number.
                if let Some((account, hash)) = page.hook_picture(id)
                    && self.store().account_of_webhook(webhook.id).await? == Some(account)
                {
                    user.avatar = Some(hash);
                }
                user
            }
            None => self.author(message).await?,
        };
        let files: Vec<Attachment> = message
            .attachments
            .iter()
            .map(|file| self.file(file, message.id, channel_id, (page, &extras)))
            .collect();
        let address = |name: &str| {
            let named = files.iter().find(|file| file.filename == name);
            named.map(|file| file.url.clone())
        };
        let components = super::components::components(message, &extras, &files);
        let stored = page.embeds.get(&id).cloned().unwrap_or_default();
        let mut wire = WireMessage {
            id: wire_id,
            channel_id,
            timestamp: iso(message.created_at),
            edited_timestamp: iso_opt(message.edited_at),
            mention_everyone: self.reached_everyone(message).await?,
            mentions: self.mentioned_people(message).await?,
            mention_roles: self.mentioned_roles(message).await?,
            embeds: super::embeds::embeds(stored, &extras, address),
            attachments: files,
            reactions: self.reactions(message).await?,
            pinned: page.pinned.contains(&id),
            components,
            flags: extras.flags,
            poll: message
                .poll
                .as_ref()
                .map(|poll| super::polls::poll(poll, &extras.poll)),
            nonce: extras.nonce.clone(),
            kind: TYPE_DEFAULT,
            content,
            author,
            ..WireMessage::default()
        };
        if wire.flags & FLAG_COMPONENTS_V2 != 0 {
            match extras.text_of(&message.content) {
                Some(_) => {
                    wire.embeds.clear();
                    wire.content.clear();
                    let placed = super::layout::placed(&extras.layout);
                    wire.attachments
                        .retain(|file| !placed.contains(&file.filename));
                }
                None => wire.flags &= !FLAG_COMPONENTS_V2,
            }
        }
        if through.is_some() || self.is_webhook(message).await? {
            wire.webhook_id = Some(wire.author.id);
        }
        if let (Some(_), Some(bot)) = (through, message.author_id) {
            wire.application_id = Some(self.ids().user(UserId(bot)).await?);
        }
        if message.link_previews_removed {
            wire.flags |= FLAG_SUPPRESS_EMBEDS;
        }
        if message.attachments.iter().any(|file| file.voice) {
            wire.flags |= FLAG_VOICE_MESSAGE;
        }
        self.add_links(message, page, &mut wire).await?;
        if let Some(cause) = &extras.interaction {
            self.add_cause(cause, &mut wire).await?;
        }
        Ok(wire)
    }

    async fn author(&self, message: &Message) -> anyhow::Result<User> {
        let person = match message.author_id {
            Some(id) => self.person(UserId(id)).await?,
            None => None,
        };
        let Some(person) = person else {
            return Ok(deleted_user(message.author_display_name.clone()));
        };
        let mut user = self.user_of(&person).await?;
        if let Some(name) = &message.webhook_username {
            user.username.clone_from(name);
        }
        Ok(user)
    }

    /// Who a message posted through a bot's webhook is by, as Discord shows it.
    /// `stored` is the name people see.
    async fn hook_user(
        &self,
        webhook: &WebhookExtra,
        stored: Option<&str>,
    ) -> anyhow::Result<User> {
        let id = self.ids().out(Kind::Webhook, webhook.id).await?;
        let mut user = User::new(id, webhook.name_for(stored).to_owned());
        user.bot = true;
        Ok(user)
    }

    async fn is_webhook(&self, message: &Message) -> anyhow::Result<bool> {
        let Some(author) = message.author_id else {
            return Ok(false);
        };
        Ok(self
            .person(UserId(author))
            .await?
            .is_some_and(|person| person.is_webhook))
    }

    /// The reply, the forward and the thread, which each point at another message or channel.
    async fn add_links(
        &self,
        message: &Message,
        page: &Page,
        wire: &mut WireMessage,
    ) -> anyhow::Result<()> {
        if let Some(parent) = message.reply_to_id {
            wire.kind = TYPE_REPLY;
            wire.message_reference = Some(Reference {
                kind: 0,
                channel_id: wire.channel_id,
                message_id: Some(self.ids().message(MessageId(parent)).await?),
                guild_id: self.guild_of(message.channel_id).await?,
            });
        }
        if let Some(from) = &message.forwarded {
            // A copied forward whose original is not here says only what it said.
            let original = match from.message_id.is_nil() {
                true => None,
                false => Some(self.ids().message(MessageId(from.message_id)).await?),
            };
            wire.message_reference = Some(Reference {
                kind: 1,
                channel_id: self.ids().channel(ChannelId(from.channel_id)).await?,
                message_id: original,
                guild_id: self.guild_of(from.channel_id).await?,
            });
            wire.message_snapshots = Some(vec![json!({"message": {
                "type": 0, "content": to_discord(&from.content, &page.names),
                "embeds": [], "attachments": [], "components": [], "flags": 0,
                "mentions": [], "mention_roles": [],
                "timestamp": iso(from.created_at), "edited_timestamp": null,
            }})]);
        }
        if let Some(thread) = message.thread_channel_id
            && let Some(thread) = self.store().channel(ChannelId(thread)).await?
        {
            wire.flags |= FLAG_HAS_THREAD;
            wire.thread = Some(self.channel(&thread).await?);
        }
        Ok(())
    }

    /// Which command or press the message answers, in both forms libraries read.
    async fn add_cause(
        &self,
        cause: &InteractionExtra,
        wire: &mut WireMessage,
    ) -> anyhow::Result<()> {
        wire.application_id.get_or_insert(wire.author.id);
        let mut metadata = self.cause(cause).await?;
        if let Some(origin) = &cause.origin {
            metadata["triggering_interaction_metadata"] = self.cause(origin).await?;
        }
        if cause.kind == interaction::COMMAND {
            wire.interaction = Some(json!({
                "id": metadata["id"], "type": cause.kind, "name": cause.name,
                "user": metadata["user"],
            }));
            wire.kind = match cause.message.is_some() {
                true => TYPE_CONTEXT_MENU_COMMAND,
                false => TYPE_CHAT_INPUT_COMMAND,
            };
        }
        wire.interaction_metadata = Some(metadata);
        Ok(())
    }

    async fn cause(&self, cause: &InteractionExtra) -> anyhow::Result<Value> {
        let id = crate::discord::interactions::number(cause.id);
        let user = self.user_or_gone(UserId(cause.user)).await?;
        let mut metadata = json!({
            "id": id, "type": cause.kind, "user": user,
            "authorizing_integration_owners": {"0": self.guild_id().await?},
        });
        if cause.kind == interaction::COMPONENT
            && let Some(pressed) = cause.message
        {
            let pressed = self.ids().message(MessageId(pressed)).await?;
            metadata["interacted_message_id"] = Value::from(pressed.to_string());
        }
        Ok(metadata)
    }

    pub(crate) async fn guild_of(&self, channel: Uuid) -> anyhow::Result<Option<Snowflake>> {
        let found = self
            .store()
            .channel_including_deleted(ChannelId(channel))
            .await?;
        match found.is_some_and(|channel| super::channels::is_private(&channel)) {
            true => Ok(None),
            false => Ok(Some(self.guild_id().await?)),
        }
    }

    pub(super) async fn reactions(&self, message: &Message) -> anyhow::Result<Vec<Reaction>> {
        let mut all = Vec::new();
        for one in &message.reactions {
            let emoji = self.reaction_emoji(&one.emoji).await?;
            all.push(Reaction::new(emoji, one.count, one.reacted));
        }
        Ok(all)
    }

    async fn reached_everyone(&self, message: &Message) -> anyhow::Result<bool> {
        let names =
            |token: NativeToken<'_>| matches!(token, NativeToken::User("everyone" | "here"));
        let written = scan_native(&message.content)
            .into_iter()
            .any(|(_, token)| names(token));
        let (true, Some(author)) = (written, message.author_id) else {
            return Ok(false);
        };
        let channel = ChannelId(message.channel_id);
        let needed = Permissions::MENTION_EVERYONE;
        self.store()
            .has_permission(UserId(author), channel, needed)
            .await
    }

    async fn mentioned_people(&self, message: &Message) -> anyhow::Result<Vec<User>> {
        let mut names = Vec::new();
        for (_, token) in scan_native(&message.content) {
            if let NativeToken::User(name) = token {
                names.push(name.to_lowercase());
            }
        }
        let mut ids = self.store().user_ids_for_usernames(&names).await?;
        if message.mentions_me && !ids.contains(&self.bot()) {
            ids.push(self.bot());
        }
        let mut people = Vec::new();
        for id in ids {
            people.extend(self.user(id).await?);
        }
        Ok(people)
    }

    async fn mentioned_roles(&self, message: &Message) -> anyhow::Result<Vec<Snowflake>> {
        let mut found: Vec<Snowflake> = Vec::new();
        for (_, token) in scan_native(&message.content) {
            let NativeToken::Role(name) = token else {
                continue;
            };
            let same = |role: &&crate::store::Role| role.name.to_lowercase() == name.to_lowercase();
            if let Some(role) = self.roles().await?.iter().find(same) {
                let id = self.ids().role(RoleId(role.id.0)).await?;
                if !found.contains(&id) {
                    found.push(id);
                }
            }
        }
        Ok(found)
    }

    fn file(
        &self,
        file: &NativeFile,
        message: Uuid,
        channel: Snowflake,
        (page, extras): (&Page, &Extras),
    ) -> Attachment {
        let id = cdn::file_id(message, &file.id);
        let shown = match super::layout::is_named_spoiler(file, extras) {
            true => format!("SPOILER_{}", file.filename),
            false => file.filename.clone(),
        };
        let place = cdn::FileLink {
            channel,
            id,
            name: &shown,
            signature: cdn::Signed {
                hash: &file.id,
                reader: self.bot().0,
                access: cdn::Access::on_message(file.private),
            },
        };
        let url = self.origin.http(&place.signed_path(&page.key));
        Attachment {
            id,
            size: file.size,
            proxy_url: url.clone(),
            url,
            content_type: Some(file.content_type.clone()),
            description: extras.descriptions.get(&file.id).cloned(),
            duration_secs: file.duration_ms.map(|ms| ms as f64 / 1000.0),
            waveform: file.waveform.as_ref().map(|wave| cdn::base64(wave)),
            filename: shown,
            ..Attachment::default()
        }
    }
}
