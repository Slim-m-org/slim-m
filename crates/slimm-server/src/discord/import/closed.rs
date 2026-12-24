// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels that fewer people read on Discord than when they were copied, by a rule of their
//! own or because the whole server changed. What is said there now is meant for fewer people
//! than see the copy, so nothing more is added until the copy is as strict; whoever
//! administers this Space decides that, not Discord.

use std::collections::HashSet;

use slimm_discord::inbound_space::{Channel, Guild};
use slimm_discord::reach::Reach;

use super::job::Job;
use super::layout::chosen;
use crate::store::discord_import::Laying;

pub(super) async fn look(
    job: &Job,
    laying: &Laying<'_>,
    guild: &Guild,
    channels: &[Channel],
) -> anyhow::Result<()> {
    let store = &job.state.store;
    let reach = Reach::of(guild);
    let placed = store
        .discord_readers_when_placed(job.guild_column())
        .await?;
    let mut closed = HashSet::new();
    for channel in channels.iter().filter(|channel| chosen(job, channel.id)) {
        let Some((here, before)) = placed.get(&channel.id) else {
            continue;
        };
        let lost = before.lost_since(&reach.readers(&channel.rules));
        let is_open = store.is_open_to_who_lost(*here, &lost, laying);
        if is_open.await? {
            closed.insert(channel.id);
            let why = "fewer people may read it on Discord than here, so nothing new was copied; \
                       change who sees it here and copy again";
            job.note("closed_on_discord", &channel.name, why).await?;
        }
    }
    *job.closed.write().expect("nothing panics under this lock") = closed;
    Ok(())
}
