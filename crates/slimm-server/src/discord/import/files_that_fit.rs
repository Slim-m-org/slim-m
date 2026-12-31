// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files for a server without room for all of them: the newest first, and the rest is left out.

use tokio::sync::watch;

use super::files::{BATCH, Failure, Files, no_room};
use super::job::{Job, Stop};
use super::links;
use crate::http::error::ApiError;
use crate::http::storage_room::{Incoming, reserve_room_below};
use crate::media::Reservation;
use crate::store::discord_import::OpenFile;

/// The part of the room that stays free, so that people can go on sending files.
const STAYS_FREE: u64 = 10;
/// A single file with more than this part of the room is passed over, and smaller ones still come.
const LARGE: u64 = 20;

fn room(job: &Job) -> Option<u64> {
    let ceiling = job.state.media.max_total_attachment_bytes();
    ceiling.map(|all| all - all / STAYS_FREE)
}

/// Room for a file before it is fetched, where only what fits is wanted: how large a gif or a
/// linked file is nobody says before it is asked for.
pub(super) async fn claim(
    job: &Job,
    file: &OpenFile,
    length: Option<u64>,
) -> Result<Option<Reservation>, Failure> {
    match length.filter(|_| job.options.files_that_fit) {
        Some(length) => {
            let length = i64::try_from(length).unwrap_or(i64::MAX);
            let incoming = Incoming::unwritten(length);
            Ok(Some(reserve(job, file, (incoming, length)).await?))
        }
        None => Ok(None),
    }
}

/// Room for one file. Without any the copy waits, or goes on without the file where only what
/// fits is wanted.
pub(super) async fn reserve(
    job: &Job,
    file: &OpenFile,
    (incoming, size): (Incoming, i64),
) -> Result<Reservation, Failure> {
    let is_choosy = job.options.files_that_fit;
    // One of a known size was judged before it was begun, by what is really there.
    let is_guess = file.tries == 0 && (file.is_link || file.gif.is_some());
    let ceiling = match is_choosy && is_guess {
        true => room(job),
        false => job.state.media.max_total_attachment_bytes(),
    };
    let reserved = reserve_room_below(&job.state, ceiling, incoming, None).await;
    reserved.map_err(|err| match err {
        ApiError::InsufficientStorage if is_choosy => Failure::NoRoom(size),
        _ => Failure::Stop(no_room()),
    })
}

/// Begins when all messages are here, since only then it is known which files are the newest.
pub(super) async fn copy(files: &mut Files, mut last: watch::Receiver<bool>) -> Result<(), Stop> {
    let is_last = last.wait_for(|is_last| *is_last).await;
    is_last.map_err(anyhow::Error::from)?;
    let store = files.job.state.store.clone();
    let room = room(&files.job);
    let mut before = None;
    loop {
        // What is being fetched counts from when its row is written, so the sum is asked anew.
        let mut held = store.total_attachment_bytes().await?.max(0) as u64;
        let left = room.map(|room| room.saturating_sub(held));
        files.job.activity.has_room_for(left);
        files.before_new_lists();
        let open = store.newest_discord_files(before, BATCH).await?;
        let Some(oldest) = open.last() else {
            if before.is_none() {
                // What there was no room for takes none where another message has it.
                links::hang_what_is_here(&files.job, None).await?;
                return Ok(());
            }
            // Once more from the start: a file to be tried again is still open.
            before = None;
            continue;
        };
        before = Some((oldest.message_id, oldest.position));
        for file in links::ready(files, open).await? {
            let size = file.size.max(0) as u64;
            if let Some(room) = room
                && held + size > room
            {
                let is_large = size > room / LARGE;
                let only = is_large.then_some(file.id);
                store.leave_out_discord_files(only).await?;
                if is_large {
                    continue;
                }
                break;
            }
            held += size;
            files.begin(file).await?;
            files.or_shut_out()?;
        }
        // The next batch is judged by what is really there.
        while files.step().await? {}
    }
}
