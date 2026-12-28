// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Counts while it runs, and at the end every difference between the two servers.

use serde::{Deserialize, Serialize};

use super::family::LATELY;
use super::job::{Check, Job, Options, Stop, note};
use super::patience::WaitingFor;
use crate::store::Store;
use crate::store::discord_import::{Import, ImportState, Note};

/// Discord answers a hundred messages a second per channel.
const PER_CHANNEL: f64 = 100.0;
/// And fifty requests a second for the whole server.
const ALL_CHANNELS: f64 = 5000.0;
const FAILED_GROUPS_SHOWN: i64 = 200;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Progress {
    pub channels: i64,
    pub channels_done: i64,
    pub messages: i64,
    /// What Discord says there is; 0 until it was asked.
    pub messages_expected: i64,
    /// Read a second time: what an earlier copy brought is compared with Discord.
    pub messages_checked: i64,
    pub messages_to_check: i64,
    pub files_waiting: i64,
    pub files_failed: i64,
    /// From the speed so far and the largest channel left; absent until there is a speed.
    pub seconds_left: Option<i64>,
    /// Why nothing moves, while Discord lets a running copy wait.
    pub waiting_for: Option<WaitingFor>,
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
    let options: Options = serde_json::from_str(&import.options).unwrap_or_default();
    let at_most = match options.check {
        Check::Quick => LATELY,
        _ => i64::MAX,
    };
    let totals = store.discord_import_totals(guild, at_most).await?;
    let mut progress = Progress {
        channels: totals.channels,
        channels_done: totals.channels_done,
        messages: totals.copied,
        messages_expected: totals.expected,
        messages_checked: totals.checked,
        messages_to_check: totals.to_check,
        files_waiting: totals.files_open,
        files_failed: totals.files_failed,
        seconds_left: None,
        waiting_for: None,
    };
    if import.state == ImportState::Running && totals.copied > 0 {
        let largest = store.largest_open_discord_channel(guild, at_most).await?;
        // What an earlier copy brought says nothing about the speed of this one.
        let speed = match totals.to_check {
            0 => totals.copied as f64 / (import.active_ms.max(1000) as f64 / 1000.0),
            _ => ALL_CHANNELS,
        };
        let left = totals.expected - totals.copied + totals.to_check - totals.checked;
        let all = left.max(0) as f64 / speed;
        progress.seconds_left = Some(all.max(largest as f64 / PER_CHANNEL).ceil() as i64);
    }
    Ok(progress)
}

/// Settles what was waiting for something that never came, then writes the report down.
pub(super) async fn finish(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    super::posts::note_hidden(job).await?;
    let unanswered = store.settle_discord_replies().await?;
    if unanswered > 0 {
        let detail = format!("{unanswered} replies to messages that are not on Discord any more");
        job.note("reply_without_original", "replies", &detail)
            .await?;
    }
    let left_out = store.left_out_discord_files().await?;
    if left_out > 0 {
        let detail = "older files that this server has no room for";
        let left_out = Note {
            count: left_out,
            ..note("files_left_out", "files", detail)
        };
        store.note_discord_import(job.id, &[left_out]).await?;
    }
    let guild = job.guild_column();
    for (name, count, some) in store.discord_channels_with_taken_ids(guild).await? {
        let detail =
            format!("not copied, because messages in other channels here have their ids: {some}");
        let taken = Note {
            count,
            ..note("id_taken", &name, &detail)
        };
        store.note_discord_import(job.id, &[taken]).await?;
    }
    let mut notes = Vec::new();
    let late = store.count_moved_discord_times(guild).await?;
    if late > 0 {
        let detail = "were said before something that was written here, and show the time of the message above them";
        notes.push(Note {
            count: late,
            ..note("time_moved", "messages", detail)
        });
    }
    for (code, count) in store.unshown_discord_parts(guild).await? {
        let detail = "kept beside the message, shown nowhere";
        notes.push(Note {
            count,
            ..note(code, "messages", detail)
        });
    }
    store.note_discord_import(job.id, &notes).await?;
    let totals = store.discord_import_totals(job.guild_column(), 0).await?;
    let mut differences: Vec<_> = store
        .discord_import_notes(job.id)
        .await?
        .into_iter()
        .map(|(kind, subject, detail, count)| Difference {
            kind,
            subject,
            detail: job.origin.told(&detail),
            count,
        })
        .collect();
    differences.extend(failed_files(job).await?);
    let import = store.discord_import(job.id).await?;
    let report = Report {
        channels: totals.channels,
        messages: totals.copied,
        people: store.count_imported_people(guild).await?,
        seconds: import.map_or(0, |i| i.active_ms / 1000),
        differences,
    };
    let report = serde_json::to_string(&report).map_err(anyhow::Error::from)?;
    store
        .end_discord_import(job.id, ImportState::Done, None, Some(&report))
        .await?;
    Ok(())
}

/// How many files could not be fetched, then which and why. A name and a reason make one line.
async fn failed_files(job: &Job) -> anyhow::Result<Vec<Difference>> {
    let store = &job.state.store;
    let guild = job.guild_column();
    let (total, groups) = store
        .failed_discord_file_groups(guild, FAILED_GROUPS_SHOWN)
        .await?;
    if total == 0 {
        return Ok(Vec::new());
    }
    let all = Difference {
        kind: "files_failed".to_owned(),
        subject: "files".to_owned(),
        detail: "could not be copied".to_owned(),
        count: total,
    };
    let each = groups.into_iter().map(|(name, why, count)| Difference {
        kind: "file_missing".to_owned(),
        subject: name,
        detail: job.origin.told(&why),
        count,
    });
    Ok(std::iter::once(all).chain(each).collect())
}
