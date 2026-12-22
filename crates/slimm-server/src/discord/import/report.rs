// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Counts while it runs, and at the end every difference between the two servers.

use serde::{Deserialize, Serialize};

use super::job::{Job, Stop, note};
use crate::store::Store;
use crate::store::discord_import::{ChannelState, Import, ImportState, Note};

/// Discord answers a hundred messages a second per channel.
const PER_CHANNEL: f64 = 100.0;
const FAILED_FILES_SHOWN: i64 = 200;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Progress {
    pub channels: i64,
    pub channels_done: i64,
    pub messages: i64,
    /// What Discord says there is; 0 until it was asked.
    pub messages_expected: i64,
    pub files_waiting: i64,
    pub files_failed: i64,
    /// From the speed so far and the largest channel left; absent until there is a speed.
    pub seconds_left: Option<i64>,
}

/// One kind of difference, about one thing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Difference {
    pub kind: String,
    pub subject: String,
    pub detail: String,
    pub count: i64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Report {
    pub channels: i64,
    pub messages: i64,
    pub people: i64,
    pub seconds: i64,
    pub differences: Vec<Difference>,
}

pub(super) async fn progress(store: &Store, import: &Import) -> anyhow::Result<Progress> {
    let Some(guild) = import.guild_id else {
        return Ok(Progress::default());
    };
    let totals = store.discord_import_totals(guild).await?;
    let mut progress = Progress {
        channels: totals.channels,
        channels_done: totals.channels_done,
        messages: totals.copied,
        messages_expected: totals.expected,
        files_waiting: totals.files_open,
        files_failed: totals.files_failed,
        seconds_left: None,
    };
    if import.state == ImportState::Running && totals.copied > 0 {
        let largest = store.largest_open_discord_channel(guild).await?;
        let speed = totals.copied as f64 / (import.active_ms.max(1000) as f64 / 1000.0);
        let all = (totals.expected - totals.copied).max(0) as f64 / speed;
        progress.seconds_left = Some(all.max(largest as f64 / PER_CHANNEL).ceil() as i64);
    }
    Ok(progress)
}

/// Settles what was waiting for something that never came, then writes the report down.
pub(super) async fn finish(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let unanswered = store.settle_discord_replies().await?;
    if unanswered > 0 {
        let detail = format!("{unanswered} replies to messages that are not on Discord any more");
        job.note("reply_without_original", "replies", &detail)
            .await?;
    }
    let raws = store.discord_channels(job.guild_column()).await?;
    for channel in raws
        .iter()
        .filter(|c| c.state == ChannelState::Done && c.expected > 0 && !c.is_thread())
    {
        if channel.expected != channel.copied {
            let detail = format!(
                "Discord counted {}, {} are here",
                channel.expected, channel.copied
            );
            job.note("count", &channel.name, &detail).await?;
        }
    }
    for (_, name, why) in store.failed_discord_files(FAILED_FILES_SHOWN).await? {
        job.note("file_missing", &name, &why).await?;
    }
    for (part, count) in store.count_imported_extras().await? {
        let kept = Note {
            count,
            ..note(
                "message_part",
                &part,
                "kept beside the message, shown nowhere",
            )
        };
        store.note_discord_import(job.id, &[kept]).await?;
    }
    let totals = store.discord_import_totals(job.guild_column()).await?;
    let differences = store
        .discord_import_notes(job.id)
        .await?
        .into_iter()
        .map(|(kind, subject, detail, count)| Difference {
            kind,
            subject,
            detail,
            count,
        })
        .collect();
    let import = store.discord_import(job.id).await?;
    let report = Report {
        channels: totals.channels,
        messages: totals.copied,
        people: store.count_imported_people().await?,
        seconds: import.map_or(0, |i| i.active_ms / 1000),
        differences,
    };
    let report = serde_json::to_string(&report).map_err(anyhow::Error::from)?;
    store
        .end_discord_import(job.id, ImportState::Done, None, Some(&report))
        .await?;
    Ok(())
}
