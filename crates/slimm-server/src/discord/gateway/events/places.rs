// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels, categories, threads and roles.

use std::collections::BTreeMap;

use serde_json::json;
use slimm_discord::channel::Channel;
use slimm_discord::ids::Snowflake;

use super::super::session::Session;
use super::Told;
use crate::discord::view::View;
use crate::ids::{ChannelId, RoleId};

/// A new message is told by its own event, not by a change of its channel.
fn same(one: &Channel, other: &Channel) -> bool {
    let still = |channel: &Channel| Channel {
        last_message_id: None,
        message_count: None,
        total_message_sent: None,
        member_count: None,
        ..channel.clone()
    };
    still(one) == still(other)
}

/// Where a channel is told of: threads have events of their own.
fn name(channel: &Channel, [plain, thread]: [&'static str; 2]) -> &'static str {
    if channel.is_thread() { thread } else { plain }
}

impl Session {
    /// Compares what the bot sees now with what it was told, so a channel that comes into
    /// sight appears and one that goes out of sight is gone, whatever the reason.
    pub(super) async fn channel_changes(&mut self, view: &View) -> anyhow::Result<Vec<Told>> {
        let mut now: BTreeMap<Snowflake, Channel> = BTreeMap::new();
        for channel in view
            .guild_channels()
            .await?
            .into_iter()
            .chain(view.guild_threads().await?)
        {
            now.insert(channel.id, channel);
        }
        let before = std::mem::replace(&mut self.translator.channels, now);
        let mut told = Vec::new();
        for (id, gone) in &before {
            if !self.translator.channels.contains_key(id) {
                let event = name(gone, ["CHANNEL_DELETE", "THREAD_DELETE"]);
                told.push(Told::new(event, serde_json::to_value(gone)?));
            }
        }
        for (id, channel) in &self.translator.channels {
            let event = match before.get(id) {
                None => name(channel, ["CHANNEL_CREATE", "THREAD_CREATE"]),
                Some(old) if !same(old, channel) => {
                    name(channel, ["CHANNEL_UPDATE", "THREAD_UPDATE"])
                }
                Some(_) => continue,
            };
            told.push(Told::new(event, serde_json::to_value(channel)?));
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
        self.translator.channels.insert(channel.id, channel);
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
