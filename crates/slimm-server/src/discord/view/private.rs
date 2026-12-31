// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's private messages, which exist only in memory.

use slimm_discord::ids::Snowflake;
use slimm_discord::message::{FLAG_EPHEMERAL, Message as WireMessage};

use slimm_discord::text::NativeNames;

use super::View;
use crate::discord::compose::OwnFiles;
use crate::discord::extras::Extras;
use crate::discord::native::dto::{Attachment as NativeFile, Message};
use crate::ids::{ChannelId, MessageId};
use crate::private_messages::Held;

impl View {
    /// A private message this bot sent, while it can still be used.
    pub(crate) fn held(&self, id: MessageId) -> Option<Held> {
        let held = self.discord.app.hub.private_messages().get(id)?;
        (held.message.author_id == self.bot()).then_some(held)
    }

    /// The private message with this number. Its row is nowhere, so the number is compared.
    pub(crate) async fn held_at(&self, id: Snowflake) -> anyhow::Result<Option<MessageId>> {
        let all = self.discord.app.hub.private_messages().of(self.bot());
        for message in all {
            if self.ids().message(message).await? == id {
                return Ok(Some(message));
            }
        }
        Ok(None)
    }

    /// The files of a message this bot sent, for a new layout of it.
    pub(crate) async fn own_files(
        &self,
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<OwnFiles> {
        let files = match self.held(id) {
            Some(held) => native_files(&held),
            None => {
                let message = self.read_message(channel.0, id.0).await?;
                message.map(|sent| sent.attachments).unwrap_or_default()
            }
        };
        let extras = self.extras_of(id).await?;
        let files = files.iter().map(|file| {
            let is_spoiler = super::layout::is_named_spoiler(file, &extras);
            (file.id.as_str(), file.filename.as_str(), is_spoiler)
        });
        Ok(OwnFiles::of_sent(id.0, files))
    }

    /// Its embeds, in the form the native route takes them back in.
    pub(crate) fn native_embeds(&self, held: &Held) -> anyhow::Result<serde_json::Value> {
        let embeds = held
            .message
            .embeds
            .iter()
            .map(|one| super::wire_embed(one.embed.clone()));
        let (mut bodies, _) =
            crate::discord::compose::embed_bodies(embeds.collect(), &NativeNames::default());
        for (body, one) in bodies.iter_mut().zip(&held.message.embeds) {
            for (part, url) in [
                ("image", &one.embed.image_url),
                ("thumbnail", &one.embed.thumbnail_url),
            ] {
                if let Some(url) = url {
                    body[part] = serde_json::json!({"url": url});
                }
            }
        }
        Ok(serde_json::Value::from(bodies))
    }

    /// What is kept beside a message, wherever it lives.
    pub(crate) async fn extras_of(&self, id: MessageId) -> anyhow::Result<Extras> {
        let stored = match self.held(id) {
            Some(held) => held.extras,
            None => self.store().discord_extras_for(&[id]).await?.remove(&id),
        };
        Ok(stored.as_deref().map(Extras::read).unwrap_or_default())
    }

    /// The message with this id, a channel's or a private one.
    pub(crate) async fn any_message(
        &self,
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<Option<WireMessage>> {
        if let Some(held) = self.held(id) {
            return Ok(Some(self.private_message(&held).await?));
        }
        match self.read_message(channel.0, id.0).await? {
            Some(message) => Ok(Some(self.message(message).await?)),
            None => Ok(None),
        }
    }

    pub(crate) async fn private_message(&self, held: &Held) -> anyhow::Result<WireMessage> {
        let sent = &held.message;
        let message = Message {
            id: sent.id.0,
            channel_id: sent.channel_id.0,
            author_id: Some(sent.author_id.0),
            author_display_name: Some(sent.author_display_name.clone()),
            content: sent.content.clone(),
            created_at: sent.created_at,
            attachments: native_files(held),
            components: sent.components.clone(),
            ..Message::default()
        };
        let mut page = self.page(std::iter::once(&message)).await?;
        let extras = held.extras.as_deref().map(Extras::read).unwrap_or_default();
        page.extras.insert(sent.id, extras);
        let embeds = sent.embeds.iter().map(|one| one.embed.clone()).collect();
        page.embeds.insert(sent.id, embeds);
        let mut wire = self.one(&message, &page).await?;
        wire.flags |= FLAG_EPHEMERAL;
        Ok(wire)
    }
}

/// The files of a private message, as the native routes would tell of them.
fn native_files(held: &Held) -> Vec<NativeFile> {
    let files = held.message.attachments.iter();
    let native = files.map(|file| NativeFile {
        id: file.id.clone(),
        filename: file.filename.clone(),
        content_type: file.content_type.clone(),
        size: file.size,
        spoiler: file.spoiler,
        voice: false,
        duration_ms: None,
        waveform: None,
        width: file.video.map(|video| video.width.into()),
        height: file.video.map(|video| video.height.into()),
        private: held.own_files.contains(&file.id),
    });
    native.collect()
}
