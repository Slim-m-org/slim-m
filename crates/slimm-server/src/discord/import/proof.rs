// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The last look at what was said during the copy. The counts were compared before it came, so
//! nothing else would notice a message that Discord showed and that is not here.

use super::check::{self, Missed};
use super::family::{EVERYTHING, head_of};
use super::job::{self, Job, Stop};
use super::layout::chosen;
use super::walk::settle;
use crate::store::discord_import::{ChannelState, Note, written_at};

/// Reads again where something that was shown is not here, and says what is still missing then.
pub(super) async fn look(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let caught_up = store.discord_channels_caught_up().await?;
    for channel in store.discord_channels(job.guild_column()).await? {
        let place = channel.snowflake;
        if !caught_up.contains(&place) {
            continue;
        }
        if channel.state == ChannelState::Gone {
            store.forget_caught_up(place).await?;
            continue;
        }
        // What this copy leaves alone stays on the list for one that does not.
        let head = head_of(&channel);
        let is_closed = job.is_closed(head) || job.is_closed(place);
        if !chosen(job, head) || is_closed || channel.state != ChannelState::Done {
            continue;
        }
        let lost = store.lost_discord_messages(&job.key, place).await?;
        if let Some(oldest) = lost.iter().min().copied() {
            tracing::warn!(
                count = lost.len(),
                "messages Discord showed are not here; they are read again"
            );
            let span = (written_at(oldest), EVERYTHING.1);
            let mut newest = Missed {
                is_newest: true,
                ..Missed::default()
            };
            let read = check::read_again(job, &channel, span, &mut newest).await;
            let result = match read {
                Ok(repairs) => Ok(check::note(job, &channel, repairs).await?),
                Err(trouble) => Err(trouble),
            };
            let was_read = result.is_ok();
            settle(job, &channel, result).await?;
            let lost = store.lost_discord_messages(&job.key, place).await?;
            if !lost.is_empty() {
                let why = match was_read {
                    true => "were shown by Discord and are not here, also after a second reading",
                    false => {
                        "were shown by Discord and are not here; it refused to show them again"
                    }
                };
                let missing = Note {
                    count: lost.len() as i64,
                    ..job::note("lost", &channel.name, why)
                };
                store.note_discord_import(job.id, &[missing]).await?;
            }
        }
        store.forget_caught_up(place).await?;
    }
    Ok(())
}
