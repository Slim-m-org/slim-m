// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Counts while it runs, and at the end every difference between the two servers.

use serde::{Deserialize, Serialize};

use super::activity::{Now, Recent, Seen};
use super::family::LATELY;
use super::job::{Check, Job, Options, Stop, note, tally};
use super::patience::WaitingFor;
use super::speed::Rest;
use crate::store::Store;
use crate::store::discord_import::{Import, ImportState, Note, Origin};

/// Discord answers a hundred messages a second per channel.
const PER_CHANNEL: f64 = 100.0;
/// And fifty requests a second for the whole server.
const ALL_CHANNELS: f64 = 5000.0;
const FAILED_GROUPS_SHOWN: i64 = 200;
/// How many files are lost, and then each of them.
const FAILED: &str = "files_failed";
const MISSING: &str = "file_missing";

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
    pub files_done: i64,
    pub bytes_done: i64,
    /// Everybody who has a place here, as in the report.
    pub people: i64,
    pub roles: i64,
    pub emojis: i64,
    /// For the messages alone, from the speed so far and the largest channel left; absent until
    /// there is a speed.
    pub seconds_left: Option<i64>,
    /// Until messages and files are all here; absent until files have a speed.
    pub files_seconds_left: Option<i64>,
    /// Why nothing moves, while Discord lets a running copy wait.
    pub waiting_for: Option<WaitingFor>,
    /// What is being read, the longest first.
    pub now: Vec<Now>,
    /// What was finished last, newest first.
    pub recent: Vec<Recent>,
}

impl Progress {
    /// The same for somebody who may not know what the channels are called.
    pub fn without_names(mut self) -> Self {
        self.now.clear();
        self.recent.iter_mut().for_each(|done| done.name = None);
        self
    }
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
    /// Pictures stored smaller than they were sent, and the bytes that saved.
    #[serde(default)]
    pub smaller_pictures: i64,
    #[serde(default)]
    pub smaller_saved_bytes: i64,
    pub differences: Vec<Difference>,
}

const SMALLER: &str = "pictures_smaller";
const SMALLER_BYTES: &str = "pictures_smaller_bytes";

/// What adds to the savings the report names; a pause and a restart keep it.
pub(super) fn smaller(pictures: i64, bytes: i64) -> Vec<Note> {
    let counts = [(SMALLER, pictures), (SMALLER_BYTES, bytes)];
    let counts = counts.into_iter().filter(|(_, count)| *count > 0);
    let tallies = counts.map(|(kind, count)| Note {
        count,
        ..tally(kind, "files", "")
    });
    tallies.collect()
}

/// Takes those notes out again, since they are no difference between the servers.
fn take_count(differences: &mut Vec<Difference>, kind: &str) -> i64 {
    let at = differences.iter().position(|it| it.kind == kind);
    at.map_or(0, |at| differences.remove(at).count)
}

pub(super) async fn progress(
    store: &Store,
    import: &Import,
    seen: &Seen,
) -> anyhow::Result<Progress> {
    let Some(guild) = import.guild_id else {
        return Ok(Progress::default());
    };
    let options: Options = serde_json::from_str(&import.options).unwrap_or_default();
    let at_most = match options.check {
        Check::Quick => LATELY,
        _ => i64::MAX,
    };
    let totals = store.discord_import_totals(guild, at_most).await?;
    let brought = store.brought_from_discord(guild).await?;
    let is_running = import.state == ImportState::Running;
    let (now, recent) = seen.named(store).await?;
    let mut progress = Progress {
        channels: totals.channels,
        channels_done: totals.channels_done,
        messages: totals.copied,
        messages_expected: totals.expected,
        messages_checked: totals.checked,
        messages_to_check: totals.to_check,
        files_waiting: totals.files_open,
        files_failed: totals.files_failed,
        files_done: brought.files,
        bytes_done: brought.bytes,
        people: store.count_imported_people(guild).await?,
        roles: brought.roles,
        emojis: brought.emojis,
        now: if is_running { now } else { Vec::new() },
        recent,
        ..Progress::default()
    };
    if is_running && totals.copied > 0 {
        let largest = store.largest_open_discord_channel(guild, at_most).await?;
        // What an earlier copy brought says nothing about the speed of this one.
        let speed = match totals.to_check {
            0 => totals.copied as f64 / (import.active_ms.max(1000) as f64 / 1000.0),
            _ => ALL_CHANNELS,
        };
        // Discord's count is not exact, so some of it is left when every channel is done.
        let is_read = totals.channels_done >= totals.channels;
        let new = if is_read {
            0
        } else {
            (totals.expected - totals.copied).max(0)
        };
        let left = new + (totals.to_check - totals.checked).max(0);
        let all = left as f64 / speed;
        let seconds = all.max(largest as f64 / PER_CHANNEL).ceil() as i64;
        progress.seconds_left = Some(seconds);
        if options.files {
            let rest = Rest {
                waiting: totals.files_open,
                found: totals.files_open + totals.files_failed + brought.files,
                messages: totals.copied,
                messages_left: new,
                messages_seconds: seconds,
                keeps_up: seen.keeps_up,
                room: seen.room,
            };
            progress.files_seconds_left = rest.seconds(seen.speed);
        }
    }
    Ok(progress)
}

/// The report of a copy that is done, with what became of the emoji, stickers and sounds since.
pub(super) async fn of(store: &Store, import: &Import) -> anyhow::Result<Option<Report>> {
    let written = import.report.as_deref();
    let Some(mut report) = written.and_then(|text| serde_json::from_str::<Report>(text).ok())
    else {
        return Ok(None);
    };
    let Some(guild) = import.guild_id.filter(|_| import.origin == Origin::Discord) else {
        return Ok(Some(report));
    };
    // Written by copies that asked for each emoji once and for no sound at all.
    report.differences.retain(|old| {
        old.kind != "emoji_left_out"
            && (old.kind != "kept_only" || old.subject != "soundboard-sounds")
    });
    let now = store.expression_notes(guild).await?.into_iter();
    report.differences.extend(now.map(|note| Difference {
        kind: note.kind.to_owned(),
        subject: note.subject,
        detail: note.detail,
        count: note.count,
    }));
    Ok(Some(report))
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
    let smaller_pictures = take_count(&mut differences, SMALLER);
    let smaller_saved_bytes = take_count(&mut differences, SMALLER_BYTES);
    differences.extend(failed_files(store, (guild, job.origin)).await?);
    let import = store.discord_import(job.id).await?;
    let report = Report {
        channels: totals.channels,
        messages: totals.copied,
        people: store.count_imported_people(guild).await?,
        seconds: import.map_or(0, |i| i.active_ms / 1000),
        smaller_pictures,
        smaller_saved_bytes,
        differences,
    };
    let report = serde_json::to_string(&report).map_err(anyhow::Error::from)?;
    store
        .end_discord_import(job.id, ImportState::Done, None, Some(&report))
        .await?;
    Ok(())
}

/// How many files could not be fetched, then which and why. A name and a reason make one line.
async fn failed_files(
    store: &Store,
    (guild, origin): (i64, Origin),
) -> anyhow::Result<Vec<Difference>> {
    let (total, groups) = store
        .failed_discord_file_groups(guild, FAILED_GROUPS_SHOWN)
        .await?;
    if total == 0 {
        return Ok(Vec::new());
    }
    let all = Difference {
        kind: FAILED.to_owned(),
        subject: "files".to_owned(),
        detail: "could not be copied".to_owned(),
        count: total,
    };
    let each = groups.into_iter().map(|(name, why, count)| Difference {
        kind: MISSING.to_owned(),
        subject: name,
        detail: origin.told(&why),
        count,
    });
    Ok(std::iter::once(all).chain(each).collect())
}

/// The report of the last copy of a server, after files it calls lost came back.
pub(super) async fn count_lost_files_anew(store: &Store, guild: i64) -> anyhow::Result<()> {
    let Some(last) = store.last_copy_from_discord().await? else {
        return Ok(());
    };
    let of_it = last.report.filter(|_| last.guild_id == Some(guild));
    let Some(mut report) = of_it.and_then(|report| serde_json::from_str::<Report>(&report).ok())
    else {
        return Ok(());
    };
    let is_other = |found: &Difference| ![FAILED, MISSING].contains(&found.kind.as_str());
    report.differences.retain(is_other);
    let lost = failed_files(store, (guild, last.origin)).await?;
    report.differences.extend(lost);
    let report = serde_json::to_string(&report)?;
    store.correct_discord_report(last.id, &report).await
}
