// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where a bot says it answers, which narrows the channels its commands are listed in.

use crate::ids::{ChannelId, UserId};

use super::Store;

/// One channel, as a bot's list of channels is matched against it.
pub(super) struct CommandPlace {
    /// The channel, and its parent when it is a thread.
    ids: Vec<String>,
    /// The two people of a one to one conversation.
    pair: Option<(UserId, UserId)>,
}

impl CommandPlace {
    /// Whether a command is listed here. In the bot's own private chat `dm` alone decides;
    /// elsewhere the channels the bot stored do.
    pub(super) fn lists(&self, bot: UserId, channels: Option<&str>, dm: bool) -> bool {
        if self.pair.is_some_and(|(a, b)| a == bot || b == bot) {
            return dm;
        }
        let Some(named) = channels.and_then(|json| serde_json::from_str::<Vec<String>>(json).ok())
        else {
            return true;
        };
        self.ids.iter().any(|id| named.contains(id))
    }
}

pub(super) fn channels_to_json(channels: &[ChannelId]) -> String {
    serde_json::Value::from(channels.iter().map(ToString::to_string).collect::<Vec<_>>())
        .to_string()
}

impl Store {
    pub(super) async fn command_place(
        &self,
        channel_id: ChannelId,
    ) -> anyhow::Result<CommandPlace> {
        let mut ids = vec![channel_id.to_string()];
        if let Some(thread) = self.thread_parent(channel_id).await? {
            ids.push(thread.parent_channel_id.to_string());
        }
        Ok(CommandPlace {
            ids,
            pair: self.dm_pair(channel_id).await?,
        })
    }
}
