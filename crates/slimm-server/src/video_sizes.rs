// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Learns the shown size of each stored video, so that a client can keep the right place for it.
//!
//! A new file is looked into as it is stored. What was stored before that, or while the server
//! stopped, is found by one quiet walk after each start: newest first, one file at a time with a
//! rest after it, a few small reads each. Every file it is done with has a row, so the walk goes on
//! where it was. Nobody is told live; a client learns the sizes the next time it reads the messages.
//! A file fetched later from the second storage place gets its size at the next start.

use std::io;
use std::time::Duration;

use crate::media::{self, Media, VideoSize};
use crate::sleep::{unless_woken, work};
use crate::store::Store;

/// Later than everything a start has to do at once.
const FIRST: Duration = Duration::from_secs(60);
/// The rest after each file, so that a slow disk stays free for people.
const REST: Duration = Duration::from_millis(250);
const BATCH: i64 = 50;

/// The size of a file that was just stored, written down for every message that will carry it.
/// `None` for anything but a video that says it; never an error, since the file itself is stored.
pub(crate) async fn of_new(
    store: &Store,
    media: &Media,
    sha256: &[u8],
    content_type: &str,
) -> Option<VideoSize> {
    let size = look_at_new(media, sha256, content_type).await?;
    if let Err(err) = store.record_video_size(sha256, size).await {
        tracing::warn!(error = %err, attachment = %media::to_hex(sha256), "could not store a video's size");
    }
    size
}

/// What a file that was just stored says, for a caller that writes it down itself. The outer `None`
/// is anything but a video, or a look that failed and is left to the next start.
pub(crate) async fn look_at_new(
    media: &Media,
    sha256: &[u8],
    content_type: &str,
) -> Option<Option<VideoSize>> {
    if !content_type.starts_with("video/") {
        return None;
    }
    match look(media, sha256).await {
        Ok(size) => Some(size),
        Err(err) => {
            tracing::warn!(error = %err, attachment = %media::to_hex(sha256), "could not read a video's size; the next start tries again");
            None
        }
    }
}

/// An error is a file that could not be looked into this time.
async fn look(media: &Media, sha256: &[u8]) -> io::Result<Option<VideoSize>> {
    match media.video_size(&media::to_hex(sha256)).await {
        // The file is there and damaged, which another look would not change.
        Err(err) if is_damage(&err) => Ok(None),
        found => found,
    }
}

/// Anything else says more about the disk, or the key, than about this file.
fn is_damage(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof
    )
}

/// Looks once into every stored video without a row, with a `rest` after each; answers how many.
/// The files it cannot read share one warning, and a size it cannot write ends the walk.
pub async fn measure_stored_videos(
    store: &Store,
    media: &Media,
    rest: Duration,
) -> anyhow::Result<usize> {
    let (mut before, mut looked_into) = (i64::MAX, 0);
    let (mut unread, mut first_failure) = (0, None);
    loop {
        let pass = work::pass().await;
        let videos = store.unmeasured_videos(before, BATCH).await?;
        drop(pass);
        let Some(last) = videos.last() else {
            break;
        };
        before = last.place;
        for video in &videos {
            let pass = work::pass().await;
            match look(media, &video.sha256).await {
                Ok(size) => store.record_video_size(&video.sha256, size).await?,
                Err(err) => {
                    unread += 1;
                    first_failure.get_or_insert((media::to_hex(&video.sha256), err));
                }
            }
            drop(pass);
            looked_into += 1;
            tokio::time::sleep(rest).await;
        }
    }
    if let Some((attachment, error)) = first_failure {
        tracing::warn!(videos = unread, %attachment, %error, "could not read the sizes of some videos; the next start tries again");
    }
    Ok(looked_into)
}

pub(crate) fn spawn_video_size_walk(store: Store, media: Media) {
    crate::blocking::detached(async move {
        tokio::time::sleep(unless_woken(FIRST)).await;
        match measure_stored_videos(&store, &media, REST).await {
            Ok(0) => {}
            Ok(videos) => tracing::info!(videos, "read the sizes of videos stored earlier"),
            Err(err) => {
                tracing::warn!(error = %err, "stopped reading the sizes of videos stored earlier")
            }
        }
    });
}
