// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every channel and overwrite read once, to be judged for one account after another.

use std::collections::{HashMap, HashSet};

use uuid::Uuid;

use super::super::Store;
use super::ChannelOverwrite;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::Channel;
use crate::store::private_threads::narrowed;

/// The overwrites of some channels, which are the same whoever asks. As old as its reading.
pub struct SharedOverwrites {
    channels: Vec<ChannelId>,
    by_channel: HashMap<Uuid, Vec<ChannelOverwrite>>,
    /// The channel each private thread among them is under, and its members.
    private: HashMap<ChannelId, (ChannelId, HashSet<UserId>)>,
}

/// The channels whose overwrites decide who sees `channels`: a private thread has none of its own.
pub(super) fn judging(channels: &[Channel]) -> impl Iterator<Item = ChannelId> {
    let judge = |channel: &Channel| channel.private_under.unwrap_or(channel.id);
    channels.iter().map(judge)
}

impl Store {
    pub async fn shared_overwrites(&self, all: &[Channel]) -> anyhow::Result<SharedOverwrites> {
        let private = Self::private_among(all);
        let ids: Vec<ChannelId> = private.iter().map(|(id, _)| *id).collect();
        let mut members = self.members_of_threads(&ids).await?;
        let channels: Vec<ChannelId> = all.iter().map(|channel| channel.id).collect();
        Ok(SharedOverwrites {
            by_channel: self.overwrites_by_channel(judging(all)).await?,
            private: private
                .into_iter()
                .map(|(id, under)| (id, (under, members.remove(&id).unwrap_or_default())))
                .collect(),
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
            let private = shared.private.get(id);
            let judged_by = private.map_or(id, |(under, _)| under);
            let overwrites = shared.by_channel.get(&judged_by.0).unwrap_or(&none);
            let mut held = roles.evaluate_as(Some(user_id), overwrites).permissions;
            if let Some((_, members)) = private {
                held = narrowed(held, members.contains(&user_id));
            }
            let denied = timeout_deny.union(gate.deny_in(Some(*id)));
            held.remove(denied).contains(Permissions::VIEW_CHANNEL)
        };
        Ok(shared.channels.iter().copied().filter(sees).collect())
    }
}
