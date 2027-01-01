// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One video made smaller by the transcoder, and tried out by it.

use serde::Deserialize;

use super::pass::{LOOK_AGAIN, waiting_for};
use super::picture::{Looked, Smaller};
use super::transcoder::Said;
use crate::media::{StreamError, from_hex, sniff_content_type, to_hex};
use crate::state::AppState;
use crate::store::smaller::{SKIPPED_AT, SmallerFile, VIDEO_STEP};
use crate::store::{Store, now_ms};

/// What the transcoder says of a video it tried: bytes saved, one standard error of that, and how long
/// the whole of it would take.
#[derive(Default, Deserialize)]
pub(super) struct Tried {
    pub(super) saves: i64,
    pub(super) error: i64,
    pub(super) millis: i64,
}

/// Has a stored video made smaller for `turn`, which may be paused at any time. What the transcoder
/// cannot do is left out until somebody checks again.
pub(super) async fn look_at(
    state: &AppState,
    turn: i64,
    sha256: &[u8],
    size: i64,
) -> anyhow::Result<Looked<Smaller>> {
    let looked = tokio::select! {
        looked = shrink(state, sha256, size) => looked?,
        over = until_over(state, turn) => return over.map(|()| Looked::Busy),
    };
    Ok(match looked {
        Some(looked) => looked,
        None => {
            tokio::time::sleep(LOOK_AGAIN).await;
            Looked::Busy
        }
    })
}

/// `None` when the transcoder is not there for it now.
async fn shrink(
    state: &AppState,
    sha256: &[u8],
    size: i64,
) -> anyhow::Result<Option<Looked<Smaller>>> {
    let (store, hex) = (&state.store, to_hex(sha256));
    let (video, bytes) = (state.media.attachment_blob(&hex), u64::try_from(size)?);
    let answer = match state.video_transcoder.ask("shrink", &video, bytes).await? {
        Said::Done(answer) => answer,
        Said::Stays => return Ok(Some(Looked::Stays)),
        Said::Away => return Ok(None),
        Said::Refuses => return failed(store, sha256, SKIPPED_AT).await,
        Said::BrokeOff => return failed(store, sha256, 1).await,
    };
    let digest = answer.headers().get("x-sha256");
    let digest = digest.and_then(|it| from_hex(it.to_str().ok()?));
    // Hours have gone by, and whoever keeps a pass waiting may have come meanwhile.
    while waiting_for(state, bytes, VIDEO_STEP).await?.is_some() {
        tokio::time::sleep(LOOK_AGAIN).await;
    }
    let most = bytes / 4 * 3;
    let stream = Box::pin(answer.bytes_stream());
    let file = match state.media.stream_attachment(stream, most).await {
        Ok(file) => file,
        // A full disk says nothing of this video.
        Err(StreamError::Io(err)) => return Err(err.into()),
        Err(_) => return failed(store, sha256, 1).await,
    };
    let is_video = sniff_content_type(file.sniff_prefix()) == Some("video/mp4");
    let row = SmallerFile {
        size: i64::try_from(file.size())?,
        content_type: "video/mp4",
        sha256: from_hex(file.hex_id()).unwrap_or_default(),
    };
    if digest.as_ref() != Some(&row.sha256) || !is_video {
        file.abandon().await?;
        return failed(store, sha256, 1).await;
    }
    store.end_smaller_try(sha256).await?;
    Ok(Some(Looked::Smaller(Smaller { file, row })))
}

/// Counts `more` tries that came to nothing. After [`SKIPPED_AT`] the pass goes on without the file.
async fn failed(
    store: &Store,
    sha256: &[u8],
    more: i64,
) -> anyhow::Result<Option<Looked<Smaller>>> {
    let mut tries = 0;
    for number in 0..more {
        // Each counts as one of another run of the server, which a video cannot stop.
        let life = now_ms() + number;
        tries = store.begin_smaller_try(sha256, life).await?;
    }
    tracing::warn!(attachment = %to_hex(sha256), tries, "the video transcoder did not make a video smaller");
    Ok((tries >= SKIPPED_AT).then_some(Looked::TooLarge))
}

/// Waits until the check or pass of `turn` is paused or another one began.
async fn until_over(state: &AppState, turn: i64) -> anyhow::Result<()> {
    while state.store.is_smaller_turn_at_work(turn).await? {
        tokio::time::sleep(LOOK_AGAIN / 5).await;
    }
    Ok(())
}

/// Tries out a video. One that cannot be read, or breaks the transcoder off twice, saves nothing.
/// `None` when the check is over, or nobody is there who can tell.
pub(super) async fn try_out(
    state: &AppState,
    turn: i64,
    sha256: &[u8],
    size: i64,
) -> anyhow::Result<Option<Tried>> {
    let hex = to_hex(sha256);
    let video = state.media.attachment_blob(&hex);
    let ask = async {
        let (mut away, mut broke_off, bytes) = (0, 0, u64::try_from(size)?);
        loop {
            match state.video_transcoder.ask("measure", &video, bytes).await {
                Ok(Said::Done(answer)) => {
                    let said = answer.bytes().await.unwrap_or_default();
                    match serde_json::from_slice(&said) {
                        Ok(tried) => return Ok(Some(tried)),
                        Err(_) => broke_off += 1,
                    }
                }
                Ok(Said::Stays | Said::Refuses) => return Ok(Some(Tried::default())),
                Ok(Said::Away) => away += 1,
                Ok(Said::BrokeOff) => broke_off += 1,
                Err(err) => {
                    tracing::warn!(error = %err, attachment = %hex, "a video could not be tried");
                    return Ok(Some(Tried::default()));
                }
            }
            if broke_off == SKIPPED_AT {
                tracing::warn!(attachment = %hex, "the video transcoder broke off twice at a video");
                return Ok(Some(Tried::default()));
            }
            // Twice, since it may just be done with another file.
            if away == 2 {
                return anyhow::Ok(None);
            }
            tokio::time::sleep(LOOK_AGAIN).await;
        }
    };
    tokio::select! {
        tried = ask => tried,
        over = until_over(state, turn) => over.map(|()| None),
    }
}
