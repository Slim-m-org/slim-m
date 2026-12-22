// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels that were made stricter on Discord after they were copied. What is said there now
//! is meant for fewer people than see the copy, so nothing more is added until the copy is
//! as strict; whoever administers this Space decides that, not Discord.

use std::collections::HashSet;

use slimm_discord::inbound_space::{Channel, Guild, rules_of};
use slimm_discord::reach::Reach;

use super::job::Job;
use super::layout::chosen;

pub(super) async fn look(job: &Job, guild: &Guild, channels: &[Channel]) -> anyhow::Result<()> {
    let store = &job.state.store;
    let reach = Reach::of(guild);
    let placed = store.discord_rules_when_placed(job.guild_column()).await?;
    let mut closed = HashSet::new();
    for channel in channels.iter().filter(|channel| chosen(job, channel.id)) {
        let Some((here, before)) = placed.get(&channel.id) else {
            continue;
        };
        for target in reach.closed_to(&rules_of(before), &channel.rules) {
            let everyone = (job.guild, job.everyone);
            let is_open = store
                .is_discord_channel_open_to(*here, target, (everyone, &job.key))
                .await?;
            if is_open {
                closed.insert(channel.id);
                break;
            }
        }
        if closed.contains(&channel.id) {
            let why = "fewer people may read it on Discord than here, so nothing new was copied; \
                       change who sees it here and copy again";
            job.note("closed_on_discord", &channel.name, why).await?;
        }
    }
    *job.closed.write().expect("nothing panics under this lock") = closed;
    Ok(())
}
