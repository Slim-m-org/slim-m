// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Threads: those that hang off a message, and the private ones.

use anyhow::Context;
use slimm_discord::channel::{
    Channel as WireChannel, PRIVATE_THREAD, PUBLIC_THREAD, ThreadMember, ThreadMetadata,
};
use slimm_discord::time::iso;

use super::View;
use crate::arrange::Arrange as _;
use crate::discord::channel_extras::{ChannelExtras, ThreadExtra};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{Channel, ThreadMember as Person};

/// As long as Discord lets one stay open without a word. Here none is put away by itself.
const REST_MINUTES: i64 = 10_080;
/// Discord counts no further.
const PEOPLE_SHOWN: usize = 50;
/// Native threads have none, and saying what the message says would show it to bots that may
/// not read messages.
const NAMELESS: &str = "Thread";

/// What is read of a thread, each kind in its own way.
#[derive(Default)]
struct Facts {
    kind: u8,
    parent: Option<ChannelId>,
    owner: Option<UserId>,
    people: usize,
    messages: i64,
    newest: Option<MessageId>,
    last_message_at: Option<i64>,
    locked: bool,
    invitable: Option<bool>,
}

impl View {
    /// What bots gave a channel or a thread.
    pub(crate) async fn channel_extras(&self, channel: &Channel) -> anyhow::Result<ChannelExtras> {
        let key = channel.parent_message_id.map(|message| message.0);
        let key = ChannelId(key.unwrap_or(channel.id.0));
        let kept = self.store().discord_channel_extras(key).await?;
        Ok(ChannelExtras::read(kept.as_deref()))
    }

    /// Whoever sees a thread sees the channel it belongs to, so that may be named.
    pub(super) async fn thread(&self, channel: &Channel) -> anyhow::Result<WireChannel> {
        if channel.private_under.is_some() {
            let shown = self.private_threads(&[channel]).await?.pop();
            let (_, shown) = shown.context("a private thread without its row")?;
            return Ok(shown);
        }
        let store = self.store();
        let extra = self.channel_extras(channel).await?.thread;
        let locked = store.thread_is_locked(channel.id).await?;
        let mut facts = Facts {
            kind: PUBLIC_THREAD,
            people: self.thread_people(channel).await?.len(),
            newest: store.newest_message_of(channel.id).await?,
            locked,
            ..Facts::default()
        };
        if let Some(parent) = store.thread_parent(channel.id).await? {
            let message = store.message(parent.parent_message_id).await?;
            let hanging = [parent.parent_message_id];
            let found = store.thread_summaries_for_messages(&hanging).await?;
            facts.parent = Some(parent.parent_channel_id);
            facts.owner = message.and_then(|message| message.author_id);
            if let Some((_, summary)) = found.into_iter().next() {
                facts.messages = summary.reply_count;
                facts.last_message_at = summary.last_reply_at;
            }
        }
        self.shown_thread(channel, extra.unwrap_or_default(), facts)
            .await
    }

    /// Private threads, in their order; anything else among `channels` is left out.
    pub(super) async fn private_threads(
        &self,
        channels: &[&Channel],
    ) -> anyhow::Result<Vec<(Channel, WireChannel)>> {
        let places = channels.iter();
        let places = places.filter_map(|one| Some((one.id, one.private_under?)));
        let mut known = self
            .store()
            .known_threads(&places.collect::<Vec<_>>())
            .await?;
        let mut all = Vec::with_capacity(channels.len());
        for channel in channels {
            let Some(one) = known.remove(&channel.id) else {
                continue;
            };
            let extra = ChannelExtras::read(one.extras.as_deref()).thread;
            let facts = Facts {
                kind: PRIVATE_THREAD,
                parent: channel.private_under,
                owner: one.made_by,
                people: one.members,
                messages: one.messages,
                newest: one.last_message,
                last_message_at: one.last_message_at,
                locked: one.locked,
                invitable: Some(one.invitable),
            };
            let shown = self.shown_thread(channel, extra.unwrap_or_default(), facts);
            all.push(((*channel).clone(), shown.await?));
        }
        Ok(all)
    }

    async fn shown_thread(
        &self,
        channel: &Channel,
        extra: ThreadExtra,
        facts: Facts,
    ) -> anyhow::Result<WireChannel> {
        let owner = extra.owner.map(UserId).or(facts.owner);
        let owner = self.ids().user(owner.unwrap_or(self.bot())).await?;
        let mut shown = metadata(channel, &extra, facts.last_message_at, facts.locked);
        shown.invitable = facts.invitable;
        let parent_id = match facts.parent {
            Some(parent) => Some(self.ids().channel(parent).await?),
            None => None,
        };
        let people = facts.people.min(PEOPLE_SHOWN);
        Ok(WireChannel {
            guild_id: Some(self.guild_id().await?),
            parent_id,
            owner_id: Some(owner),
            message_count: Some(facts.messages),
            total_message_sent: Some(facts.messages),
            member_count: Some(i64::try_from(people)?),
            thread_metadata: Some(shown),
            name: Some(name(channel, &extra)),
            ..self.with_newest(channel, facts.kind, facts.newest).await?
        })
    }

    pub(crate) async fn thread_people(&self, channel: &Channel) -> anyhow::Result<Vec<Person>> {
        match channel.parent_message_id {
            Some(message) => self.store().thread_members(channel.id, message).await,
            None => self.store().private_thread_members(channel.id).await,
        }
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
        let private = visible.iter().map(|(channel, _)| channel);
        let private: Vec<&Channel> = private.filter(|one| one.private_under.is_some()).collect();
        threads.extend(self.private_threads(&private).await?);
        threads.arrange_by_key(|(_, thread)| thread.id);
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
