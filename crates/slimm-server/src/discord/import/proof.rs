// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The last look at what was said during the copy. The counts were compared before it came, so
//! nothing else would notice a message that Discord showed and that is not here.

use slimm_discord::ids::Snowflake;

use super::check::{self, Missed};
use super::family::EVERYTHING;
use super::job::{self, Job, Stop};
use super::walk::{Trouble, settle};
use crate::store::discord_import::{ChannelRow, Note, written_at};

/// A channel and the messages of it that Discord showed after the walk, but for those left out.
pub(super) struct Shown {
    pub channel: ChannelRow,
    pub messages: Vec<Snowflake>,
}

/// Reads again where something that was shown is not here, and says what is still missing then.
pub(super) async fn look(job: &Job, all: Vec<Shown>) -> Result<(), Stop> {
    let store = &job.state.store;
    for Shown {
        mut channel,
        messages,
    } in all
    {
        let place = channel.snowflake;
        let lost = store
            .lost_discord_messages(&job.key, place, &messages)
            .await?;
        let Some(oldest) = lost.iter().min().copied() else {
            continue;
        };
        tracing::warn!(
            count = lost.len(),
            "messages Discord showed are not here; they are read again"
        );
        channel.top = messages.iter().max().copied();
        let span = (written_at(oldest), EVERYTHING.1);
        let result = match check::read_again(job, &channel, span, &mut Missed::default()).await {
            Ok(repairs) => Ok(check::note(job, &channel, repairs).await?),
            Err(trouble) => Err::<(), Trouble>(trouble),
        };
        settle(job, &channel, result).await?;
        let lost = store.lost_discord_messages(&job.key, place, &lost).await?;
        if lost.is_empty() {
            continue;
        }
        let missing = Note {
            count: lost.len() as i64,
            ..job::note(
                "lost",
                &channel.name,
                "were shown by Discord and are not here, also after a second reading",
            )
        };
        store.note_discord_import(job.id, &[missing]).await?;
    }
    Ok(())
}
