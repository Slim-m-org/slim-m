// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was said on Discord between the copy and the first moment of the sync. It comes like
//! everything else, but nobody is woken for it, no channel turns unread, and open clients read
//! it once at the end.

use std::collections::HashMap;

use super::arrive::{self, Pings};
use super::job::Job;
use crate::ids::{ChannelId, MessageId, UserId};

/// Such messages of one page, by their numbers here.
#[derive(Default)]
pub(super) struct History {
    numbers: Option<(i64, i64)>,
    named: HashMap<UserId, i64>,
}

impl History {
    pub async fn add(
        &mut self,
        job: &Job,
        (id, seq): (MessageId, i64),
        pings: &Pings,
    ) -> anyhow::Result<()> {
        let first = self.numbers.map_or(seq, |(first, _)| first);
        self.numbers = Some((first, seq));
        let members = pings.members();
        if !members.is_empty() || pings.mass.is_some() {
            arrive::note_mentions(job, id, pings).await?;
        }
        for user in members {
            self.named.entry(user).or_insert(seq);
        }
        Ok(())
    }

    pub async fn settle(self, job: &Job, channel: ChannelId) -> anyhow::Result<()> {
        let Some((first, last)) = self.numbers else {
            return Ok(());
        };
        let named: Vec<_> = self.named.into_iter().collect();
        let store = &job.state.store;
        store
            .is_history_from_discord(channel, (first - 1, last), &named)
            .await?;
        job.state.hub.imported_people_changed();
        Ok(())
    }
}
