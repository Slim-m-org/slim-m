// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, categories, threads and private conversations.

use serde_json::Value;
use slimm_discord::channel::{
    CATEGORY, Channel as WireChannel, DM, GROUP_DM, OVERWRITE_MEMBER, OVERWRITE_ROLE, Overwrite,
    PUBLIC_THREAD, TEXT, ThreadMetadata, VOICE,
};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::permissions;
use slimm_discord::time::iso;
use uuid::Uuid;

use super::View;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::store::{Channel, ChannelCategory, DM_CHANNEL_KIND, VOICE_CHANNEL_KIND};

const VOICE_BITRATE: i64 = 64_000;
/// A thread's last week without a word, which is as long as Discord lets one stay open.
const ARCHIVE_MINUTES: i64 = 10_080;

pub(crate) fn is_private(channel: &Channel) -> bool {
    channel.kind == DM_CHANNEL_KIND
}

impl View {
    /// One channel this bot may see; the caller has checked that it may.
    pub(crate) async fn channel(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        if is_private(channel) {
            return self.private_channel(channel).await;
        }
        if channel.parent_message_id.is_some() {
            return self.thread(channel).await;
        }
        let voice = channel.kind == VOICE_CHANNEL_KIND;
        let parent = match channel.category_id {
            Some(category) => Some(self.ids().out(Kind::Channel, category.0).await?),
            None => None,
        };
        Ok(WireChannel {
            guild_id: Some(self.guild_id().await?),
            name: Some(channel.name.clone()),
            topic: channel.topic.clone(),
            position: Some(channel.position),
            permission_overwrites: Some(self.overwrites(channel.id).await?),
            parent_id: parent,
            bitrate: voice.then_some(VOICE_BITRATE),
            user_limit: voice.then_some(channel.room.user_limit),
            ..self.bare(channel, if voice { VOICE } else { TEXT }).await?
        })
    }

    /// What every kind of channel has.
    async fn bare(&self, channel: &Channel, kind: u8) -> anyhow::Result<WireChannel> {
        let last_message_id = match self.store().newest_message_of(channel.id).await? {
            Some(id) => Some(self.ids().message(id).await?),
            None => None,
        };
        Ok(WireChannel {
            id: self.ids().channel(channel.id).await?,
            kind,
            last_message_id,
            rate_limit_per_user: Some(channel.slow_mode_seconds),
            ..WireChannel::default()
        })
    }

    async fn thread(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        let parent = self.store().thread_parent(channel.id).await?;
        let (mut parent_id, mut owner_id) = (None, self.ids().user(self.bot()).await?);
        let mut people = 1;
        if let Some(parent) = parent {
            parent_id = Some(self.ids().channel(parent.parent_channel_id).await?);
            let message = self.store().message(parent.parent_message_id).await?;
            if let Some(author) = message.and_then(|m| m.author_id) {
                owner_id = self.ids().user(author).await?;
            }
            let talking = self
                .store()
                .thread_participants(channel.id, parent.parent_message_id);
            people = i64::try_from(talking.await?.len()).unwrap_or(i64::MAX);
        }
        let messages = match channel.parent_message_id {
            Some(message) => {
                let found = self
                    .store()
                    .thread_summaries_for_messages(&[message])
                    .await?;
                found
                    .into_iter()
                    .next()
                    .map_or(0, |(_, summary)| summary.reply_count)
            }
            None => 0,
        };
        Ok(WireChannel {
            guild_id: Some(self.guild_id().await?),
            name: Some(channel.name.clone()),
            parent_id,
            owner_id: Some(owner_id),
            message_count: Some(messages),
            total_message_sent: Some(messages),
            member_count: Some(people.min(50)),
            thread_metadata: Some(ThreadMetadata {
                auto_archive_duration: ARCHIVE_MINUTES,
                archive_timestamp: Some(iso(channel.created_at)),
                create_timestamp: Some(iso(channel.created_at)),
                ..ThreadMetadata::default()
            }),
            ..self.bare(channel, PUBLIC_THREAD).await?
        })
    }

    async fn private_channel(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        let all: Vec<Value> = self.native.get("/dms").await?;
        let own = channel.id.to_string();
        let dm = all
            .into_iter()
            .find(|dm| dm["channel_id"] == *own)
            .unwrap_or_default();
        let id_of = |person: &Value| Uuid::parse_str(person["id"].as_str()?).ok();
        let group = dm["group"].is_object();
        let others: Vec<Uuid> = match dm["group"]["members"].as_array() {
            Some(members) => members.iter().filter_map(id_of).collect(),
            None => id_of(&dm["user"]).into_iter().collect(),
        };
        let mut recipients = Vec::new();
        for id in others.into_iter().filter(|id| *id != self.bot().0) {
            recipients.push(self.user_or_gone(UserId(id)).await?);
        }
        Ok(WireChannel {
            name: dm["group"]["name"].as_str().map(str::to_owned),
            recipients: Some(recipients),
            rate_limit_per_user: None,
            ..self
                .bare(channel, if group { GROUP_DM } else { DM })
                .await?
        })
    }

    /// Who is let in or kept out, which libraries need to work out anyone's rights in a channel.
    async fn overwrites(&self, channel: ChannelId) -> anyhow::Result<Vec<Overwrite>> {
        let mut all = Vec::new();
        for one in self.store().channel_overwrites(channel).await? {
            let (id, kind) = match one.target_type.as_str() {
                "role" => (
                    self.ids().role(RoleId(one.target_id)).await?,
                    OVERWRITE_ROLE,
                ),
                _ => (
                    self.ids().user(UserId(one.target_id)).await?,
                    OVERWRITE_MEMBER,
                ),
            };
            all.push(Overwrite {
                id,
                kind,
                allow: permissions::to_discord(one.allow.bits()).to_string(),
                deny: permissions::to_discord(one.deny.bits()).to_string(),
            });
        }
        Ok(all)
    }

    pub(crate) async fn category(&self, category: &ChannelCategory) -> anyhow::Result<WireChannel> {
        Ok(WireChannel {
            id: self.ids().out(Kind::Channel, category.id.0).await?,
            kind: CATEGORY,
            guild_id: Some(self.guild_id().await?),
            name: Some(category.name.clone()),
            position: Some(category.position),
            permission_overwrites: Some(Vec::new()),
            ..WireChannel::default()
        })
    }

    /// The category with this number, if the bot sees a channel in it.
    pub(crate) async fn category_at(&self, id: Snowflake) -> anyhow::Result<Option<WireChannel>> {
        let Some(found) = self.ids().find(Kind::Channel, id).await? else {
            return Ok(None);
        };
        let shown = self.guild_channels().await?;
        let known = self.store().list_categories().await?;
        let is_category = known.iter().any(|category| category.id.0 == found);
        Ok(shown.into_iter().find(|one| is_category && one.id == id))
    }

    /// The server's channels and the categories that hold any of them, without threads and
    /// private conversations. A category with nothing visible in it is as hidden as its channels.
    pub(crate) async fn guild_channels(&self) -> anyhow::Result<Vec<WireChannel>> {
        let mut all = Vec::new();
        let visible = self.visible().await?;
        for category in self.store().list_categories().await? {
            if visible
                .iter()
                .any(|(c, _)| c.category_id == Some(category.id))
            {
                all.push(self.category(&category).await?);
            }
        }
        for (channel, _) in visible {
            if !is_private(channel) && channel.parent_message_id.is_none() {
                all.push(self.channel(channel).await?);
            }
        }
        Ok(all)
    }

    /// The live threads in the channels this bot sees.
    pub(crate) async fn guild_threads(&self) -> anyhow::Result<Vec<WireChannel>> {
        let parents: Vec<ChannelId> = self.visible().await?.iter().map(|(c, _)| c.id).collect();
        let mut threads = Vec::new();
        for id in self.store().live_threads_of(&parents).await?.into_keys() {
            if let Some(thread) = self.store().channel(id).await? {
                threads.push(self.channel(&thread).await?);
            }
        }
        threads.sort_by_key(|thread| thread.id);
        Ok(threads)
    }
}
