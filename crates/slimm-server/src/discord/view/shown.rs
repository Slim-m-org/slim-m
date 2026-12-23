// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One message for many bots: translated once, then made each bot's own.

use slimm_discord::component::readdress;
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;
use slimm_discord::message::Message as WireMessage;
use uuid::Uuid;

use super::View;
use crate::discord::cdn;
use crate::discord::native::dto::{Attachment as NativeFile, Message};
use crate::discord::origin::Origin;
use crate::ids::{MessageId, UserId};

/// A message as it is before it is any bot's own.
pub(crate) struct Shown {
    /// What was translated, so a bot that is shown something else is noticed.
    from: Message,
    /// Where the addresses in it lead, which can differ from bot to bot.
    origin: Origin,
    wire: WireMessage,
    guild: Option<Snowflake>,
    member: Option<Member>,
    /// The message it replies to, and that one's files.
    parent: Option<(Uuid, Vec<NativeFile>)>,
    /// False when the message it replies to looks different to each bot.
    for_everybody: bool,
}

/// A message as one bot is told of it.
pub(crate) struct ToldMessage {
    pub(crate) wire: WireMessage,
    /// `None` in a private conversation.
    pub(crate) guild: Option<Snowflake>,
    /// Its author as a member of the server.
    pub(crate) member: Option<Member>,
}

/// Whether every reader is shown the same, but for whether it mentions them.
fn is_plain(message: &Message) -> bool {
    message.reactions.is_empty() && message.poll.is_none() && message.forwarded.is_none()
}

/// The message without what depends on who reads it.
fn neutral(message: &Message) -> Message {
    Message {
        mentions_me: false,
        reactions: Vec::new(),
        poll: None,
        ..message.clone()
    }
}

impl View {
    /// This message for this bot, from what the event's other bots already read.
    pub(crate) async fn told(&self, message: &Message) -> anyhow::Result<ToldMessage> {
        let from = neutral(message);
        let first = || self.show(from.clone());
        let shared = self.common.shown.get_or_try_init(first).await?;
        let is_alone = from.reply_to_id.is_none();
        if shared.for_everybody && shared.from == from && (is_alone || self.blocks_nobody().await?)
        {
            return self.own(shared, message).await;
        }
        self.own(&self.show(from).await?, message).await
    }

    /// Who blocks somebody is shown their words and reactions differently, so reads for itself.
    async fn blocks_nobody(&self) -> anyhow::Result<bool> {
        Ok(!self.store().blocks_anybody(self.bot()).await?)
    }

    async fn show(&self, from: Message) -> anyhow::Result<Shown> {
        let parent = match from.reply_to_id {
            Some(id) => self.read_message(from.channel_id, id).await?,
            None => None,
        };
        // Whether it mentions the one bot that read it is nothing to tell the others.
        let parent = parent.map(|parent| Message {
            mentions_me: false,
            ..parent
        });
        let guild = self.guild_of(from.channel_id).await?;
        let member = match (guild, from.author_id) {
            (Some(_), Some(author)) => self.member(UserId(author)).await?,
            _ => None,
        };
        let for_everybody = match &parent {
            Some(parent) => is_plain(parent) && self.blocks_nobody().await?,
            None => true,
        };
        let wire = self.with_parent(&from, parent.as_ref()).await?;
        Ok(Shown {
            // What came through a webhook is by no member, though a bot sent it.
            member: member.filter(|_| wire.webhook_id.is_none()),
            wire,
            origin: self.origin.clone(),
            guild,
            for_everybody,
            parent: parent.map(|parent| (parent.id, parent.attachments)),
            from,
        })
    }

    async fn own(&self, shown: &Shown, message: &Message) -> anyhow::Result<ToldMessage> {
        let mut wire = shown.wire.clone();
        wire.reactions = self.reactions(message).await?;
        if let Some(poll) = &message.poll {
            let extras = self.extras_of(MessageId(message.id)).await?;
            wire.poll = Some(super::polls::poll(poll, &extras.poll));
        }
        if message.mentions_me {
            self.mention_bot(&mut wire).await?;
        }
        let files = (message.id, message.attachments.as_slice());
        self.own_links(&mut wire, files, &shown.origin).await?;
        if let Some(Some(parent)) = &mut wire.referenced_message
            && let Some((id, files)) = &shown.parent
        {
            self.own_links(parent, (*id, files), &shown.origin).await?;
        }
        Ok(ToldMessage {
            wire,
            guild: shown.guild,
            member: shown.member.clone(),
        })
    }

    async fn mention_bot(&self, wire: &mut WireMessage) -> anyhow::Result<()> {
        let bot = self.ids().user(self.bot()).await?;
        if !wire.mentions.iter().any(|user| user.id == bot) {
            wire.mentions.extend(self.user(self.bot()).await?);
        }
        Ok(())
    }

    /// A file's address is good for the bot it was made for alone. Each is found by the file's
    /// number, since a file that the layout shows is not among the attachments.
    async fn own_links(
        &self,
        wire: &mut WireMessage,
        (message, files): (Uuid, &[NativeFile]),
        before: &Origin,
    ) -> anyhow::Result<()> {
        let key = self.store().discord_key().await?;
        for native in files {
            let id = cdn::file_id(message, &native.id);
            let place = cdn::place(wire.channel_id, id);
            let (old, new) = (before.http(&place), self.origin.http(&place));
            let own = cdn::Signed {
                hash: &native.id,
                reader: self.bot().0,
                access: cdn::Access::on_message(native.private),
            };
            let own = own.query(&key);
            let change = |address: &str| {
                let (name, _) = address.strip_prefix(&old)?.split_once('?')?;
                Some(format!("{new}{name}?{own}"))
            };
            let files = wire.attachments.iter_mut();
            let files = files.flat_map(|file| [&mut file.url, &mut file.proxy_url]);
            let embeds = wire.embeds.iter_mut().flat_map(super::embeds::addresses);
            for address in files.chain(embeds) {
                if let Some(own) = change(address) {
                    *address = own;
                }
            }
            readdress(&mut wire.components, &change);
        }
        Ok(())
    }

    /// The message an event is about, as this bot may read it now. One that every reader is
    /// shown alike is read once for all of them.
    pub(crate) async fn read_changed(
        &self,
        channel: Uuid,
        id: Uuid,
    ) -> anyhow::Result<Option<Message>> {
        if !self.blocks_nobody().await? {
            return self.read_message(channel, id).await;
        }
        let first = || self.read_message(channel, id);
        let shared = self.common.read.get_or_try_init(first).await?;
        let Some(shared) = shared.as_ref().filter(|message| is_plain(message)) else {
            return self.read_message(channel, id).await;
        };
        let mentions_me = self.store().is_mentioned(MessageId(id), self.bot()).await?;
        Ok(Some(Message {
            mentions_me,
            ..shared.clone()
        }))
    }
}
