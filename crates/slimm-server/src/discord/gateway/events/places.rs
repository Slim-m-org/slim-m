// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, categories, threads and roles.

use std::cmp::Reverse;
use std::collections::BTreeMap;
use std::sync::Arc;

use serde_json::json;
use slimm_discord::channel::{CATEGORY, Channel};
use slimm_discord::gateway::intent;
use slimm_discord::ids::Snowflake;

use super::super::session::Session;
use super::Told;
use crate::arrange::Arrange as _;
use crate::discord::view::{View, is_archived};
use crate::ids::{ChannelId, RoleId, UserId};

/// A new message is told by its own event, not by a change of its channel.
fn same(one: &Arc<Channel>, other: &Arc<Channel>) -> bool {
    let still = |channel: &Channel| Channel {
        last_message_id: None,
        message_count: None,
        total_message_sent: None,
        member_count: None,
        ..channel.clone()
    };
    Arc::ptr_eq(one, other) || one == other || still(one) == still(other)
}

/// Where a channel is told of: threads have events of their own.
fn name(channel: &Channel, [plain, thread]: [&'static str; 2]) -> &'static str {
    if channel.is_thread() { thread } else { plain }
}

/// A category comes before what is in it, and a channel before its threads.
fn rank(channel: &Channel) -> u8 {
    match channel.kind {
        CATEGORY => 0,
        _ if channel.is_thread() => 2,
        _ => 1,
    }
}

fn deleted(gone: &Channel) -> anyhow::Result<Told> {
    if !gone.is_thread() {
        return Ok(Told::new("CHANNEL_DELETE", serde_json::to_value(gone)?));
    }
    let data = json!({"id": gone.id, "guild_id": gone.guild_id, "parent_id": gone.parent_id,
        "type": gone.kind});
    Ok(Told::new("THREAD_DELETE", data))
}

impl Session {
    /// The channels, categories and threads the bot sees.
    pub(in crate::discord::gateway) async fn places(
        &self,
        view: &View,
        is_start: bool,
    ) -> anyhow::Result<(Vec<Arc<Channel>>, Vec<Arc<Channel>>)> {
        let all = self.discord.sessions.shared.places(view, is_start).await?;
        match all.get() {
            Some(all) => view.seen_of(all).await,
            None => anyhow::bail!("the list of channels was read and is not there"),
        }
    }

    /// Compares what the bot sees now with what it was told, so a channel that comes into
    /// sight appears and one that goes out of sight is gone, whatever the reason.
    pub(super) async fn channel_changes(&mut self, view: &View) -> anyhow::Result<Vec<Told>> {
        let (channels, threads) = self.places(view, false).await?;
        let before = std::mem::take(&mut self.translator.channels);
        self.translator.remember(&channels, &threads);
        let now = &self.translator.channels;
        let mut told = Vec::new();
        // The other way round than they come: what is in a category goes before it.
        let mut left: Vec<_> = before.iter().collect();
        left.arrange_by_key(|(_, channel)| Reverse(rank(channel)));
        for (id, gone) in left {
            // One can also turn from a thread into a channel, when the one it belongs to goes.
            let still = now.get(id);
            if still.is_some_and(|still| still.is_thread() == gone.is_thread()) {
                continue;
            }
            // A channel takes its threads along without a word about them, as there.
            let went_along = |parent: Snowflake| {
                before.contains_key(&parent) && !now.contains_key(&parent) && still.is_none()
            };
            if gone.is_thread() && gone.parent_id.is_some_and(went_along) {
                continue;
            }
            told.push(deleted(gone)?);
        }
        let is_new = |id: &Snowflake, channel: &Channel| {
            let old = before.get(id);
            old.is_none_or(|old| old.is_thread() != channel.is_thread())
        };
        let mut all: Vec<_> = now.iter().collect();
        all.arrange_by_key(|(_, channel)| rank(channel));
        let mut came_along: BTreeMap<Snowflake, Vec<&Channel>> = BTreeMap::new();
        for (id, channel) in all {
            let event = match before.get(id) {
                _ if is_new(id, channel) => {
                    let parent = channel.parent_id.filter(|_| channel.is_thread());
                    let parent = parent.and_then(|id| Some((id, now.get(&id)?)));
                    if let Some((parent, shown)) = parent
                        && is_new(&parent, shown)
                    {
                        if !is_archived(channel) {
                            came_along.entry(parent).or_default().push(channel);
                        }
                        continue;
                    }
                    name(channel, ["CHANNEL_CREATE", "THREAD_CREATE"])
                }
                Some(old) if !same(old, channel) => {
                    name(channel, ["CHANNEL_UPDATE", "THREAD_UPDATE"])
                }
                _ => continue,
            };
            told.push(Told::new(event, serde_json::to_value(&**channel)?));
        }
        for (parent, threads) in came_along {
            let guild = view.guild_id().await?;
            let data = json!({"guild_id": guild, "channel_ids": [parent],
                "threads": threads, "members": []});
            told.push(Told::new("THREAD_LIST_SYNC", data));
        }
        Ok(told)
    }

    /// A message takes a thread out again that was put away, which only its own row says.
    pub(super) async fn taken_out(
        &mut self,
        view: &View,
        thread: ChannelId,
    ) -> anyhow::Result<Option<Told>> {
        let id = view.ids().channel(thread).await?;
        let known = self.translator.channels.get(&id);
        if !known.is_some_and(|known| is_archived(known)) {
            return Ok(None);
        }
        let Some(channel) = view.store().channel(thread).await? else {
            return Ok(None);
        };
        let shown = view.channel(&channel).await?;
        let told = Told::new("THREAD_UPDATE", serde_json::to_value(&shown)?);
        self.translator.channels.insert(id, Arc::new(shown));
        Ok(Some(told))
    }

    /// A thread is told of once, when it is made.
    pub(super) async fn thread(
        &mut self,
        view: &View,
        thread: ChannelId,
    ) -> anyhow::Result<Vec<Told>> {
        let Some(channel) = view.store().channel(thread).await? else {
            return Ok(Vec::new());
        };
        let channel = view.channel(&channel).await?;
        if self.translator.channels.contains_key(&channel.id) {
            return Ok(Vec::new());
        }
        let mut data = serde_json::to_value(&channel)?;
        data["newly_created"] = json!(true);
        self.translator
            .channels
            .insert(channel.id, Arc::new(channel));
        Ok(vec![Told::new("THREAD_CREATE", data)])
    }
}

/// Who came into a thread and who left it. A bot that did not ask for members hears only of
/// itself, as there.
pub(super) async fn thread_people(
    session: &Session,
    view: &View,
    thread: ChannelId,
    (added, removed): (&[UserId], &[UserId]),
) -> anyhow::Result<Vec<Told>> {
    let asked = session.terms.intents & intent::GUILD_MEMBERS != 0;
    let is_told = |user: &&UserId| asked || session.is_own(**user);
    let Some(channel) = view.store().channel(thread).await? else {
        return Ok(Vec::new());
    };
    let people = view.thread_people(&channel).await?;
    let (mut came, mut left) = (Vec::new(), Vec::new());
    for user in added.iter().filter(is_told) {
        let Some(person) = people.iter().find(|one| one.user_id == *user) else {
            continue;
        };
        let mut data = serde_json::to_value(view.thread_member(&channel, person).await?)?;
        data["member"] = serde_json::to_value(view.member(*user).await?)?;
        data["presence"] = json!(null);
        came.push(data);
    }
    for user in removed.iter().filter(is_told) {
        left.push(view.ids().user(*user).await?);
    }
    if came.is_empty() && left.is_empty() {
        return Ok(Vec::new());
    }
    let data = json!({
        "id": view.ids().channel(thread).await?,
        "guild_id": view.guild_id().await?,
        "member_count": people.len().min(50),
        "added_members": came,
        "removed_member_ids": left,
    });
    Ok(vec![Told::new("THREAD_MEMBERS_UPDATE", data)])
}

pub(super) async fn role(view: &View, role: RoleId, is_new: bool) -> anyhow::Result<Vec<Told>> {
    let guild = view.guild_id().await?;
    let Some(found) = view.roles().await?.iter().find(|known| known.id == role) else {
        let data = json!({"guild_id": guild, "role_id": view.ids().role(role).await?});
        return Ok(vec![Told::new("GUILD_ROLE_DELETE", data)]);
    };
    let data = json!({"guild_id": guild, "role": view.role(found).await?});
    let name = if is_new {
        "GUILD_ROLE_CREATE"
    } else {
        "GUILD_ROLE_UPDATE"
    };
    Ok(vec![Told::new(name, data)])
}
