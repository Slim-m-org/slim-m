// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, categories, threads and private conversations.

use std::collections::HashSet;

use serde_json::Value;
use slimm_discord::channel::{
    CATEGORY, Channel as WireChannel, DM, FORUM, GROUP_DM, OVERWRITE_MEMBER, OVERWRITE_ROLE,
    Overwrite, TEXT, VOICE,
};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::permissions;
use uuid::Uuid;

use super::View;
use crate::discord::channel_extras::ChannelExtras;
use crate::ids::{ChannelCategoryId, MessageId, RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::{
    Channel, ChannelCategory, ChannelOverwrite, DM_CHANNEL_KIND, VOICE_CHANNEL_KIND,
};

const VOICE_BITRATE: i64 = 64_000;

pub(crate) fn is_private(channel: &Channel) -> bool {
    channel.kind == DM_CHANNEL_KIND
}

impl View {
    /// One channel this bot may see; the caller has checked that it may.
    pub(crate) async fn channel(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        if is_private(channel) {
            return self.private_channel(channel).await;
        }
        if channel.is_thread() {
            return self.thread(channel).await;
        }
        let voice = channel.kind == VOICE_CHANNEL_KIND;
        let parent = match channel.category_id {
            Some(category) => Some(self.ids().out(Kind::Channel, category.0).await?),
            None => None,
        };
        let extras = self.store().discord_channel_extras(channel.id).await?;
        let extras = ChannelExtras::read(extras.as_deref());
        let kind = match (voice, extras.forum) {
            (true, _) => VOICE,
            (false, true) => FORUM,
            (false, false) => TEXT,
        };
        let overwrites = self.store().channel_overwrites(channel.id).await?;
        let topic = extras.topic_of(channel.topic.as_deref());
        Ok(WireChannel {
            guild_id: Some(self.guild_id().await?),
            name: Some(channel.name.clone()),
            topic: (!voice || topic.is_some()).then_some(topic),
            nsfw: Some(extras.nsfw),
            position: Some(channel.position),
            permission_overwrites: Some(self.overwrites(overwrites).await?),
            parent_id: parent,
            bitrate: voice.then_some(VOICE_BITRATE),
            user_limit: voice.then_some(channel.room.user_limit),
            rtc_region: voice.then_some(None),
            ..self.bare(channel, kind).await?
        })
    }

    /// What every kind of channel has.
    pub(super) async fn bare(&self, channel: &Channel, kind: u8) -> anyhow::Result<WireChannel> {
        let newest = self.store().newest_message_of(channel.id).await?;
        self.with_newest(channel, kind, newest).await
    }

    /// [`Self::bare`] for a caller that knows the newest message.
    pub(super) async fn with_newest(
        &self,
        channel: &Channel,
        kind: u8,
        newest: Option<MessageId>,
    ) -> anyhow::Result<WireChannel> {
        let last_message_id = match newest {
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
    async fn overwrites(&self, rows: Vec<ChannelOverwrite>) -> anyhow::Result<Vec<Overwrite>> {
        let waiting = self.waiting_among(&rows).await?;
        let mut all = Vec::with_capacity(rows.len());
        for one in rows {
            if waiting.contains(&UserId(one.target_id)) {
                continue;
            }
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
                allow: permissions::overwrite(one.allow.bits()).to_string(),
                deny: permissions::overwrite(one.deny.bits()).to_string(),
            });
        }
        Ok(all)
    }

    /// Whose rows are kept from every bot, because they wait to be let in.
    async fn waiting_among(&self, rows: &[ChannelOverwrite]) -> anyhow::Result<HashSet<UserId>> {
        let people = rows.iter().filter(|row| row.target_type != "role");
        let people: Vec<UserId> = people.map(|row| UserId(row.target_id)).collect();
        self.store().held_among(&people).await
    }

    pub(crate) async fn category(&self, category: &ChannelCategory) -> anyhow::Result<WireChannel> {
        let overwrites = self.store().category_overwrites(category.id).await?;
        Ok(WireChannel {
            id: self.ids().out(Kind::Channel, category.id.0).await?,
            kind: CATEGORY,
            guild_id: Some(self.guild_id().await?),
            name: Some(category.name.clone()),
            position: Some(category.position),
            permission_overwrites: Some(self.overwrites(overwrites).await?),
            ..WireChannel::default()
        })
    }

    /// The categories this bot is shown: each that holds a channel it sees, and, while it may
    /// manage channels, each whose own rows let it look in, as natively.
    pub(crate) async fn categories(&self) -> anyhow::Result<Vec<ChannelCategory>> {
        let held = self.server_channels().await?;
        let held = held.filter_map(|channel| channel.category_id).collect();
        let shown = self.with_managed(held).await?;
        let all = self.store().list_categories().await?;
        Ok(all.into_iter().filter(|c| shown.contains(&c.id)).collect())
    }

    /// `held` and the categories this bot sees without seeing anything in them.
    pub(super) async fn with_managed(
        &self,
        mut held: HashSet<ChannelCategoryId>,
    ) -> anyhow::Result<HashSet<ChannelCategoryId>> {
        let rights = self.store().base_permissions(self.bot()).await?;
        if rights.contains(Permissions::ADMINISTRATOR) {
            let all = self.store().list_categories().await?;
            held.extend(all.iter().map(|category| category.id));
        } else if rights.contains(Permissions::MANAGE_CHANNELS) {
            held.extend(self.store().categories_viewable_by(self.bot()).await?);
        }
        Ok(held)
    }

    /// The category with this number, if the bot is shown it.
    pub(crate) async fn category_at(
        &self,
        id: Snowflake,
    ) -> anyhow::Result<Option<ChannelCategory>> {
        let Some(found) = self.ids().find(Kind::Channel, id).await? else {
            return Ok(None);
        };
        let shown = self.categories().await?;
        Ok(shown.into_iter().find(|category| category.id.0 == found))
    }

    /// The server's channels and the categories this bot is shown, without threads and
    /// private conversations.
    pub(crate) async fn guild_channels(&self) -> anyhow::Result<Vec<WireChannel>> {
        let mut all = Vec::new();
        for category in self.categories().await? {
            all.push(self.category(&category).await?);
        }
        for channel in self.server_channels().await? {
            all.push(self.channel(channel).await?);
        }
        Ok(all)
    }

    /// The channels this bot sees, without categories, threads and private conversations.
    pub(crate) async fn server_channels(&self) -> anyhow::Result<impl Iterator<Item = &Channel>> {
        let all = self.visible().await?.iter().map(|(channel, _)| channel);
        Ok(all.filter(|one| !is_private(one) && !one.is_thread()))
    }
}
