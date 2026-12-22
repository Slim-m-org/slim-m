// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every channel and overwrite read once, to be judged for one account after another.

use std::collections::{HashMap, HashSet};

use uuid::Uuid;

use super::super::Store;
use super::ChannelOverwrite;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// The overwrites of some channels, which are the same whoever asks. As old as its reading.
pub struct SharedOverwrites {
    channels: Vec<ChannelId>,
    by_channel: HashMap<Uuid, Vec<ChannelOverwrite>>,
}

impl Store {
    pub async fn shared_overwrites(
        &self,
        channels: Vec<ChannelId>,
    ) -> anyhow::Result<SharedOverwrites> {
        Ok(SharedOverwrites {
            by_channel: self.overwrites_by_channel(channels.iter().copied()).await?,
            channels,
        })
    }

    /// Which of those channels `user_id` sees: [`Store::visible_channels_with_permissions`]
    /// for a caller that has read the channels already.
    pub async fn visible_among(
        &self,
        user_id: UserId,
        shared: &SharedOverwrites,
    ) -> anyhow::Result<HashSet<ChannelId>> {
        let roles = self.load_roles(user_id).await?;
        let timeout_deny = self.timeout_deny(user_id).await?;
        let gate = self.member_gate(user_id).await?;
        let none = Vec::new();
        let sees = |id: &ChannelId| {
            let overwrites = shared.by_channel.get(&id.0).unwrap_or(&none);
            let held = roles.evaluate_as(Some(user_id), overwrites).permissions;
            let denied = timeout_deny.union(gate.deny_in(Some(*id)));
            held.remove(denied).contains(Permissions::VIEW_CHANNEL)
        };
        Ok(shared.channels.iter().copied().filter(sees).collect())
    }
}
