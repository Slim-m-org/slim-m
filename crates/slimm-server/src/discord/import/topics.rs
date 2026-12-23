// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Topics are written before anybody is known by name, so those that name people are written again.

use std::collections::HashMap;
use std::sync::Arc;

use super::book::Book;
use super::job::{Job, Stop};
use super::layout::topic_of;
use crate::hub::Event;

pub(super) async fn name_people(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let guild = job.guild_column();
    let names: HashMap<_, _> = store.discord_channel_names(guild).await?;
    let mut better = Vec::new();
    for (channel, topic) in store.discord_topics_with_people(guild).await? {
        let book = job.book.read().expect("nothing panics under this lock");
        let before = Book {
            key: book.key,
            roles: book.roles.clone(),
            ..Book::default()
        };
        let (old, new) = (
            topic_of(&topic, &before, &names),
            topic_of(&topic, &book, &names),
        );
        if old != new {
            better.push((channel, old, new));
        }
    }
    for (id, old, new) in better {
        // Whatever somebody wrote there meanwhile stays.
        if !store.replace_channel_topic(id, &old, &new).await? {
            continue;
        }
        job.state.hub.wait_for_publish_headroom().await;
        let _in_order = job.state.hub.channel_news().await;
        if let Some(channel) = store.channel(id).await? {
            let restricted = store.channel_restricted(id).await?;
            let hub = &job.state.hub;
            hub.publish(Event::ChannelUpdated(Arc::new(channel), restricted));
        }
    }
    Ok(())
}
