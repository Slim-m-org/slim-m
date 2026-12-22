// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Threads: those that hang off a message, and the channels that stand in for private ones.

use slimm_discord::channel::{
    Channel as WireChannel, PRIVATE_THREAD, PUBLIC_THREAD, ThreadMember, ThreadMetadata,
};
use slimm_discord::time::iso;

use super::View;
use crate::discord::channel_extras::{ChannelExtras, ThreadExtra};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Channel, ThreadMember as Person};

/// As long as Discord lets one stay open without a word. Here none is put away by itself.
const REST_MINUTES: i64 = 10_080;
/// Discord counts no further.
const PEOPLE_SHOWN: usize = 50;
/// Native threads have none, and saying what the message says would show it to bots that may
/// not read messages.
const NAMELESS: &str = "Thread";

impl View {
    /// What bots gave a thread, or a channel that may stand in for one.
    pub(crate) async fn channel_extras(&self, channel: &Channel) -> anyhow::Result<ChannelExtras> {
        let key = channel.parent_message_id.map(|message| message.0);
        let key = ChannelId(key.unwrap_or(channel.id.0));
        let kept = self.store().discord_channel_extras(key).await?;
        Ok(ChannelExtras::read(kept.as_deref()))
    }

    pub(super) async fn thread(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        let extra = self.channel_extras(channel).await?.thread;
        let extra = extra.unwrap_or_default();
        let parent = self.store().thread_parent(channel.id).await?;
        let mut parent_id = None;
        let mut owner = extra.owner.map(UserId);
        let (mut messages, mut last) = (0, None);
        if let Some(parent) = parent {
            parent_id = Some(self.ids().channel(parent.parent_channel_id).await?);
            if owner.is_none() {
                let message = self.store().message(parent.parent_message_id).await?;
                owner = message.and_then(|message| message.author_id);
            }
            let hanging = [parent.parent_message_id];
            let found = self.store().thread_summaries_for_messages(&hanging).await?;
            if let Some((_, summary)) = found.into_iter().next() {
                (messages, last) = (summary.reply_count, summary.last_reply_at);
            }
        }
        let locked = self.store().thread_is_locked(channel.id).await?;
        let people = self.thread_people(channel).await?.len();
        let owner = self.ids().user(owner.unwrap_or(self.bot())).await?;
        Ok(WireChannel {
            guild_id: Some(self.guild_id().await?),
            parent_id,
            owner_id: Some(owner),
            message_count: Some(messages),
            total_message_sent: Some(messages),
            member_count: Some(i64::try_from(people.min(PEOPLE_SHOWN))?),
            thread_metadata: Some(metadata(channel, &extra, last, locked)),
            name: Some(name(channel, &extra)),
            ..self.bare(channel, PUBLIC_THREAD).await?
        })
    }

    /// The private thread `channel` stands in for, with the channel it belongs to. Whoever
    /// does not see that one must be shown the plain channel: the thread names its place.
    pub(super) async fn private_thread(
        &self,
        channel: &Channel,
    ) -> anyhow::Result<Option<(ChannelId, WireChannel)>> {
        let Some(extra) = self.channel_extras(channel).await?.thread else {
            return Ok(None);
        };
        let Some(under) = extra.under.map(ChannelId) else {
            return Ok(None);
        };
        if self.store().channel(under).await?.is_none() {
            return Ok(None);
        }
        let last = match self.store().newest_message_of(channel.id).await? {
            Some(id) => self.store().message(id).await?.map(|m| m.created_at),
            None => None,
        };
        let owner = extra.owner.map_or(self.bot(), UserId);
        let people = self.thread_people(channel).await?.len();
        let locked = self.shut_to_everyone(channel.id).await?;
        let mut shown = metadata(channel, &extra, last, locked);
        shown.invitable = Some(extra.invitable.unwrap_or(true));
        let thread = WireChannel {
            guild_id: Some(self.guild_id().await?),
            parent_id: Some(self.ids().channel(under).await?),
            owner_id: Some(self.ids().user(owner).await?),
            message_count: Some(0),
            total_message_sent: Some(0),
            member_count: Some(i64::try_from(people.min(PEOPLE_SHOWN))?),
            thread_metadata: Some(shown),
            name: Some(name(channel, &extra)),
            ..self.bare(channel, PRIVATE_THREAD).await?
        };
        Ok(Some((under, thread)))
    }

    /// Whether the bot is shown this channel as a thread.
    pub(crate) async fn is_thread(&self, channel: &Channel) -> anyhow::Result<bool> {
        if channel.parent_message_id.is_some() {
            return Ok(true);
        }
        match self.private_parent(channel).await? {
            Some(parent) => self.sees(parent).await,
            None => Ok(false),
        }
    }

    /// The channel a private thread belongs to, whether or not the bot sees it.
    pub(crate) async fn private_parent(
        &self,
        channel: &Channel,
    ) -> anyhow::Result<Option<ChannelId>> {
        let found = self.private_thread(channel).await?;
        Ok(found.map(|(parent, _)| parent))
    }

    async fn shut_to_everyone(&self, channel: ChannelId) -> anyhow::Result<bool> {
        let everyone = self.store().everyone_role_id().await?;
        let rows = self.store().channel_overwrites(channel).await?;
        Ok(rows.iter().any(|row| {
            Some(row.target_id) == everyone && row.deny.contains(Permissions::SEND_MESSAGES)
        }))
    }

    /// Who is in the thread: for a private one everybody who was let into its channel by name.
    pub(crate) async fn thread_people(&self, channel: &Channel) -> anyhow::Result<Vec<Person>> {
        if let Some(message) = channel.parent_message_id {
            return self.store().thread_members(channel.id, message).await;
        }
        let rows = self.store().channel_overwrites(channel.id).await?;
        let let_in = rows.into_iter().filter(|row| {
            row.target_type == "member" && row.allow.contains(Permissions::VIEW_CHANNEL)
        });
        let people = let_in.map(|row| Person {
            user_id: UserId(row.target_id),
            joined_at: channel.created_at,
        });
        Ok(people.collect())
    }

    pub(crate) async fn thread_member(
        &self,
        thread: &Channel,
        person: &Person,
    ) -> anyhow::Result<ThreadMember> {
        Ok(ThreadMember {
            id: self.ids().channel(thread.id).await?,
            user_id: self.ids().user(person.user_id).await?,
            join_timestamp: iso(person.joined_at),
            ..ThreadMember::default()
        })
    }

    /// The bot's own place in the thread, if it is in it.
    pub(crate) async fn own_place(&self, thread: &Channel) -> anyhow::Result<Option<ThreadMember>> {
        let people = self.thread_people(thread).await?;
        match people.iter().find(|one| one.user_id == self.bot()) {
            Some(own) => Ok(Some(self.thread_member(thread, own).await?)),
            None => Ok(None),
        }
    }

    /// Every thread this bot sees, put away or not, the oldest first.
    pub(crate) async fn threads(&self) -> anyhow::Result<Vec<(Channel, WireChannel)>> {
        let visible = self.visible().await?;
        let parents: Vec<ChannelId> = visible.iter().map(|(c, _)| c.id).collect();
        let mut threads = Vec::new();
        for id in self.store().live_threads_of(&parents).await?.into_keys() {
            if let Some(thread) = self.store().channel(id).await? {
                let shown = self.thread(&thread).await?;
                threads.push((thread, shown));
            }
        }
        for channel in self.server_channels().await? {
            if let Some((parent, thread)) = self.private_thread(channel).await?
                && parents.contains(&parent)
            {
                threads.push((channel.clone(), thread));
            }
        }
        threads.sort_by_key(|(_, thread)| thread.id);
        Ok(threads)
    }
}

/// Whether the thread is put away.
pub(crate) fn is_archived(thread: &WireChannel) -> bool {
    let metadata = thread.thread_metadata.as_ref();
    metadata.is_some_and(|metadata| metadata.archived)
}

fn name(channel: &Channel, extra: &ThreadExtra) -> String {
    let given = extra.name.as_ref();
    let given = given.and_then(|name| name.of(&channel.name));
    match given {
        Some(given) => given.to_owned(),
        None if channel.name.is_empty() => NAMELESS.to_owned(),
        None => channel.name.clone(),
    }
}

fn metadata(
    channel: &Channel,
    extra: &ThreadExtra,
    last_message: Option<i64>,
    locked: bool,
) -> ThreadMetadata {
    let put_away = extra.archived_at;
    let put_away = put_away.filter(|at| last_message.is_none_or(|last| last <= *at));
    ThreadMetadata {
        archived: put_away.is_some(),
        auto_archive_duration: extra.rest_minutes.unwrap_or(REST_MINUTES),
        archive_timestamp: Some(iso(put_away.unwrap_or(channel.created_at))),
        locked,
        create_timestamp: Some(iso(channel.created_at)),
        invitable: None,
    }
}
