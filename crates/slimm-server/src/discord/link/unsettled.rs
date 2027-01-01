// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels that appeared on Discord while the link was making one there. Discord can take long
//! to answer, and nothing else may wait for that, so they are looked at after it.

use slimm_discord::inbound_space::Channel;

use super::job::Job;
use super::{Trouble, rights, server, threads};
use crate::store::discord_link::Unsettled;

pub(super) async fn settle(job: &Job) -> Result<(), Trouble> {
    let store = &job.state.store;
    while store.first_unsettled().await?.is_some() {
        let applying = job.applying.lock().await;
        // Read again, because more can have been said in it until now.
        let Some(one) = store.first_unsettled().await? else {
            break;
        };
        // One that is deleted already is not there any more.
        let now = job.world(|world| world.channels.get(&one.there).cloned());
        if let Some(now) = now {
            bring(job, &now, one).await?;
        }
        store.has_settled(one.there).await?;
        drop(applying);
    }
    Ok(())
}

async fn bring(job: &Job, now: &Channel, one: Unsettled) -> Result<(), Trouble> {
    let store = &job.state.store;
    if now.is_thread() {
        threads::here(job, one.there).await?;
    } else {
        let making = job.making.lock().await;
        server::bring(job, now, (one.new_since, making)).await?;
        rights::look_at_one(job, one.there).await?;
    }
    if let (Some(channel), Some(last)) = (job.channel(one.there).await?, one.last) {
        // Somebody else can have linked it by now, a thread for one, from this moment on.
        if server::is_new(now, one.new_since) {
            store
                .read_discord_channel_from_its_first(channel.id)
                .await?;
        }
        store.fall_behind_discord(channel.id, last).await?;
        job.fell_behind.notify_one();
    }
    Ok(())
}
