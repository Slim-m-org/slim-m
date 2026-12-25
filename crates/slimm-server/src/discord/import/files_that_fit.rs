// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files for a server without room for all of them: the newest first, and the rest is left out.

use tokio::sync::watch;

use super::files::{BATCH, Files, SHUT_OUT};
use super::job::Stop;
use super::problem::{DISCORD_AWAY, Problem};

/// The part of the room that stays free, so that people can go on sending files.
const STAYS_FREE: u64 = 10;
/// A single file with more than this part of the room is passed over, and smaller ones still come.
const LARGE: u64 = 20;

/// Begins when all messages are here, since only then it is known which files are the newest.
pub(super) async fn copy(files: &mut Files, mut last: watch::Receiver<bool>) -> Result<(), Stop> {
    let is_last = last.wait_for(|is_last| *is_last).await;
    is_last.map_err(anyhow::Error::from)?;
    let store = files.job.state.store.clone();
    let ceiling = files.job.state.media.max_total_attachment_bytes();
    let room = ceiling.map(|all| all - all / STAYS_FREE);
    let mut before = None;
    loop {
        // What is being fetched counts from when its row is written, so the sum is asked anew.
        let mut held = store.total_attachment_bytes().await?.max(0) as u64;
        let open = store.newest_discord_files(before, BATCH).await?;
        let is_empty = open.is_empty();
        for file in open {
            before = Some((file.message_id, file.position));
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
            if files.is_shut_out() {
                return Err(Stop::Later(Problem::new(DISCORD_AWAY, SHUT_OUT)));
            }
        }
        // The next batch is judged by what is really there.
        while files.step().await? {}
        if !is_empty {
            continue;
        }
        if before.is_none() {
            return Ok(());
        }
        // Once more from the start: a file to be tried again is still open.
        before = None;
    }
}
