// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pass over the stored files: one at a time and mostly at rest, on from its row after a
//! restart. A stop at any point leaves every message with its file.

use std::io;
use std::time::{Duration, Instant};

use serde::Serialize;

use super::picture::{Looked, Room, Smaller, Source, look_at};
use super::tries::noted;
use super::{agree, check, video};
use crate::media::to_hex;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::smaller::{Outcome, PassRow, PassState, VIDEO_STEP, WaitingFile};

/// How much longer it rests after a file than the file took, and the longest rest.
const RESTS: u32 = 3;
const LONGEST_REST: Duration = Duration::from_secs(5);
/// How often it looks whether what it waits for is over.
pub(super) const LOOK_AGAIN: Duration = Duration::from_secs(10);

/// Why a running pass does nothing right now.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum WaitingFor {
    Copy,
    Export,
    ReadOnly,
    Disk,
    Transcoder,
}

pub(super) fn rest(worked: Duration) -> Duration {
    (worked * RESTS).min(LONGEST_REST)
}

pub(crate) async fn waiting_for(
    state: &AppState,
    incoming: u64,
    step: i64,
) -> anyhow::Result<Option<WaitingFor>> {
    if state.hub.is_read_only() {
        return Ok(Some(WaitingFor::ReadOnly));
    }
    let (copies, exports) = state.store.runs_copy_or_export().await?;
    Ok(if copies {
        Some(WaitingFor::Copy)
    } else if exports {
        Some(WaitingFor::Export)
    } else if state.media.below_free_floor(incoming, 0) {
        Some(WaitingFor::Disk)
    } else {
        (step == VIDEO_STEP && state.video_transcoder.is_away()).then_some(WaitingFor::Transcoder)
    })
}

/// Goes on with a check or a pass that a restart cut short.
pub fn spawn_smaller_files(state: AppState) {
    work::spawn("make_smaller", async move {
        match state.store.smaller_pass().await {
            Ok(Some(PassRow {
                state: PassState::Checking | PassState::Running,
                turn,
                ..
            })) => go_on(&state, turn),
            Ok(_) => begin_new_videos(&state).await,
            Err(err) => {
                tracing::warn!(error = %err, "could not read whether files are made smaller")
            }
        }
    });
}

/// Has the videos of a copied server made smaller whose files were to be optimized, unless
/// something else is at work, which calls this once it is done.
pub(crate) async fn begin_new_videos(state: &AppState) {
    if !state.video_transcoder.is_set() {
        return;
    }
    match state.store.begin_new_videos().await {
        Ok(Some(turn)) => go_on(state, turn),
        Ok(None) => {}
        Err(err) => tracing::warn!(error = %err, "copied videos are not made smaller yet"),
    }
}

/// Works for `turn` until that is over, paused, or another one began.
pub(crate) fn go_on(state: &AppState, turn: i64) {
    let state = state.clone();
    work::spawn("make_smaller", async move {
        while let Err(err) = run(&state, turn).await {
            tracing::warn!(error = %err, "making files smaller stopped and is tried again");
            tokio::time::sleep(LOOK_AGAIN).await;
        }
    });
}

async fn run(state: &AppState, turn: i64) -> anyhow::Result<()> {
    let store = &state.store;
    let mut is_tidy = false;
    loop {
        let Some(pass) = store.smaller_pass().await?.filter(|it| it.turn == turn) else {
            return Ok(());
        };
        match pass.state {
            PassState::Checking => return check::run(state, turn, pass.scope).await,
            PassState::Running => {}
            _ => return Ok(()),
        }
        if !is_tidy {
            // A stop can have come after its row changed and before what that replaced was gone.
            tidy(state, &pass.position).await?;
            is_tidy = true;
        }
        let Some(file) = store.next_waiting_file(&pass).await? else {
            if store.end_smaller_step(turn).await? {
                continue;
            }
            begin_new_videos(state).await;
            return Ok(());
        };
        let size = u64::try_from(file.size)?;
        match waiting_for(state, size, pass.step).await? {
            // Whether it is back is found out by asking it.
            None | Some(WaitingFor::Transcoder) => {}
            Some(_) => {
                tokio::time::sleep(LOOK_AGAIN).await;
                continue;
            }
        }
        let began = Instant::now();
        match one(state, &pass, &file).await {
            Ok(true) => {}
            Ok(false) => continue,
            Err(err) if is_full(&err) => {
                tokio::time::sleep(LOOK_AGAIN).await;
                continue;
            }
            Err(err) => {
                tracing::warn!(error = %err, attachment = %to_hex(&file.sha256), "a stored file stays as it is");
                let nothing = Outcome::default();
                store.settle_waiting_file(turn, &file, &nothing).await?;
            }
        }
        tokio::time::sleep(rest(began.elapsed())).await;
    }
}

fn is_full(err: &anyhow::Error) -> bool {
    let kind = err.downcast_ref::<io::Error>().map(io::Error::kind);
    matches!(
        kind,
        Some(io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded)
    )
}

async fn tidy(state: &AppState, sha256: &[u8]) -> anyhow::Result<()> {
    let _placing = state.media.blob_guard().await;
    if !agree(&state.store, &state.media, sha256).await? {
        return Ok(());
    }
    let hex = to_hex(sha256);
    match state.store.stored_forms(sha256).await? {
        Some((true, _)) => Ok(state.media.remove_replaced(&hex).await?),
        Some((false, false)) => Ok(state.media.remove_original(&hex).await?),
        _ => Ok(()),
    }
}

/// Looks at one file; false when it has to be looked at again later.
async fn one(state: &AppState, pass: &PassRow, file: &WaitingFile) -> anyhow::Result<bool> {
    let (store, media) = (&state.store, &state.media);
    let (turn, hex) = (pass.turn, to_hex(&file.sha256));
    let looked = match file.is_unseen {
        true if pass.step == VIDEO_STEP => {
            video::look_at(state, turn, &file.sha256, file.size).await?
        }
        true => {
            let metadata = store.media_compression().await?.metadata;
            let (blob, size) = (media.attachment_blob(&hex), u64::try_from(file.size)?);
            let looking = look_at(media, Source::Stored(blob), size, metadata, Room::Spare);
            noted(store, &file.sha256, looking).await?
        }
        false => Looked::Stays,
    };
    let is_seen = matches!(looked, Looked::Smaller(_) | Looked::Stays);
    let small = match looked {
        Looked::Busy => return Ok(false),
        Looked::Smaller(small) => match keep(state, turn, file, small).await? {
            Kept::Here(row) => Some(row),
            Kept::Later => return Ok(false),
            Kept::Gone => None,
        },
        Looked::Stays | Looked::TooLarge => None,
    };
    let _placing = media.blob_guard().await;
    let is_safe = match &small {
        Some(small) => {
            let there = media.stored_form(&hex, true).await?;
            there.is_some_and(|there| there.sha256 == small.sha256)
        }
        None => file.original_size == 0 || agree(store, media, &file.sha256).await?,
    };
    if !is_safe {
        tracing::warn!(attachment = %hex, "a stored file is not whole, so nothing beside it is removed");
    }
    let outcome = Outcome {
        small: small.filter(|_| is_safe),
        is_seen: is_seen && is_safe,
        drops_original: file.original_size > 0 && is_safe,
    };
    match store.settle_waiting_file(turn, file, &outcome).await? {
        Some(true) => media.remove_replaced(&hex).await?,
        Some(false) if outcome.drops_original => media.remove_original(&hex).await?,
        _ => {}
    }
    Ok(true)
}

enum Kept {
    Here(crate::store::smaller::SmallerFile),
    /// The second place does not have it yet, so what it replaces must not go there either. Or
    /// another turn began, and the file is that one's to look at.
    Later,
    /// Nobody needs the attachment any more.
    Gone,
}

/// Gives the smaller file its place, beside the one that its row still names.
async fn keep(
    state: &AppState,
    turn: i64,
    file: &WaitingFile,
    small: Smaller,
) -> anyhow::Result<Kept> {
    let media = &state.media;
    let hex = to_hex(&file.sha256);
    let ready = small.file.ready_as_small_of(&hex).await?;
    let mark = media
        .second_files()
        .map(crate::media::second_files::SecondFiles::mark);
    {
        let _placing = media.blob_guard().await;
        let forms = state.store.stored_forms(&file.sha256).await?;
        let is_waiting = matches!(forms, Some((false, _)));
        if !is_waiting || !state.store.is_smaller_turn(turn).await? {
            ready.abandon().await?;
            return Ok(match forms {
                None => Kept::Gone,
                Some(_) => Kept::Later,
            });
        }
        media.place_small(&hex, ready).await?;
    }
    if let (Some(second), Some(mark)) = (media.second_files(), mark)
        && !second.kept_since(mark).await
    {
        tokio::time::sleep(LOOK_AGAIN).await;
        return Ok(Kept::Later);
    }
    Ok(Kept::Here(small.row))
}
