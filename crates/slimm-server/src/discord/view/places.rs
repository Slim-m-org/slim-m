// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every channel, category and thread at once, read once for all bots. What one bot sees is
//! picked out of it by that bot's own rights.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::Instant;

use slimm_discord::channel::Channel as WireChannel;

use super::View;
use super::channels::is_private;
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::store::SharedOverwrites;

pub(crate) struct Places {
    categories: Vec<(ChannelCategoryId, Arc<WireChannel>)>,
    channels: Vec<Place>,
    /// Each with the channel it hangs in, in the order of their numbers.
    threads: Vec<(ChannelId, Arc<WireChannel>)>,
    overwrites: SharedOverwrites,
    pub(crate) read_at: Instant,
}

struct Place {
    id: ChannelId,
    category: Option<ChannelCategoryId>,
    shown: Arc<WireChannel>,
    /// The same as the private thread it is to bots that see the channel it belongs to.
    thread: Option<(ChannelId, Arc<WireChannel>)>,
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
        for channel in all {
            if !is_private(&channel) && channel.parent_message_id.is_none() {
                let thread = self.private_thread(&channel).await?;
                channels.push(Place {
                    id: channel.id,
                    category: channel.category_id,
                    shown: Arc::new(self.plain(&channel).await?),
                    thread: thread.map(|(parent, thread)| (parent, Arc::new(thread))),
                });
            }
        }
        let overwrites = store.shared_overwrites(parents.clone()).await?;
        for (id, parent) in store.live_threads_of(&parents).await? {
            if let Some(thread) = store.channel(id).await? {
                threads.push((parent, Arc::new(self.channel(&thread).await?)));
            }
        }
        threads.sort_by_key(|(_, thread)| thread.id);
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
        let mut threads: Vec<_> = threads.map(|(_, thread)| thread.clone()).collect();
        for place in all.channels.iter().filter(seen) {
            match &place.thread {
                Some((parent, thread)) if visible.contains(parent) => threads.push(thread.clone()),
                _ => places.push(place.shown.clone()),
            }
        }
        Ok((places, threads))
    }
}
