// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, categories, threads and roles.

use std::sync::Arc;

use serde_json::json;
use slimm_discord::channel::{CATEGORY, Channel};

use super::super::session::Session;
use super::Told;
use crate::discord::view::View;
use crate::ids::{ChannelId, RoleId};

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
        let mut told = Vec::new();
        for (id, gone) in &before {
            if !self.translator.channels.contains_key(id) {
                let event = name(gone, ["CHANNEL_DELETE", "THREAD_DELETE"]);
                told.push(Told::new(event, serde_json::to_value(&**gone)?));
            }
        }
        // A category before what is in it, and a channel before its threads.
        let rank = |channel: &Channel| match channel.kind {
            CATEGORY => 0,
            _ if channel.is_thread() => 2,
            _ => 1,
        };
        let mut now: Vec<_> = self.translator.channels.iter().collect();
        now.sort_by_key(|(_, channel)| rank(channel));
        for (id, channel) in now {
            let event = match before.get(id) {
                None => name(channel, ["CHANNEL_CREATE", "THREAD_CREATE"]),
                Some(old) if !same(old, channel) => {
                    name(channel, ["CHANNEL_UPDATE", "THREAD_UPDATE"])
                }
                Some(_) => continue,
            };
            told.push(Told::new(event, serde_json::to_value(&**channel)?));
        }
        Ok(told)
    }

    /// A thread is told of once, when its first message makes it.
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
