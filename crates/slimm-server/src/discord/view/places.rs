// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every channel, category and thread at once, read once for all bots. What one bot sees is
//! picked out of it by that bot's own rights.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::Instant;

use slimm_discord::channel::Channel as WireChannel;

use super::View;
use crate::arrange::Arrange as _;
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::store::{Channel, SharedOverwrites};

pub(crate) struct Places {
    categories: Vec<(ChannelCategoryId, Arc<WireChannel>)>,
    channels: Vec<Place>,
    /// Each with the channel whose viewers see it, in the order of their numbers: the one it hangs
    /// in, or for a private one itself.
    threads: Vec<(ChannelId, Arc<WireChannel>)>,
    overwrites: Arc<SharedOverwrites>,
    pub(crate) read_at: Instant,
}

impl Places {
    /// The same without `channel`, if it is one of them and no thread hangs in it.
    pub(crate) fn without(&self, channel: ChannelId) -> Option<Self> {
        let place = self.channels.iter().find(|place| place.id == channel)?;
        let number = Some(place.shown.id);
        if self
            .threads
            .iter()
            .any(|(_, thread)| thread.parent_id == number)
        {
            return None;
        }
        let mut channels = self.channels.clone();
        channels.retain(|place| place.id != channel);
        Some(Self {
            categories: self.categories.clone(),
            channels,
            threads: self.threads.clone(),
            overwrites: self.overwrites.clone(),
            read_at: self.read_at,
        })
    }
}

#[derive(Clone)]
struct Place {
    id: ChannelId,
    category: Option<ChannelCategoryId>,
    shown: Arc<WireChannel>,
}

impl View {
    /// All of them, seen by this bot or not, so nothing of it may be shown unpicked.
    pub(crate) async fn all_places(&self) -> anyhow::Result<Places> {
        let read_at = Instant::now();
        let store = self.store();
        let (mut categories, mut channels, mut threads) = (Vec::new(), Vec::new(), Vec::new());
        for category in store.list_categories().await? {
            categories.push((category.id, Arc::new(self.category(&category).await?)));
        }
        let all = store.list_channels().await?;
        let parents: Vec<ChannelId> = all.iter().map(|channel| channel.id).collect();
        for channel in all.iter().filter(|one| one.private_under.is_none()) {
            channels.push(Place {
                id: channel.id,
                category: channel.category_id,
                shown: Arc::new(self.channel(channel).await?),
            });
        }
        let private: Vec<&Channel> = all.iter().filter(|c| c.private_under.is_some()).collect();
        for (thread, shown) in self.private_threads(&private).await? {
            threads.push((thread.id, Arc::new(shown)));
        }
        let overwrites = Arc::new(store.shared_overwrites(&all).await?);
        for (id, parent) in store.live_threads_of(&parents).await? {
            if let Some(thread) = store.channel(id).await? {
                threads.push((parent, Arc::new(self.channel(&thread).await?)));
            }
        }
        threads.arrange_by_key(|(_, thread)| thread.id);
        Ok(Places {
            categories,
            channels,
            threads,
            overwrites,
            read_at,
        })
    }

    /// What this bot sees of `all`: channels, categories and threads.
    pub(crate) async fn seen_of(
        &self,
        all: &Places,
    ) -> anyhow::Result<(Vec<Arc<WireChannel>>, Vec<Arc<WireChannel>>)> {
        let visible = self.store().visible_among(self.bot(), &all.overwrites);
        let visible = visible.await?;
        let seen = |place: &&Place| visible.contains(&place.id);
        let held: HashSet<ChannelCategoryId> = all
            .channels
            .iter()
            .filter(seen)
            .filter_map(|p| p.category)
            .collect();
        let held = self.with_managed(held).await?;
        let categories = all.categories.iter().filter(|(id, _)| held.contains(id));
        let mut places: Vec<_> = categories.map(|(_, shown)| shown.clone()).collect();
        let threads = all.threads.iter().filter(|(id, _)| visible.contains(id));
        let threads = threads.map(|(_, thread)| thread.clone()).collect();
        let seen = all.channels.iter().filter(seen);
        places.extend(seen.map(|place| place.shown.clone()));
        Ok((places, threads))
    }
}
